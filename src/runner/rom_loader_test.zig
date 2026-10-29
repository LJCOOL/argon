//! Exercises core-free ROM reading and ZIP failure messages.
const std = @import("std");
const subject = @import("rom_loader.zig");
const libretro = @import("libretro.zig");

fn sysInfo(need_fullpath: bool) libretro.c.retro_system_info {
    return .{
        .library_name = null,
        .library_version = null,
        .valid_extensions = null,
        .need_fullpath = need_fullpath,
        .block_extract = false,
    };
}

fn writeRom(tmp: *std.testing.TmpDir, bytes: []const u8) ![:0]u8 {
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "game.gb", .data = bytes });
    return tmp.dir.realPathFileAlloc(std.testing.io, "game.gb", std.testing.allocator);
}

test "read loads plain rom bytes when core lacks need_fullpath" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeRom(&tmp, "ROM!");
    defer std.testing.allocator.free(path);
    var loaded = try subject.read(std.testing.allocator, std.testing.io, "gambatte", path, &.{".gb"}, sysInfo(false));
    defer loaded.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("ROM!", loaded.rom_data.?);
    try std.testing.expectEqual(@as(usize, 4), loaded.game_info.size);
    try std.testing.expect(!loaded.is_zip);
}

test "read passes path only when core needs full path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeRom(&tmp, "ROM!");
    defer std.testing.allocator.free(path);
    var loaded = try subject.read(std.testing.allocator, std.testing.io, "gambatte", path, &.{".gb"}, sysInfo(true));
    defer loaded.deinit(std.testing.allocator);
    try std.testing.expect(loaded.rom_data == null);
    try std.testing.expect(loaded.game_info.data == null);
    try std.testing.expectEqualStrings(path, std.mem.span(loaded.game_info.path));
}

test "read rejects an empty rom" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeRom(&tmp, "");
    defer std.testing.allocator.free(path);
    try std.testing.expectError(error.RomStatFailed, subject.read(std.testing.allocator, std.testing.io, "gambatte", path, &.{".gb"}, sysInfo(false)));
}

test "failure message maps zip errors and ignores plain errors" {
    try std.testing.expectEqualStrings("ZIP contains no ROM for this system", subject.failureMessage(error.NoMatchingRom).?);
    try std.testing.expect(subject.failureMessage(error.RomReadFailed) == null);
}
