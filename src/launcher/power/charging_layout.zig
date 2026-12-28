//! Computes charging indicator geometry from the shared layout.

const Layout = @import("ui_layout");

/// Describes scaled charging indicators and viewport clipping coordinates.
pub const Geometry = struct {
    /// Positions the battery outline horizontally.
    body_left: f64,
    /// Positions the battery above the percentage.
    body_top: f64,
    /// Sets the scaled battery width.
    body_width: f64,
    /// Sets the scaled battery height.
    body_height: f64,
    /// Rounds the battery corners.
    body_radius: f64,
    /// Sets the percentage text anchor.
    pct_y: f64,
    /// Sets the charging-status text anchor.
    label_y: f64,
    /// Reserves a separate shutdown-warning text anchor.
    warning_y: f64,
    /// Positions the power hint near the viewport bottom.
    hint_y: f64,
    /// Centres status text within the viewport.
    center_x: f64,
    /// Centres the status group vertically.
    center_y: f64,
    /// Sets the bold percentage font size.
    font_size: f64,
    /// Sets the supporting text font size.
    supporting_font_size: f64,
    /// Clips text to the viewport left edge.
    clip_left: f32,
    /// Clips text to the viewport right edge.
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
    const body_width = 48 * scale;
    const body_height = 28 * scale;
    const body_top = center_y - 66 * scale;
    const body_left = center_x - body_width / 2;
    return .{
        .body_left = body_left,
        .body_top = body_top,
        .body_width = body_width,
        .body_height = body_height,
        .body_radius = 3 * scale,
        .pct_y = center_y - 10 * scale,
        .label_y = center_y + 14 * scale,
        .warning_y = center_y + 40 * scale,
        .hint_y = top + height - 20 * scale,
        .center_x = center_x,
        .center_y = center_y,
        .font_size = 18 * scale,
        .supporting_font_size = 14 * scale,
        .clip_left = @floatCast(left),
        .clip_right = @floatCast(left + width),
    };
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
} else struct {};
