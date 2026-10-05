//! Exercises charging layout behavior and regression cases.

const subject = @import("charging_layout.zig");
const Layout = subject.TestAccess.Layout;
const geometry = subject.geometry;

const std = @import("std");

test "charging hierarchy fits each supported viewport and integer scale" {
    for ([_]Layout{ Layout.init(752, 560, null, 2), Layout.init(1024, 768, null, 3), Layout.init(320, 240, null, 1), Layout.init(1025, 769, 2, 3) }) |layout| {
        const g = geometry(layout);
        const scale: f64 = @floatFromInt(layout.scale);
        try std.testing.expectEqual(g.center_x, g.body_left + g.body_width / 2);
        try std.testing.expect(g.body_left >= g.clip_left);
        try std.testing.expect(g.body_left + g.body_width <= g.clip_right);
        try std.testing.expect(g.body_top >= @as(f64, @floatFromInt(layout.origin_y)));
        try std.testing.expect(g.body_top + g.body_height < g.pct_y - g.font_size);
        try std.testing.expect(g.pct_y < g.label_y - g.supporting_font_size);
        try std.testing.expect(g.label_y < g.warning_y - g.supporting_font_size);
        try std.testing.expect(g.warning_y < g.hint_y - 34 * scale);
        try std.testing.expect(g.hint_y + 8 * scale < @as(f64, @floatFromInt(layout.origin_y + layout.px(layout.viewport_height))));
    }
}

test "missing and invalid charging scale use the device default" {
    const missing = geometry(Layout.init(1024, 768, null, 3));
    const zero = geometry(Layout.init(1024, 768, 0, 3));
    const too_large = geometry(Layout.init(1024, 768, 4, 3));
    try std.testing.expectEqual(@as(f64, 144), missing.body_width);
    try std.testing.expectEqual(missing.body_width, zero.body_width);
    try std.testing.expectEqual(missing.body_width, too_large.body_width);
    try std.testing.expectEqual(@as(f64, 54), too_large.font_size);
}
