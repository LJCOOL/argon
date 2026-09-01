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

fn validNumber(value: f64) bool {
    return std.math.isFinite(value) and value >= 0.0;
}

fn validateGeometry(x: f64, y: f64, width: f64, height: f64, radius: f64) Error!void {
    if (!validNumber(x) or !validNumber(y) or !validNumber(width) or !validNumber(height) or !validNumber(radius)) {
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

/// Draws rounded rectangles; invalid geometry errors.
pub fn roundedRect(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, color: z2d.pixel.ARGB, mode: DrawMode, line_width: f64) !void {
    try validateGeometry(x, y, width, height, radius);
    if (!validNumber(line_width)) return error.InvalidGeometry;
    try pathRoundedRect(ctx, x, y, width, height, radius);
    if (width == 0.0 or height == 0.0) return;
    ctx.setSourceToPixel(.{ .argb = color });
    switch (mode) {
        .fill => try ctx.fill(),
        .stroke => {
            ctx.setLineWidth(line_width);
            try ctx.stroke();
        },
    }
}

/// Draws a clamped fractional progress bar.
pub fn bar(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, fraction: f64, color: z2d.pixel.ARGB) !void {
    try validateGeometry(x, y, width, height, radius);
    if (!std.math.isFinite(fraction) or fraction < 0.0) return error.InvalidGeometry;
    const clamped = @min(fraction, 1.0);
    if (clamped == 0.0 or width == 0.0 or height == 0.0) return;
    try roundedRect(ctx, x, y, width * clamped, height, @min(radius, width * clamped / 2.0), color, .fill, 0.0);
}

/// Draws a filled rounded chip.
pub fn chip(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, color: z2d.pixel.ARGB) !void {
    try validateGeometry(x, y, width, height, @min(width, height) / 2.0);
    try roundedRect(ctx, x, y, width, height, @min(width, height) / 2.0, color, .fill, 0.0);
}

/// Draws a filled rounded badge.
pub fn badge(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, color: z2d.pixel.ARGB) !void {
    try chip(ctx, x, y, width, height, color);
}
