//! Computes charging indicator geometry from the shared layout.

const std = @import("std");
const Layout = @import("ui_layout");

/// Describes scaled charging indicators and viewport clipping coordinates.
pub const Geometry = struct {
    body_left: f64,
    body_top: f64,
    body_width: f64,
    body_height: f64,
    body_radius: f64,
    bolt_x: f64,
    bolt_top: f64,
    pct_y: f64,
    pct_x: f64,
    center_x: f64,
    center_y: f64,
    font_size: f64,
    clip_left: f32,
    clip_right: f32,
};

/// Derives charging indicator positions and sizes from the selected layout.
pub fn geometry(layout: Layout) Geometry {
    const scale: f64 = @floatFromInt(layout.scale);
    const left: f64 = @floatFromInt(layout.origin_x);
    const top: f64 = @floatFromInt(layout.origin_y);
    const width: f64 = @floatFromInt(layout.px(layout.viewport_width));
    const height: f64 = @floatFromInt(layout.px(layout.viewport_height));
    const center_x = left + width / 2;
    const center_y = top + height / 2;
    const body_width = 40 * scale;
    const body_height = 24 * scale;
    const body_top = center_y - body_height / 2 - 12 * scale;
    const body_left = center_x - body_width / 2;
    return .{
        .body_left = body_left,
        .body_top = body_top,
        .body_width = body_width,
        .body_height = body_height,
        .body_radius = 3 * scale,
        .bolt_x = body_left - 12 * scale,
        .bolt_top = body_top + 3 * scale,
        .pct_y = body_top + body_height + 24 * scale,
        .pct_x = center_x - 12 * scale,
        .center_x = center_x,
        .center_y = center_y,
        .font_size = 16 * scale,
        .clip_left = @floatCast(left),
        .clip_right = @floatCast(left + width),
    };
}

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
