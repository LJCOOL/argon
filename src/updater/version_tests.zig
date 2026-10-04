//! Verifies updater version, ownership, and boot-marker contracts.

const std = @import("std");
const Version = @import("version.zig").Version;
const paths = @import("paths.zig");
const update = @import("update");

test "version parser accepts three numeric components" {
    try std.testing.expectEqual(Version{ .major = 1, .minor = 24, .patch = 3 }, try Version.parse("1.24.3"));
}

test "version parser rejects missing, signed, and four-component values" {
    try std.testing.expectError(error.InvalidVersion, Version.parse("1.2"));
    try std.testing.expectError(error.InvalidVersion, Version.parse("+1.2.3"));
    try std.testing.expectError(error.InvalidVersion, Version.parse("1.2.3.4"));
}

test "version parser accepts terminal beta numbers and orders them before final releases" {
    const beta_one = try Version.parse("1.0.0B1");
    const beta_thirteen = try Version.parse("1.0.0B13");
    const release = try Version.parse("1.0.0");
    _ = try Version.parse("1.3.0B13");
    try std.testing.expectEqual(std.math.Order.lt, beta_one.compare(beta_thirteen));
    try std.testing.expectEqual(std.math.Order.lt, beta_thirteen.compare(release));
}

test "version parser rejects beta markers outside a terminal numeric suffix" {
    for ([_][]const u8{
        "1.0.0B",
        "1.0.0b1",
        "1.0.0B1.2",
        "1.0.0B1x",
        "1.0B1.0",
    }) |text| {
        try std.testing.expectError(error.InvalidVersion, Version.parse(text));
    }
}

test "version comparison is numeric and lexicographic by component" {
    const old = try Version.parse("1.9.9");
    const newer = try Version.parse("1.10.0");
    try std.testing.expectEqual(std.math.Order.lt, old.compare(newer));
}

test "release path uses versioned Flip profile tree" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings(".argon/releases/1.2.3", try paths.releasePath(&buf, try Version.parse("1.2.3")));
    try std.testing.expectEqualStrings("armv7-neon-gnueabihf-glibc217", paths.flip_profile_id);
}

test "payload allowlist accepts versioned release files and bootstrap entrypoints" {
    try std.testing.expect(paths.isAllowedPayloadPath(".argon/releases/1.2.3/common/systems/GB.system/system.toml"));
    try std.testing.expect(paths.isAllowedPayloadPath(".argon/releases/1.2.3/profiles/armv7-neon-gnueabihf-glibc217/argon"));
    try std.testing.expect(paths.isAllowedPayloadPath(".argon/releases/1.2.3/profiles/arm64-linux/cores/example_libretro.so"));
    try std.testing.expect(paths.isAllowedPayloadPath(".argon/releases/1.2.3/devices.toml"));
    try std.testing.expect(paths.isAllowedPayloadPath(".tmp_update/updater"));
    try std.testing.expect(paths.isAllowedPayloadPath(".tmp_update/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update"));
}

test "payload allowlist rejects traversal and user data" {
    for ([_][]const u8{
        "Roms/Game.gb", "Saves/game.sav", ".updates/active-version", ".bin/argon",
        ".argon/releases/1.2.3/common/../Roms/game", ".argon/releases/1.2.3/common//theme",
        ".argon/releases/../../Roms/game", ".argon/releases/bad/common/theme",
        ".argon/releases/1.2.3/profiles/../common/theme", ".argon/releases/1.2.3/profiles//argon",
        ".tmp_update/updater/extra", ".tmp_update/bootstrap/../argon-update",
        "/.argon/releases/1.2.3/devices.toml",
    }) |path| try std.testing.expect(!paths.isAllowedPayloadPath(path));
}

test "boot acknowledgement tolerates an existing absolute update directory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(std.testing.allocator, "/private/tmp/argon-update-{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(root);
    const update_dir = try std.fmt.allocPrint(std.testing.allocator, "{s}/.updates", .{root});
    defer std.testing.allocator.free(update_dir);
    const marker = try std.fmt.allocPrint(std.testing.allocator, "{s}/boot-ok", .{update_dir});
    defer std.testing.allocator.free(marker);
    defer std.Io.Dir.deleteFileAbsolute(std.testing.io, marker) catch {};
    defer std.Io.Dir.deleteDirAbsolute(std.testing.io, update_dir) catch {};
    defer std.Io.Dir.deleteDirAbsolute(std.testing.io, root) catch {};

    try std.Io.Dir.createDirAbsolute(std.testing.io, root, .default_dir);
    try std.Io.Dir.createDirAbsolute(std.testing.io, update_dir, .default_dir);
    try std.testing.expect(update.acknowledgeBootAt(std.testing.io, marker));
}

test "boot acknowledgement creates a marker atomically" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const marker = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/.updates/boot-ok", .{tmp.sub_path});
    defer std.testing.allocator.free(marker);

    try std.testing.expect(update.acknowledgeBootAt(std.testing.io, marker));
    const content = try tmp.dir.readFileAlloc(std.testing.io, ".updates/boot-ok", std.testing.allocator, std.Io.Limit.limited(16));
    defer std.testing.allocator.free(content);
    try std.testing.expectEqualStrings("ok\n", content);
}

test "boot acknowledgement refuses a symlinked update directory" {
    var root_tmp = std.testing.tmpDir(.{});
    defer root_tmp.cleanup();
    var outside_tmp = std.testing.tmpDir(.{});
    defer outside_tmp.cleanup();

    var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const root_path_len = try root_tmp.dir.realPath(std.testing.io, &root_buffer);
    var outside_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const outside_path_len = try outside_tmp.dir.realPath(std.testing.io, &outside_buffer);
    try root_tmp.dir.symLink(std.testing.io, outside_buffer[0..outside_path_len], ".updates", .{ .is_directory = true });

    const marker = try std.fmt.allocPrint(std.testing.allocator, "{s}/.updates/boot-ok", .{root_buffer[0..root_path_len]});
    defer std.testing.allocator.free(marker);
    try std.testing.expect(!update.acknowledgeBootAt(std.testing.io, marker));
    try std.testing.expectError(error.FileNotFound, outside_tmp.dir.openFile(std.testing.io, "boot-ok", .{}));
}

test "boot acknowledgement replaces a marker symlink without following it" {
    var root_tmp = std.testing.tmpDir(.{});
    defer root_tmp.cleanup();
    var outside_tmp = std.testing.tmpDir(.{});
    defer outside_tmp.cleanup();

    try root_tmp.dir.createDir(std.testing.io, ".updates", .default_dir);
    try std.Io.Dir.writeFile(outside_tmp.dir, std.testing.io, .{ .sub_path = "sentinel", .data = "untouched" });
    var outside_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const outside_path_len = try outside_tmp.dir.realPath(std.testing.io, &outside_buffer);
    const outside_marker = try std.fmt.allocPrint(std.testing.allocator, "{s}/sentinel", .{outside_buffer[0..outside_path_len]});
    defer std.testing.allocator.free(outside_marker);
    try root_tmp.dir.symLink(std.testing.io, outside_marker, ".updates/boot-ok", .{});

    var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const root_path_len = try root_tmp.dir.realPath(std.testing.io, &root_buffer);
    const marker = try std.fmt.allocPrint(std.testing.allocator, "{s}/.updates/boot-ok", .{root_buffer[0..root_path_len]});
    defer std.testing.allocator.free(marker);
    try std.testing.expect(update.acknowledgeBootAt(std.testing.io, marker));

    const content = try root_tmp.dir.readFileAlloc(std.testing.io, ".updates/boot-ok", std.testing.allocator, std.Io.Limit.limited(16));
    defer std.testing.allocator.free(content);
    try std.testing.expectEqualStrings("ok\n", content);
    const outside_content = try outside_tmp.dir.readFileAlloc(std.testing.io, "sentinel", std.testing.allocator, std.Io.Limit.limited(16));
    defer std.testing.allocator.free(outside_content);
    try std.testing.expectEqualStrings("untouched", outside_content);
}

test "boot acknowledgement does not follow a temporary marker symlink" {
    var root_tmp = std.testing.tmpDir(.{});
    defer root_tmp.cleanup();
    var outside_tmp = std.testing.tmpDir(.{});
    defer outside_tmp.cleanup();

    try root_tmp.dir.createDir(std.testing.io, ".updates", .default_dir);
    try std.Io.Dir.writeFile(outside_tmp.dir, std.testing.io, .{ .sub_path = "sentinel", .data = "untouched" });
    var outside_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const outside_path_len = try outside_tmp.dir.realPath(std.testing.io, &outside_buffer);
    const outside_marker = try std.fmt.allocPrint(std.testing.allocator, "{s}/sentinel", .{outside_buffer[0..outside_path_len]});
    defer std.testing.allocator.free(outside_marker);
    try root_tmp.dir.symLink(std.testing.io, outside_marker, ".updates/boot-ok.tmp", .{});

    var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const root_path_len = try root_tmp.dir.realPath(std.testing.io, &root_buffer);
    const marker = try std.fmt.allocPrint(std.testing.allocator, "{s}/.updates/boot-ok", .{root_buffer[0..root_path_len]});
    defer std.testing.allocator.free(marker);
    try std.testing.expect(update.acknowledgeBootAt(std.testing.io, marker));

    const content = try outside_tmp.dir.readFileAlloc(std.testing.io, "sentinel", std.testing.allocator, std.Io.Limit.limited(16));
    defer std.testing.allocator.free(content);
    try std.testing.expectEqualStrings("untouched", content);
}
