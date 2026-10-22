const std = @import("std");
const panel_order = @import("panel_order.zig");
const Rect = @import("frame_request.zig").Rect;

test "rotated_180 mirrors indices, points, and rects" {
    const o = .rotated_180;
    try std.testing.expectEqual(@as(usize, 9), panel_order.index(o, 0, 10));
    try std.testing.expectEqual(@as(usize, 0), panel_order.index(o, 9, 10));
    const p = panel_order.point(o, 0, 0, 752, 560);
    try std.testing.expectEqual(@as(u32, 751), p.x);
    try std.testing.expectEqual(@as(u32, 559), p.y);
    const r = panel_order.rect(o, .{ .x = 10, .y = 20, .width = 30, .height = 40 }, 752, 560);
    try std.testing.expectEqual(Rect{ .x = 712, .y = 500, .width = 30, .height = 40 }, r);
    try std.testing.expect(panel_order.reversesRows(o));
    try std.testing.expect(panel_order.reversesColumns(o));
}

test "upright keeps indices, points, and rects" {
    const o = .upright;
    try std.testing.expectEqual(@as(usize, 0), panel_order.index(o, 0, 10));
    try std.testing.expectEqual(@as(usize, 9), panel_order.index(o, 9, 10));
    const p = panel_order.point(o, 3, 4, 752, 560);
    try std.testing.expectEqual(@as(u32, 3), p.x);
    try std.testing.expectEqual(@as(u32, 4), p.y);
    const in = Rect{ .x = 10, .y = 20, .width = 30, .height = 40 };
    try std.testing.expectEqual(in, panel_order.rect(o, in, 752, 560));
    try std.testing.expect(!panel_order.reversesRows(o));
    try std.testing.expect(!panel_order.reversesColumns(o));
}
