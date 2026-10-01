//! Exercises render frame behavior and regression cases.

const subject = @import("render_frame.zig");
const LIST_PITCH = subject.LIST_PITCH;
const LauncherMetrics = subject.LauncherMetrics;
const Layout = subject.Layout;
const selectionBarY = subject.selectionBarY;
const selectionBarYAt = subject.selectionBarYAt;

const std = @import("std");

test "launcher list pitch uses the shared 44 pixel contract" {
    try std.testing.expectEqual(@as(u32, 44), LIST_PITCH);
}

test "launcher metrics preserve Flip geometry and expand Brick rows" {
    const flip = LauncherMetrics.init(Layout.init(752, 560, null, 2));
    try std.testing.expectEqual(@as(u32, 44), flip.row_pitch);
    try std.testing.expectEqual(@as(u32, 32), flip.body_font);
    try std.testing.expectEqual(@as(u32, 55), flip.list_top);
    try std.testing.expectEqual(@as(usize, 9), flip.list_capacity);
    try std.testing.expectEqual(@as(f64, 8), flip.bar_margin_x);
    try std.testing.expectEqual(@as(f64, 752), flip.clip_right);
    const brick = LauncherMetrics.init(Layout.init(1024, 768, null, 3));
    try std.testing.expectEqual(@as(u32, 66), brick.row_pitch);
    try std.testing.expectEqual(@as(u32, 48), brick.body_font);
    try std.testing.expectEqual(@as(u32, 82), brick.list_top);
    try std.testing.expectEqual(@as(usize, 8), brick.list_capacity);
    try std.testing.expectEqual(@as(f64, 1023), brick.clip_right);
}

test "Brick selected bar follows scaled row midpoint and scroll" {
    const metrics = LauncherMetrics.init(Layout.init(1024, 768, null, 3));
    try std.testing.expectApproxEqAbs(@as(f64, 166.0), metrics.selectionBarYAt(1.0, 0), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 166.0), metrics.selectionBarYAt(2.0, 1), 0.001);
    try std.testing.expectEqual(@as(u32, 148), metrics.rowTop(1));
}

test "launcher selection bar sits ten pixels above row midpoint" {
    try std.testing.expectEqual(@as(u32, 65), selectionBarY(55, 40));
}

test "launcher selection bar follows a fractional row position" {
    try std.testing.expectApproxEqAbs(@as(f64, 89.0), selectionBarYAt(0.5, 0, 44), 0.001);
}

test "launcher selection bar keeps its viewport row when the list scrolls" {
    try std.testing.expectApproxEqAbs(@as(f64, 111.0), selectionBarYAt(1.0, 0, 44), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 111.0), selectionBarYAt(2.0, 1, 44), 0.001);
}
