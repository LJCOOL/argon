//! Exercises integer prescale selection and virtual bilinear sampling.

const std = @import("std");
const filter = @import("video_filter.zig");

test "sharp bilinear chooses independent integer factors within staging and viewport bounds" {
    const result = filter.prescaleGeometry(320, 240, 746, 560).?;
    try std.testing.expectEqual(@as(u32, 640), result.width);
    try std.testing.expectEqual(@as(u32, 480), result.height);
    const stretched = filter.prescaleGeometry(240, 160, 752, 560).?;
    try std.testing.expectEqual(@as(u32, 720), stretched.width);
    try std.testing.expectEqual(@as(u32, 480), stretched.height);
    const asymmetric = filter.prescaleGeometry(256, 224, 752, 448).?;
    try std.testing.expectEqual(@as(u32, 512), asymmetric.width);
    try std.testing.expectEqual(@as(u32, 448), asymmetric.height);
    const native = filter.prescaleGeometry(640, 480, 752, 560).?;
    try std.testing.expectEqual(@as(u32, 640), native.width);
    try std.testing.expect(filter.prescaleGeometry(0, 240, 746, 560) == null);
    try std.testing.expect(filter.prescaleGeometry(768, 240, 746, 560) == null);
}

test "sharp bilinear samples a virtual integer enlargement before the fractional resize" {
    const pixels = [_]u32{ 0, 0x00ffffff };
    const frame = @import("video_frame.zig").SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var plan: filter.Plan = .{};
    try std.testing.expect(plan.prepare(2, 1, 5, 1, .sharp_bilinear));
    const expected = [_]u32{ 0xff000000, 0xff000000, 0xff808080, 0xffffffff, 0xffffffff };
    for (expected, 0..) |value, x| try std.testing.expectEqual(value, plan.sample(frame, @intCast(x), 0));
}
