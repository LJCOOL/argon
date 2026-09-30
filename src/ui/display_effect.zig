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

test "source parity keeps repeated destination bands together" {
    const source_indices = [_]u32{ 0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3 };
    const expected = [_]bool{ false, false, false, true, true, true, false, false, false, true, true, true };

    for (source_indices, expected) |source_index, want_dimmed| {
        try std.testing.expectEqual(want_dimmed, sourceBandDimmed(source_index));
    }
}

test "source-space scanline bands stay constant across threefold expansion" {
    const mapped_rows = [_]u32{ 0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3 };
    var dimmed_bands: u32 = 0;
    var previous_dimmed = false;

    for (mapped_rows, 0..) |source_row, index| {
        const dimmed = sourceBandDimmed(source_row);
        if (dimmed and !previous_dimmed) dimmed_bands += 1;
        previous_dimmed = dimmed;
        if (index == 3 or index == 4 or index == 5 or index == 9 or index == 10 or index == 11) {
            try std.testing.expect(dimmed);
        }
    }

    try std.testing.expectEqual(@as(u32, 2), dimmed_bands);
}

test "source-space parity follows native noninteger and downscaled mappings" {
    const native = [_]u32{ 0, 1, 2, 3 };
    const native_expected = [_]bool{ false, true, false, true };
    const non_integer = [_]u32{ 0, 0, 1, 2, 2, 3 };
    const non_integer_expected = [_]bool{ false, false, true, false, false, true };
    const downscaled = [_]u32{ 0, 1, 3, 4, 6 };
    const downscaled_expected = [_]bool{ false, true, true, false, false };

    for (native, native_expected) |source_index, want_dimmed| {
        try std.testing.expectEqual(want_dimmed, sourceBandDimmed(source_index));
    }
    for (non_integer, non_integer_expected) |source_index, want_dimmed| {
        try std.testing.expectEqual(want_dimmed, sourceBandDimmed(source_index));
    }
    for (downscaled, downscaled_expected) |source_index, want_dimmed| {
        try std.testing.expectEqual(want_dimmed, sourceBandDimmed(source_index));
    }
}

test "attenuation preserves exact integer ratios" {
    try std.testing.expectEqual(@as(u8, 100), attenuateChannel(.off, 100));
    try std.testing.expectEqual(@as(u8, 75), attenuateChannel(.scanlines, 100));
    try std.testing.expectEqual(@as(u8, 5), attenuateChannel(.scanlines, 7));
}

test "scanline mask alpha follows source row parity" {
    try std.testing.expectEqual(@as(u32, 0x00000000), scanlineMaskPixel(0));
    try std.testing.expectEqual(@as(u32, 0x40000000), scanlineMaskPixel(1));
    try std.testing.expectEqual(@as(u32, 0x00000000), scanlineMaskPixel(2));
    try std.testing.expectEqual(@as(u32, 0x40000000), scanlineMaskPixel(3));
}

test "display effect mode values match the scaler ABI" {
    try std.testing.expectEqual(@as(u32, 0), @intFromEnum(DisplayEffect.off));
    try std.testing.expectEqual(@as(u32, 1), @intFromEnum(DisplayEffect.scanlines));
    try std.testing.expectEqual(@as(u32, 2), @intFromEnum(DisplayEffect.lcd));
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

test "display effect strings expose only the supported modes" {
    try std.testing.expectEqual(DisplayEffect.off, fromString("off"));
    try std.testing.expectEqual(DisplayEffect.lcd, fromString("lcd"));
    try std.testing.expectEqual(DisplayEffect.scanlines, fromString("scanlines"));
    try std.testing.expectEqual(DisplayEffect.off, fromString("unsupported"));
    try std.testing.expectEqual(DisplayEffect.off, fromString("unknown"));
    try std.testing.expectEqualStrings("off", toString(.off));
    try std.testing.expectEqualStrings("scanlines", toString(.scanlines));
    try std.testing.expectEqualStrings("lcd", toString(.lcd));
    try std.testing.expectEqualStrings("Off", label(.off));
    try std.testing.expectEqualStrings("Scanlines", label(.scanlines));
    try std.testing.expectEqualStrings("LCD", label(.lcd));
}

test "effect values cycle off scanlines and LCD" {
    try std.testing.expectEqual(DisplayEffect.scanlines, next(.off));
    try std.testing.expectEqual(DisplayEffect.lcd, next(.scanlines));
    try std.testing.expectEqual(DisplayEffect.off, next(.lcd));
    try std.testing.expectEqual(DisplayEffect.lcd, previous(.off));
    try std.testing.expectEqual(DisplayEffect.off, previous(.scanlines));
    try std.testing.expectEqual(DisplayEffect.scanlines, previous(.lcd));
}

test "LCD overlay encodes RGB stripes and mesh attenuation" {
    try std.testing.expectEqual(@as(u32, 0x1600ff00), lcdOverlayPixel(1, 1, false, false));
    try std.testing.expectEqual(@as(u32, 0x160000ff), lcdOverlayPixel(2, 1, false, false));
    try std.testing.expectEqual(@as(u32, 0x16ff0000), lcdOverlayPixel(3, 1, false, false));
    try std.testing.expectEqual(@as(u32, 0x28000000), lcdOverlayPixel(3, 1, true, false));
    try std.testing.expectEqual(@as(u32, 0x38000000), lcdOverlayPixel(3, 1, true, true));
}

test "LCD grid periods follow source scale" {
    try std.testing.expectEqual(@as(u32, 3), lcdGridCellsPerPeriod(320, 320));
    try std.testing.expectEqual(@as(u32, 2), lcdGridCellsPerPeriod(320, 640));
    try std.testing.expectEqual(@as(u32, 1), lcdGridCellsPerPeriod(160, 640));
}

test "LCD grid boundaries follow mapped source groups" {
    const mapped = [_]u32{ 0, 0, 1, 1, 2, 2, 3, 3 };
    try std.testing.expect(lcdGridBoundary(mapped[0..], 0, 2));
    try std.testing.expect(!lcdGridBoundary(mapped[0..], 2, 2));
    try std.testing.expect(lcdGridBoundary(mapped[0..], 4, 2));
    try std.testing.expect(!lcdGridBoundary(mapped[0..], 6, 2));
}
