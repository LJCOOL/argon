//! Exercises the libretro .cht cheat file parser.

const subject = @import("cht.zig");
const std = @import("std");

fn parseText(text: []const u8) !subject.Cht {
    const bytes = try std.testing.allocator.dupe(u8, text);
    return subject.parse(std.testing.allocator, bytes) catch |e| {
        std.testing.allocator.free(bytes);
        return e;
    };
}

test "parses desc and code in index order" {
    var cht = try parseText(
        "cheats = 2\ncheat0_desc = \"Infinite Lives\"\ncheat0_code = \"7E0DBE:09\"\ncheat0_enable = true\n" ++
            "cheat1_desc = \"Moon Jump\"\ncheat1_code = \"A+B\"\n",
    );
    defer cht.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), cht.cheats.len);
    try std.testing.expectEqualStrings("Infinite Lives", cht.cheats[0].desc);
    try std.testing.expectEqualStrings("7E0DBE:09", cht.cheats[0].code);
    try std.testing.expectEqualStrings("Moon Jump", cht.cheats[1].desc);
    try std.testing.expectEqualStrings("A+B", cht.cheats[1].code);
}

test "crlf, quotes and short count" {
    var cht = try parseText("cheats = 5\r\ncheat0_desc = \"One\"\r\ncheat0_code = \"AAAA\"\r\ncheat1_desc = \"Two\"\r\ncheat1_code = \"BBBB\"\r\n");
    defer cht.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), cht.cheats.len);
    try std.testing.expectEqualStrings("One", cht.cheats[0].desc);
    try std.testing.expectEqualStrings("BBBB", cht.cheats[1].code);
}

test "ignores unrelated keys" {
    var cht = try parseText("cheats = 1\ncheat0_address = 123\ncheat0_handler = 1\ncheat0_desc = \"X\"\ncheat0_code = \"Y\"\n");
    defer cht.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), cht.cheats.len);
    try std.testing.expectEqualStrings("Y", cht.cheats[0].code);
}

test "entry missing code is dropped" {
    var cht = try parseText("cheats = 2\ncheat0_desc = \"NoCode\"\ncheat1_desc = \"Has\"\ncheat1_code = \"C\"\n");
    defer cht.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), cht.cheats.len);
    try std.testing.expectEqualStrings("Has", cht.cheats[0].desc);
}

test "missing desc falls back to a numbered name" {
    var cht = try parseText("cheats = 2\ncheat1_code = \"C\"\n");
    defer cht.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), cht.cheats.len);
    try std.testing.expectEqualStrings("Cheat 2", cht.cheats[0].desc);
}

test "no cheats key is malformed" {
    const bytes = try std.testing.allocator.dupe(u8, "cheat0_desc = \"a\"\ncheat0_code = \"b\"\n");
    defer std.testing.allocator.free(bytes);
    try std.testing.expectError(error.Malformed, subject.parse(std.testing.allocator, bytes));
}

test "truncated and hostile input stays in bounds" {
    var cht = try parseText("cheats = 3\ncheat0_desc = \"\ncheat0_code = \"\"\ncheat1_code =\ncheat2_code = \"abc");
    defer cht.deinit(std.testing.allocator);
    try std.testing.expect(cht.cheats.len <= 3);
    var cht2 = try parseText("cheats = 99999\ncheat600_code = \"x\"\ncheat_desc = x\ncheatx_code = y\n=\n");
    defer cht2.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), cht2.cheats.len);
}

test "chtPath" {
    var buf: [256]u8 = undefined;
    const p = subject.chtPath(&buf, "/mnt/SDCARD/Roms/SFC/Super Mario World (USA).sfc") orelse return error.TooLong;
    try std.testing.expectEqualStrings("/mnt/SDCARD/Roms/SFC/Cheats/Super Mario World (USA).cht", p);
    const m = subject.chtPath(&buf, "/mnt/SDCARD/Roms/PS/Game.m3u") orelse return error.TooLong;
    try std.testing.expectEqualStrings("/mnt/SDCARD/Roms/PS/Cheats/Game.cht", m);
    var tiny: [4]u8 = undefined;
    try std.testing.expect(subject.chtPath(&tiny, "/a/b.sfc") == null);
}

test "load returns null for a missing file" {
    try std.testing.expect(subject.load(std.testing.allocator, std.testing.io, "/nonexistent/dir/game.sfc") == null);
}
