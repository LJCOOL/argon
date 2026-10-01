//! Exercises charging layout behavior and regression cases.

const subject = @import("charging_layout.zig");
const Layout = subject.TestAccess.Layout;
const geometry = subject.geometry;

const std = @import("std");

test "Flip charging geometry preserves 2x pixels" {
    const g = geometry(Layout.init(752, 560, null, 2));
    try std.testing.expectEqual(@as(f64, 336), g.body_left);
    try std.testing.expectEqual(@as(f64, 232), g.body_top);
    try std.testing.expectEqual(@as(f64, 80), g.body_width);
    try std.testing.expectEqual(@as(f64, 48), g.body_height);
    try std.testing.expectEqual(@as(f64, 32), g.font_size);
    try std.testing.expectEqual(@as(f64, 328), g.pct_y);
    try std.testing.expectEqual(@as(f64, 352), g.pct_x);
}

test "Brick charging geometry renders 3x pixels inside native viewport" {
    const g = geometry(Layout.init(1024, 768, null, 3));
    try std.testing.expectEqual(@as(f64, 451.5), g.body_left);
    try std.testing.expectEqual(@as(f64, 312), g.body_top);
    try std.testing.expectEqual(@as(f64, 120), g.body_width);
    try std.testing.expectEqual(@as(f64, 72), g.body_height);
    try std.testing.expectEqual(@as(f64, 48), g.font_size);
    try std.testing.expect(g.bolt_x - 21 >= g.clip_left);
    try std.testing.expect(g.body_left + g.body_width <= g.clip_right);
}

test "charging geometry uses selected scale and centered remainder" {
    const g = geometry(Layout.init(1025, 769, 2, 3));
    try std.testing.expectEqual(@as(f64, 80), g.body_width);
    try std.testing.expectEqual(@as(f64, 32), g.font_size);
    try std.testing.expectEqual(@as(f64, 512), g.center_x);
    try std.testing.expectEqual(@as(f32, 0), g.clip_left);
    try std.testing.expectEqual(@as(f32, 1024), g.clip_right);
}

test "missing and invalid charging scale use the device default" {
    const missing = geometry(Layout.init(1024, 768, null, 3));
    const zero = geometry(Layout.init(1024, 768, 0, 3));
    const too_large = geometry(Layout.init(1024, 768, 4, 3));
    try std.testing.expectEqual(@as(f64, 120), missing.body_width);
    try std.testing.expectEqual(missing.body_width, zero.body_width);
    try std.testing.expectEqual(missing.body_width, too_large.body_width);
    try std.testing.expectEqual(@as(f64, 48), too_large.font_size);
}
