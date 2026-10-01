//! Exercises recents behavior and regression cases.

const subject = @import("recents.zig");
const MAX_RECENTS = subject.MAX_RECENTS;
const RECENTS_READ_BUF = subject.TestAccess.RECENTS_READ_BUF;
const argon_mod = subject.TestAccess.argon_mod;
const browse = subject.TestAccess.browse;
const buildRecentsList = subject.buildRecentsList;
const dupeRecentsList = subject.dupeRecentsList;
const recordRecent = subject.recordRecent;
const std = @import("std");

fn testSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

fn absTmpPath(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    const n = try tmp.dir.realPath(std.testing.io, buf);
    return buf[0..n];
}

fn readFixtureFile(io: std.Io, path: []const u8, buf: []u8) !usize {
    var f = try std.Io.Dir.openFileAbsolute(io, path, .{});
    defer f.close(io);
    return f.readPositionalAll(io, buf, 0);
}

test "recents: buildRecentsList drops stale entries" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/GB (Game Boy)/Sonic.gb", .data = "x" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);

    const content = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/Roms/GB (Game Boy)/Sonic.gb\nGB\t{s}/Roms/GB (Game Boy)/Gone.gb\n", .{ abs, abs });
    defer std.testing.allocator.free(content);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content });

    const systems = [_]argon_mod.System{testSystem()};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expect(std.mem.endsWith(u8, list[0].file_path, "Sonic.gb"));
    try std.testing.expectEqual(false, list[0].is_bundle);
}

test "recents: buildRecentsList empty-on-missing file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);

    const systems = [_]argon_mod.System{testSystem()};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 0), list.len);
}

test "recents: recordRecent dedupes and prepends" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);
    const seed = try std.fmt.allocPrint(std.testing.allocator, "MD\t{s}/streets.md\nGB\t{s}/sonic.gb\n", .{ abs, abs });
    defer std.testing.allocator.free(seed);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = seed });

    const re_recorded = try std.fmt.allocPrint(std.testing.allocator, "{s}/sonic.gb", .{abs});
    defer std.testing.allocator.free(re_recorded);
    recordRecent(std.testing.io, recents_path, "GB", re_recorded);

    var buf: [RECENTS_READ_BUF]u8 = undefined;
    const n = try readFixtureFile(std.testing.io, recents_path, &buf);
    const expected = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/sonic.gb\nMD\t{s}/streets.md\n", .{ abs, abs });
    defer std.testing.allocator.free(expected);
    try std.testing.expectEqualStrings(expected, buf[0..n]);
}

test "recents: dupeRecentsList deep-copies" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/GB (Game Boy)/Sonic.gb", .data = "x" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);
    const content = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/Roms/GB (Game Boy)/Sonic.gb\n", .{abs});
    defer std.testing.allocator.free(content);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content });

    const systems = [_]argon_mod.System{testSystem()};
    const src = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, src);
    const dup = try dupeRecentsList(std.testing.allocator, src);
    defer browse.freeRomList(std.testing.allocator, dup);

    try std.testing.expectEqual(@as(usize, 1), dup.len);

    try std.testing.expect(dup[0].display_name.ptr != src[0].display_name.ptr);
    try std.testing.expect(dup[0].file_path.ptr != src[0].file_path.ptr);
    try std.testing.expectEqualStrings(src[0].display_name, dup[0].display_name);
    try std.testing.expectEqualStrings(src[0].file_path, dup[0].file_path);
    try std.testing.expect(dup[0].system == src[0].system);
    try std.testing.expectEqual(src[0].is_bundle, dup[0].is_bundle);
}

test "recents: bundle M3U entry survives when its bundle dir exists" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/PS1 (PlayStation)/Crash Bandicoot");
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);
    const content = try std.fmt.allocPrint(std.testing.allocator, "PS1\t{s}/Roms/PS1 (PlayStation)/Crash Bandicoot/Crash Bandicoot.m3u\n", .{abs});
    defer std.testing.allocator.free(content);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content });

    var ps1 = testSystem();
    ps1.tag = @constCast("PS1");
    const systems = [_]argon_mod.System{ps1};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expectEqual(false, list[0].is_bundle);
    try std.testing.expect(std.mem.endsWith(u8, list[0].file_path, "Crash Bandicoot.m3u"));

    try std.testing.expectEqualStrings("Crash Bandicoot", list[0].display_name);
}

test "recents: buildRecentsList drops entries whose path matches neither dir nor file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);

    const content = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/Roms/GB (Game Boy)/Gone.gb\n", .{abs});
    defer std.testing.allocator.free(content);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content });

    const systems = [_]argon_mod.System{testSystem()};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 0), list.len);
}

test "recents: buildRecentsList drops a partial trailing line (WR-04)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/GB (Game Boy)/Sonic.gb", .data = "x" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);

    const content = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/Roms/GB (Game Boy)/Sonic.gb\nGB\t{s}/Roms/GB (Game Boy)/cut-off", .{ abs, abs });
    defer std.testing.allocator.free(content);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content });

    const systems = [_]argon_mod.System{testSystem()};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expect(std.mem.endsWith(u8, list[0].file_path, "Sonic.gb"));
}

test "recents: malformed lines are dropped, valid lines survive (Pitfall 10)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/GB (Game Boy)/Sonic.gb", .data = "x" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);

    const content = try std.fmt.allocPrint(
        std.testing.allocator,
        "GB\t{s}/Roms/GB (Game Boy)/Crlf.gb\r\n" ++
            "\r\n" ++
            "no-tab-line {s}/Roms/GB (Game Boy)/Sonic.gb\n" ++
            "\t{s}/Roms/GB (Game Boy)/Sonic.gb\n" ++
            "GB\t\n" ++
            "GB\t{s}/Roms/GB (Game Boy)/Sonic.gb\n",
        .{ abs, abs, abs, abs },
    );
    defer std.testing.allocator.free(content);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content });

    const systems = [_]argon_mod.System{testSystem()};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expect(std.mem.endsWith(u8, list[0].file_path, "Sonic.gb"));
}

test "recents: buildRecentsList caps at MAX_RECENTS = 20 (D-07)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "BundleDir");
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);
    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(std.testing.allocator);
    var i: usize = 0;
    while (i < 25) : (i += 1) {
        const line = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/BundleDir/f{d}.m3u\n", .{ abs, i });
        defer std.testing.allocator.free(line);
        try content.appendSlice(std.testing.allocator, line);
    }
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content.items });

    const systems = [_]argon_mod.System{testSystem()};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(MAX_RECENTS, list.len);

    try std.testing.expect(std.mem.endsWith(u8, list[0].file_path, "f0.m3u"));
}

test "recents: recordRecent writes a single entry when the file is missing" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);
    const path = try std.fmt.allocPrint(std.testing.allocator, "{s}/Roms/GB (Game Boy)/Sonic.gb", .{abs});
    defer std.testing.allocator.free(path);
    recordRecent(std.testing.io, recents_path, "GB", path);

    var buf: [RECENTS_READ_BUF]u8 = undefined;
    const n = try readFixtureFile(std.testing.io, recents_path, &buf);
    const expected = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/Roms/GB (Game Boy)/Sonic.gb\n", .{abs});
    defer std.testing.allocator.free(expected);
    try std.testing.expectEqualStrings(expected, buf[0..n]);
}

test "recents: recordRecent applies no cap — 25 entries stay 26 (D-07, Pitfall 9)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);
    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(std.testing.allocator);
    var i: usize = 0;
    while (i < 25) : (i += 1) {
        const line = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/f{d}.gb\n", .{ abs, i });
        defer std.testing.allocator.free(line);
        try content.appendSlice(std.testing.allocator, line);
    }
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = content.items });

    const new_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/new.gb", .{abs});
    defer std.testing.allocator.free(new_path);
    recordRecent(std.testing.io, recents_path, "GB", new_path);

    var buf: [RECENTS_READ_BUF]u8 = undefined;
    const n = try readFixtureFile(std.testing.io, recents_path, &buf);
    const content_out = buf[0..n];

    var lines: usize = 0;
    for (content_out) |c| {
        if (c == '\n') lines += 1;
    }
    try std.testing.expectEqual(@as(usize, 26), lines);
    const prefix = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/new.gb\n", .{abs});
    defer std.testing.allocator.free(prefix);
    try std.testing.expect(std.mem.startsWith(u8, content_out, prefix));
    try std.testing.expect(std.mem.endsWith(u8, content_out, "f24.gb\n"));
}

test "recents: record-then-rebuild round trip yields the recorded entry at top" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/GB (Game Boy)/Sonic.gb", .data = "x" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = try absTmpPath(&tmp, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs});
    defer std.testing.allocator.free(recents_path);
    const path = try std.fmt.allocPrint(std.testing.allocator, "{s}/Roms/GB (Game Boy)/Sonic.gb", .{abs});
    defer std.testing.allocator.free(path);

    recordRecent(std.testing.io, recents_path, "GB", path);

    const systems = [_]argon_mod.System{testSystem()};
    const list = try buildRecentsList(std.testing.allocator, std.testing.io, recents_path, &systems);
    defer browse.freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expectEqualStrings("GB", list[0].system.tag);
    try std.testing.expect(std.mem.endsWith(u8, list[0].file_path, "Sonic.gb"));
    try std.testing.expectEqualStrings("Sonic", list[0].display_name);
    try std.testing.expectEqual(false, list[0].is_bundle);
}
