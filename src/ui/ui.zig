//! Draws rounded widgets into caller-owned surfaces.

const std = @import("std");
const z2d = @import("z2d");

/// Gives the standard progress-bar corner radius.
pub const BAR_RADIUS: f64 = 8.0;
/// Gives the standard card corner radius.
pub const CARD_RADIUS: f64 = 8.0;
/// Gives the standard badge corner radius.
pub const BADGE_RADIUS: f64 = 8.0;
/// Gives the standard translucent card alpha.
pub const CARD_ALPHA: u8 = 153;

/// Selects widget fill or stroke rendering.
pub const DrawMode = enum {
    /// Fills the generated path.
    fill,
    /// Strokes the generated path.
    stroke,
};

/// Reports invalid geometry values.
pub const Error = error{InvalidGeometry};

/// Converts packed ARGB into z2d channels.
pub fn argbFromU32(color: u32) z2d.pixel.ARGB {
    return .{
        .b = @truncate(color),
        .g = @truncate(color >> 8),
        .r = @truncate(color >> 16),
        .a = @truncate(color >> 24),
    };
}

/// Applies alpha and replaces pixel alpha.
pub fn withAlpha(color: z2d.pixel.ARGB, alpha: u8) z2d.pixel.ARGB {
    return .{
        .b = @intCast(@as(u32, color.b) * alpha / 255),
        .g = @intCast(@as(u32, color.g) * alpha / 255),
        .r = @intCast(@as(u32, color.r) * alpha / 255),
        .a = alpha,
    };
}

fn relativeLuminance(color: u32) f64 {
    const red = @as(f64, @floatFromInt(@as(u8, @truncate(color >> 16)))) / 255.0;
    const green = @as(f64, @floatFromInt(@as(u8, @truncate(color >> 8)))) / 255.0;
    const blue = @as(f64, @floatFromInt(@as(u8, @truncate(color)))) / 255.0;

    const linearRed = if (red <= 0.03928) red / 12.92 else std.math.pow(f64, (red + 0.055) / 1.055, 2.4);
    const linearGreen = if (green <= 0.03928) green / 12.92 else std.math.pow(f64, (green + 0.055) / 1.055, 2.4);
    const linearBlue = if (blue <= 0.03928) blue / 12.92 else std.math.pow(f64, (blue + 0.055) / 1.055, 2.4);

    return 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue;
}

/// Computes WCAG contrast ratio between packed ARGB colors; alpha is ignored.
pub fn contrastRatio(foreground: u32, background: u32) f64 {
    const foreground_luminance = relativeLuminance(foreground);
    const background_luminance = relativeLuminance(background);
    const lighter = @max(foreground_luminance, background_luminance);
    const darker = @min(foreground_luminance, background_luminance);
    return (lighter + 0.05) / (darker + 0.05);
}

/// Chooses the candidate with higher contrast against an accent-filled control.
pub fn accentTextColour(accent: u32, background: u32, foreground: u32) u32 {
    if (contrastRatio(background, accent) > contrastRatio(foreground, accent)) return background;
    return foreground;
}

fn validNumber(value: f64) bool {
    return std.math.isFinite(value) and value >= 0.0;
}

fn validateGeometry(x: f64, y: f64, width: f64, height: f64, radius: f64, allow_offscreen_origin: bool) Error!void {
    const valid_origin = std.math.isFinite(x) and std.math.isFinite(y) and
        (allow_offscreen_origin or (x >= 0.0 and y >= 0.0));
    if (!valid_origin or !validNumber(width) or !validNumber(height) or !validNumber(radius)) {
        return error.InvalidGeometry;
    }
    if (radius > @min(width, height) / 2.0) return error.InvalidGeometry;
}

fn pathRoundedRect(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64) !void {
    ctx.resetPath();
    if (width == 0.0 or height == 0.0) return;
    try ctx.moveTo(x + radius, y);
    try ctx.lineTo(x + width - radius, y);
    try ctx.arc(x + width - radius, y + radius, radius, -std.math.pi / 2.0, 0.0);
    try ctx.lineTo(x + width, y + height - radius);
    try ctx.arc(x + width - radius, y + height - radius, radius, 0.0, std.math.pi / 2.0);
    try ctx.lineTo(x + radius, y + height);
    try ctx.arc(x + radius, y + height - radius, radius, std.math.pi / 2.0, std.math.pi);
    try ctx.lineTo(x, y + radius);
    try ctx.arc(x + radius, y + radius, radius, std.math.pi, 3.0 * std.math.pi / 2.0);
    try ctx.closePath();
}

fn roundedRectImpl(
    ctx: *z2d.Context,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    radius: f64,
    color: z2d.pixel.ARGB,
    mode: DrawMode,
    line_width: f64,
    allow_offscreen_origin: bool,
) !void {
    try validateGeometry(x, y, width, height, radius, allow_offscreen_origin);
    if (!validNumber(line_width)) return error.InvalidGeometry;
    try pathRoundedRect(ctx, x, y, width, height, radius);
    if (width == 0.0 or height == 0.0) return;
    ctx.setSourceToPixel(.{ .argb = color });
    switch (mode) {
        .fill => try fillPath(ctx),
        .stroke => {
            ctx.setLineWidth(line_width);
            try strokePath(ctx);
        },
    }
}

/// Fills the current path unless it lies wholly left of or above the surface.
/// z2d 0.11 panics on a shape whose right or bottom edge rounds to exactly zero.
pub fn fillPath(ctx: *z2d.Context) !void {
    if (pathOffscreen(ctx, 0.0)) return;
    try ctx.fill();
}

/// Strokes the current path unless its widened bounds lie wholly left of or above the surface.
pub fn strokePath(ctx: *z2d.Context) !void {
    if (pathOffscreen(ctx, ctx.line_width / 2.0)) return;
    try ctx.stroke();
}

fn pathOffscreen(ctx: *const z2d.Context, margin: f64) bool {
    var max_x = -std.math.inf(f64);
    var max_y = -std.math.inf(f64);
    for (ctx.path.nodes.items) |node| {
        switch (node) {
            .move_to => |n| growMax(&max_x, &max_y, n.point),
            .line_to => |n| growMax(&max_x, &max_y, n.point),
            .curve_to => |n| {
                growMax(&max_x, &max_y, n.p1);
                growMax(&max_x, &max_y, n.p2);
                growMax(&max_x, &max_y, n.p3);
            },
            .close_path => {},
        }
    }
    return max_x + margin <= 0.0 or max_y + margin <= 0.0;
}

fn growMax(max_x: *f64, max_y: *f64, point: anytype) void {
    max_x.* = @max(max_x.*, point.x);
    max_y.* = @max(max_y.*, point.y);
}

/// Draws rounded rectangles; invalid geometry errors.
pub fn roundedRect(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, color: z2d.pixel.ARGB, mode: DrawMode, line_width: f64) !void {
    return roundedRectImpl(ctx, x, y, width, height, radius, color, mode, line_width, false);
}

/// Draws a rounded rectangle whose origin may lie outside the surface for clipped transitions.
pub fn roundedRectClipped(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, color: z2d.pixel.ARGB, mode: DrawMode, line_width: f64) !void {
    return roundedRectImpl(ctx, x, y, width, height, radius, color, mode, line_width, true);
}

fn barImpl(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, fraction: f64, color: z2d.pixel.ARGB, allow_offscreen_origin: bool) !void {
    try validateGeometry(x, y, width, height, radius, allow_offscreen_origin);
    if (!std.math.isFinite(fraction) or fraction < 0.0) return error.InvalidGeometry;
    const clamped = @min(fraction, 1.0);
    if (clamped == 0.0 or width == 0.0 or height == 0.0) return;
    try roundedRectImpl(ctx, x, y, width * clamped, height, @min(radius, width * clamped / 2.0), color, .fill, 0.0, allow_offscreen_origin);
}

/// Draws a clamped fractional progress bar.
pub fn bar(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, fraction: f64, color: z2d.pixel.ARGB) !void {
    return barImpl(ctx, x, y, width, height, radius, fraction, color, false);
}

/// Draws a clamped fractional progress bar whose origin may lie outside the surface.
pub fn barClipped(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, fraction: f64, color: z2d.pixel.ARGB) !void {
    return barImpl(ctx, x, y, width, height, radius, fraction, color, true);
}

/// Draws a filled rounded chip.
pub fn chip(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, color: z2d.pixel.ARGB) !void {
    try validateGeometry(x, y, width, height, @min(width, height) / 2.0, false);
    try roundedRect(ctx, x, y, width, height, @min(width, height) / 2.0, color, .fill, 0.0);
}

/// Draws a filled rounded badge.
pub fn badge(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, color: z2d.pixel.ARGB) !void {
    try chip(ctx, x, y, width, height, color);
}

/// Draws a spinner with wrapping revolution phase; rejects non-positive or non-finite radii and non-finite phases with `error.InvalidGeometry`.
pub fn spinner(ctx: *z2d.Context, cx: f64, cy: f64, radius: f64, phase: f64, color: z2d.pixel.ARGB) !void {
    if (!std.math.isFinite(radius) or radius <= 0.0 or !std.math.isFinite(phase)) {
        return error.InvalidGeometry;
    }

    const wrapped_phase = @mod(phase, 1.0);
    const start_angle = wrapped_phase * 2.0 * std.math.pi;
    ctx.resetPath();
    try ctx.arc(cx, cy, radius, start_angle, start_angle + 1.5 * std.math.pi);
    ctx.setSourceToPixel(.{ .argb = color });
    ctx.setLineWidth(4.0);
    try strokePath(ctx);
}
