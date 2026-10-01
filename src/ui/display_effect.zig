//! Defines display-effect policy, scanline attenuation, and LCD overlay pixels.
const std = @import("std");

/// Selects one supported display effect for the active viewport.
pub const DisplayEffect = enum(u32) { off = 0, scanlines = 1, lcd = 2 };

/// Gives the scanline dimming numerator.
pub const SCANLINE_NUM: u16 = 3;
/// Gives the scanline dimming denominator.
pub const SCANLINE_DEN: u16 = 4;

const LCD_STRIPE_ALPHA: u32 = 0x16;
const LCD_VERTICAL_GRID_ALPHA: u32 = 0x28;
const LCD_HORIZONTAL_GRID_ALPHA: u32 = 0x20;
const LCD_CORNER_GRID_ALPHA: u32 = 0x38;
const LCD_MIN_PITCH: u32 = 3;

/// Reports whether a source-space band uses effect attenuation.
pub fn sourceBandDimmed(source_index: u32) bool {
    return (source_index & 1) != 0;
}

/// Returns the ARGB8888 black mask pixel for a source row.
pub fn scanlineMaskPixel(source_index: u32) u32 {
    return if (sourceBandDimmed(source_index)) 0x40000000 else 0x00000000;
}

/// Applies the selected effect's exact integer channel attenuation.
pub fn attenuateChannel(effect: DisplayEffect, value: u8) u8 {
    return switch (effect) {
        .off => value,
        .scanlines => @intCast(@as(u16, value) * SCANLINE_NUM / SCANLINE_DEN),
        .lcd => value,
    };
}

/// Returns a packed ARGB8888 LCD mesh pixel for one panel coordinate.
pub fn lcdOverlayPixel(panel_x: u32, _: u32, vertical_grid: bool, horizontal_grid: bool) u32 {
    if (vertical_grid or horizontal_grid) {
        const alpha = if (vertical_grid and horizontal_grid)
            LCD_CORNER_GRID_ALPHA
        else if (vertical_grid)
            LCD_VERTICAL_GRID_ALPHA
        else
            LCD_HORIZONTAL_GRID_ALPHA;
        return alpha << 24;
    }

    const stripe = switch (panel_x % 3) {
        0 => @as(u32, 0x00ff0000),
        1 => @as(u32, 0x0000ff00),
        else => @as(u32, 0x000000ff),
    };
    return (LCD_STRIPE_ALPHA << 24) | stripe;
}

/// Returns source cells per LCD grid period at the requested scale.
pub fn lcdGridCellsPerPeriod(source_pixels: u32, destination_pixels: u32) u32 {
    if (source_pixels == 0 or destination_pixels == 0) return 1;
    const numerator = @as(u64, LCD_MIN_PITCH) * @as(u64, source_pixels);
    const cells = (numerator + destination_pixels - 1) / destination_pixels;
    return @intCast(@max(cells, 1));
}

/// Reports whether a mapped source sequence starts a new LCD grid period.
pub fn lcdGridBoundary(mapped_source: []const u32, index: usize, cells_per_period: u32) bool {
    if (mapped_source.len == 0 or index >= mapped_source.len or cells_per_period == 0) return false;
    if (index == 0) return true;
    return mapped_source[index] / cells_per_period != mapped_source[index - 1] / cells_per_period;
}

/// Parses a persisted effect name, mapping every unsupported value to off.
pub fn fromString(value: []const u8) DisplayEffect {
    if (std.mem.eql(u8, value, "scanlines")) return .scanlines;
    if (std.mem.eql(u8, value, "lcd")) return .lcd;
    return .off;
}

/// Returns the stable persisted name for an effect.
pub fn toString(effect: DisplayEffect) []const u8 {
    return switch (effect) {
        .off => "off",
        .scanlines => "scanlines",
        .lcd => "lcd",
    };
}

/// Returns the user-facing label for an effect.
pub fn label(effect: DisplayEffect) []const u8 {
    return switch (effect) {
        .off => "Off",
        .scanlines => "Scanlines",
        .lcd => "LCD",
    };
}

/// Advances through the supported effects cyclically.
pub fn next(effect: DisplayEffect) DisplayEffect {
    return switch (effect) {
        .off => .scanlines,
        .scanlines => .lcd,
        .lcd => .off,
    };
}

/// Moves backward through the supported effects cyclically.
pub fn previous(effect: DisplayEffect) DisplayEffect {
    return switch (effect) {
        .off => .lcd,
        .scanlines => .off,
        .lcd => .scanlines,
    };
}
