//! Exercises the enabled cheat set and its persistence helpers.

const subject = @import("cheat_set.zig");
const cht_mod = @import("cht.zig");
const std = @import("std");
const builtin = @import("builtin");

fn parseText(text: []const u8) !cht_mod.Cht {
    const bytes = try std.testing.allocator.dupe(u8, text);
    return cht_mod.parse(std.testing.allocator, bytes) catch |e| {
        std.testing.allocator.free(bytes);
        return e;
    };
}

const abc =
    "cheats = 3\ncheat0_desc = \"A\"\ncheat0_code = \"1\"\ncheat1_desc = \"B\"\ncheat1_code = \"2\"\n" ++
    "cheat2_desc = \"C\"\ncheat2_code = \"3\"\n";
const xxy =
    "cheats = 3\ncheat0_desc = \"X\"\ncheat0_code = \"1\"\ncheat1_desc = \"X\"\ncheat1_code = \"2\"\n" ++
    "cheat2_desc = \"Y\"\ncheat2_code = \"3\"\n";

test "encode then decode round-trips" {
    var cht = try parseText(abc);
    defer cht.deinit(std.testing.allocator);
    var set = try subject.Set.init(std.testing.allocator, cht.cheats.len);
    defer set.deinit(std.testing.allocator);
    set.toggle(0);
    set.toggle(2);
    try std.testing.expect(set.anyOn());
    const bytes = try subject.encode(std.testing.allocator, &cht, &set);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqualStrings("A\nC\n", bytes);
    var back = try subject.Set.init(std.testing.allocator, 3);
    defer back.deinit(std.testing.allocator);
    subject.decodeInto(&cht, &back, bytes);
    try std.testing.expectEqualSlices(bool, &.{ true, false, true }, back.on);
    back.clear();
    try std.testing.expect(!back.anyOn());
    const empty = try subject.encode(std.testing.allocator, &cht, &back);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
}

test "unknown names are skipped and pruned" {
    var cht = try parseText(abc);
    defer cht.deinit(std.testing.allocator);
    var set = try subject.Set.init(std.testing.allocator, 3);
    defer set.deinit(std.testing.allocator);
    subject.decodeInto(&cht, &set, "A\nGone\n");
    try std.testing.expectEqualSlices(bool, &.{ true, false, false }, set.on);
    const bytes = try subject.encode(std.testing.allocator, &cht, &set);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqualStrings("A\n", bytes);
}

test "duplicate descriptions match by occurrence" {
    var cht = try parseText(xxy);
    defer cht.deinit(std.testing.allocator);
    var set = try subject.Set.init(std.testing.allocator, 3);
    defer set.deinit(std.testing.allocator);
    subject.decodeInto(&cht, &set, "X\nX\n");
    try std.testing.expectEqualSlices(bool, &.{ true, true, false }, set.on);
    subject.decodeInto(&cht, &set, "X\n");
    try std.testing.expectEqualSlices(bool, &.{ true, false, false }, set.on);
}

test "crlf lines decode" {
    var cht = try parseText(abc);
    defer cht.deinit(std.testing.allocator);
    var set = try subject.Set.init(std.testing.allocator, 3);
    defer set.deinit(std.testing.allocator);
    subject.decodeInto(&cht, &set, "B\r\nC\r\n");
    try std.testing.expectEqualSlices(bool, &.{ false, true, true }, set.on);
}

test "sidecarPath" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/s/state_00000000000000000003.cheats", subject.sidecarPath(&buf, "/s/state_00000000000000000003.state").?);
    try std.testing.expectEqualStrings("/s/restore.cheats", subject.sidecarPath(&buf, "/s/restore.state").?);
    try std.testing.expectEqualStrings("/x/game.auto.cheats", subject.sidecarPath(&buf, "/x/game.auto").?);
    try std.testing.expectEqualStrings("/d/cheats.enabled", subject.enabledPath(&buf, "/d").?);
}

test "sidecarHasCheats and file round trip" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&pb, "{s}/a.cheats", .{root_buf[0..root_len]});
    try std.testing.expect(!subject.sidecarHasCheats(path));
    try std.testing.expect(subject.readFile(std.testing.allocator, path) == null);
    try std.testing.expect(subject.writeFile(path, ""));
    try std.testing.expect(!subject.sidecarHasCheats(path));
    try std.testing.expect(subject.writeFile(path, "A\n"));
    try std.testing.expect(subject.sidecarHasCheats(path));
    const got = subject.readFile(std.testing.allocator, path).?;
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("A\n", got);
}

test "sidecarHasCheats sees a cheat after a long blank prefix" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&pb, "{s}/big.cheats", .{root_buf[0..root_len]});
    const data = try std.testing.allocator.alloc(u8, 200 * 1024);
    defer std.testing.allocator.free(data);
    @memset(data, '\n');
    data[data.len - 2] = 'A';
    try std.testing.expect(subject.writeFile(path, data));
    try std.testing.expect(subject.sidecarHasCheats(path));
}
