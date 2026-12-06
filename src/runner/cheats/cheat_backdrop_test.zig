const std = @import("std");
const core_frame = @import("core_frame");
const backdrop = @import("cheat_backdrop.zig");

test "backdrop dims the game frame scaled to fit" {
    // 2x2 xrgb frame, white everywhere; screen 4x2 so it letterboxes to 2x2 centred.
    const px = [_]u32{ 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff };
    const frame: core_frame.FrameView = .{ .width = 2, .height = 2, .format = .xrgb8888, .pixels = std.mem.sliceAsBytes(&px) };
    var out: [8]u32 = undefined;
    backdrop.paint(&out, 4, 2, false, frame, 0xff000000);
    try std.testing.expectEqual(@as(u32, 0xff000000), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff7f7f7f), out[1]);
    try std.testing.expectEqual(@as(u32, 0xff7f7f7f), out[2]);
    try std.testing.expectEqual(@as(u32, 0xff000000), out[3]);
}

test "backdrop reads rgb565 and honours panel rotation" {
    // 2x1 frame: red then blue. Screen 2x1, rotated 180 swaps them.
    const px = [_]u16{ 0xf800, 0x001f };
    const frame: core_frame.FrameView = .{ .width = 2, .height = 1, .format = .rgb565, .pixels = std.mem.sliceAsBytes(&px) };
    var out: [2]u32 = undefined;
    backdrop.paint(&out, 2, 1, true, frame, 0xff000000);
    try std.testing.expectEqual(@as(u32, 0xff00007f), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff7f0000), out[1]);
}

test "backdrop falls back to the dimmed theme background without a frame" {
    var out: [4]u32 = undefined;
    backdrop.paint(&out, 2, 2, false, null, 0xff204060);
    for (out) |p| try std.testing.expectEqual(@as(u32, 0xff102030), p);
}

test "backdrop dims an already composed frame in place" {
    var px = [_]u32{ 0xffffffff, 0xff204060, 0x00000000 };
    backdrop.dimInPlace(&px);
    try std.testing.expectEqual(@as(u32, 0xff7f7f7f), px[0]);
    try std.testing.expectEqual(@as(u32, 0xff102030), px[1]);
    try std.testing.expectEqual(@as(u32, 0xff000000), px[2]);
}
