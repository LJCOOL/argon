//! Exercises image installation and rollback through the native helper.

const std = @import("std");
const fixture = @import("profile_transaction_test.zig");

fn write(dir: std.Io.Dir, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(std.testing.io, parent);
    const file = try dir.createFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    try file.writeStreamingAll(std.testing.io, data);
}

fn runHelper(card: []const u8) !u8 {
    return runHelperArgument(card, null);
}

fn runHelperArgument(card: []const u8, argument: ?[]const u8) !u8 {
    const helper = std.mem.span(std.c.getenv("ARGON_HOST_UPDATE_HELPER") orelse return error.MissingHostHelper);
    var environment = std.process.Environ.Map.init(std.testing.allocator);
    defer environment.deinit();
    try environment.put("ARGON_ROOT", card);
    try environment.put("PATH", std.mem.span(std.c.getenv("PATH") orelse "/usr/bin:/bin"));
    var argv: [2][]const u8 = .{ helper, argument orelse "" };
    const result = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = argv[0..if (argument == null) @as(usize, 1) else 2], .environ_map = &environment });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);
    return switch (result.term) {
        .exited => |code| code,
        else => error.HelperDidNotExit,
    };
}

test "native helper installs and updates immediately while preserving user files" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try write(tmp.dir, "card/Saves/GB/game.sav", "save");
    try write(tmp.dir, "card/Roms/GB/game.gb", "rom");
    try write(tmp.dir, "card/.data/settings.toml", "settings");

    try fixture.packageFixture(tmp.dir, root, "1.2.3");
    try std.testing.expectEqual(@as(u8, 0), try runHelper(card));

    try fixture.packageFixture(tmp.dir, root, "1.2.4");
    try std.testing.expectEqual(@as(u8, 0), try runHelper(card));
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.4\n", active);

    try fixture.packageFixture(tmp.dir, root, "1.2.5");
    try std.testing.expectEqual(@as(u8, 0), try runHelper(card));
    const replacement_active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(replacement_active);
    try std.testing.expectEqualStrings("1.2.5\n", replacement_active);
    const image = try tmp.dir.readFileAlloc(std.testing.io, "card/.argon/releases/1.2.5/runtime.sqfs", std.testing.allocator, std.Io.Limit.limited(1024 * 1024));
    defer std.testing.allocator.free(image);
    const expected_image = try tmp.dir.readFileAlloc(std.testing.io, "dist/runtime.sqfs", std.testing.allocator, std.Io.Limit.limited(1024 * 1024));
    defer std.testing.allocator.free(expected_image);
    try std.testing.expectEqualSlices(u8, expected_image, image);
    try std.testing.expectEqual(@as(u8, 1), try runHelperArgument(card, "--unknown"));
    try std.testing.expectEqual(@as(u8, 0), try runHelperArgument(card, "--rollback"));
    try std.testing.expectEqual(@as(u8, 0), try runHelper(card));
    const rolled = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(rolled);
    try std.testing.expectEqualStrings("1.2.4\n", rolled);
    const previous = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/previous-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(previous);
    try std.testing.expectEqualStrings("1.2.5\n", previous);
    for ([_]struct { path: []const u8, expected: []const u8 }{
        .{ .path = "card/Saves/GB/game.sav", .expected = "save" },
        .{ .path = "card/Roms/GB/game.gb", .expected = "rom" },
        .{ .path = "card/.data/settings.toml", .expected = "settings" },
    }) |file| {
        const content = try tmp.dir.readFileAlloc(std.testing.io, file.path, std.testing.allocator, std.Io.Limit.limited(64));
        defer std.testing.allocator.free(content);
        try std.testing.expectEqualStrings(file.expected, content);
    }
}
