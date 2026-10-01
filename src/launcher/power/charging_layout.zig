//! Computes charging indicator geometry from the shared layout.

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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
} else struct {};
