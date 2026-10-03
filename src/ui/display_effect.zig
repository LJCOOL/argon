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

/// Returns the coverage of alternating dark source bands in one destination pixel.
pub fn sourceBandCoverage(source_pixels: u32, destination_pixels: u32, destination_index: u32) u8 {
    if (source_pixels == 0 or destination_pixels == 0 or destination_index >= destination_pixels) return 0;

    const start = @as(u64, destination_index) * @as(u64, source_pixels);
    const end = start + @as(u64, source_pixels);
    var source_index = start / @as(u64, destination_pixels);
    var source_start = source_index * @as(u64, destination_pixels);
    var dark_pixels: u64 = 0;
    while (source_start < end) : (source_index += 1) {
        const source_end = source_start + @as(u64, destination_pixels);
        if (sourceBandDimmed(@intCast(source_index))) {
            dark_pixels += @min(end, source_end) - @max(start, source_start);
        }
        source_start = source_end;
    }

    return @intCast((dark_pixels * 255 + @as(u64, source_pixels) / 2) / @as(u64, source_pixels));
}

/// Returns the ARGB8888 black mask pixel for a source row.
pub fn scanlineMaskPixel(source_index: u32) u32 {
    return if (sourceBandDimmed(source_index)) 0x40000000 else 0x00000000;
}

/// Returns a black mask pixel scaled to the supplied dark-band coverage.
pub fn scanlineMaskPixelCoverage(coverage: u8) u32 {
    const alpha = @as(u32, coverage) * 0x40 / 255;
    return alpha << 24;
}

/// Applies the selected effect's exact integer channel attenuation.
pub fn attenuateChannel(effect: DisplayEffect, value: u8) u8 {
    return switch (effect) {
        .off => value,
        .scanlines => @intCast(@as(u16, value) * SCANLINE_NUM / SCANLINE_DEN),
        .lcd => value,
    };
}

/// Applies scanline attenuation according to a destination pixel's dark-band coverage.
pub fn attenuateChannelCoverage(value: u8, coverage: u8) u8 {
    const denominator: u32 = @as(u32, SCANLINE_DEN) * 255;
    const remaining = denominator - @as(u32, SCANLINE_DEN - SCANLINE_NUM) * coverage;
    return @intCast(@as(u32, value) * remaining / denominator);
}

/// Returns a packed ARGB8888 LCD mesh pixel for one panel coordinate.
pub fn lcdOverlayPixel(panel_x: u32, _: u32, vertical_grid: bool, horizontal_grid: bool) u32 {
    return lcdOverlayPixelCoverage(
        panel_x,
        if (vertical_grid) 255 else 0,
        if (horizontal_grid) 255 else 0,
    );
}

/// Returns source cells per LCD grid period at the requested scale.
pub fn lcdGridCellsPerPeriod(source_pixels: u32, destination_pixels: u32) u32 {
    if (source_pixels == 0 or destination_pixels == 0) return 1;
    const numerator = @as(u64, LCD_MIN_PITCH) * @as(u64, source_pixels);
    const cells = (numerator + destination_pixels - 1) / destination_pixels;
    return @intCast(@max(cells, 1));
}

/// Returns LCD grid-line coverage after projecting source periods onto destination pixels.
pub fn lcdGridCoverage(
    source_pixels: u32,
    destination_pixels: u32,
    destination_index: u32,
    cells_per_period: u32,
) u8 {
    return lcdGridCoverageOriented(source_pixels, destination_pixels, destination_index, cells_per_period, false);
}

/// Returns LCD grid-line coverage for a reversed destination-to-source mapping.
pub fn lcdGridCoverageReversed(
    source_pixels: u32,
    destination_pixels: u32,
    destination_index: u32,
    cells_per_period: u32,
) u8 {
    return lcdGridCoverageOriented(source_pixels, destination_pixels, destination_index, cells_per_period, true);
}

fn lcdGridCoverageOriented(
    source_pixels: u32,
    destination_pixels: u32,
    destination_index: u32,
    cells_per_period: u32,
    reverse: bool,
) u8 {
    if (source_pixels == 0 or destination_pixels == 0 or destination_index >= destination_pixels or cells_per_period == 0) return 0;

    const period = @as(u64, cells_per_period) * @as(u64, destination_pixels);
    const projected_index = if (reverse) destination_pixels - 1 - destination_index else destination_index;
    const start = @as(u64, projected_index) * @as(u64, source_pixels);
    const end = start + @as(u64, source_pixels);
    var boundary = (start / period) * period;
    if (boundary + @as(u64, source_pixels) <= start) boundary += period;

    var covered: u64 = 0;
    while (boundary < end) : (boundary += period) {
        covered += @min(end, boundary + @as(u64, source_pixels)) - @max(start, boundary);
    }
    covered = @min(covered, @as(u64, source_pixels));
    return @intCast((covered * 255 + @as(u64, source_pixels) / 2) / @as(u64, source_pixels));
}

/// Returns an LCD overlay pixel with fractional vertical and horizontal grid coverage.
pub fn lcdOverlayPixelCoverage(panel_x: u32, vertical_coverage: u8, horizontal_coverage: u8) u32 {
    const vertical = @as(u32, vertical_coverage);
    const horizontal = @as(u32, horizontal_coverage);
    if (vertical == 0 and horizontal == 0) {
        const stripe = switch (panel_x % 3) {
            0 => @as(u32, 0x00ff0000),
            1 => @as(u32, 0x0000ff00),
            else => @as(u32, 0x000000ff),
        };
        return (LCD_STRIPE_ALPHA << 24) | stripe;
    }
    if (vertical == 255 and horizontal == 0) return LCD_VERTICAL_GRID_ALPHA << 24;
    if (vertical == 0 and horizontal == 255) return LCD_HORIZONTAL_GRID_ALPHA << 24;
    if (vertical == 255 and horizontal == 255) return LCD_CORNER_GRID_ALPHA << 24;

    const inverse_vertical = 255 - vertical;
    const inverse_horizontal = 255 - horizontal;
    const stripe_weight = inverse_vertical * inverse_horizontal;
    const vertical_weight = vertical * inverse_horizontal;
    const horizontal_weight = inverse_vertical * horizontal;
    const corner_weight = vertical * horizontal;
    const alpha_weight = stripe_weight * LCD_STRIPE_ALPHA +
        vertical_weight * LCD_VERTICAL_GRID_ALPHA +
        horizontal_weight * LCD_HORIZONTAL_GRID_ALPHA +
        corner_weight * LCD_CORNER_GRID_ALPHA;
    if (alpha_weight == 0) return 0;

    const alpha_denominator: u32 = 255 * 255;
    const alpha = (alpha_weight + alpha_denominator / 2) / alpha_denominator;
    const stripe_channel = (stripe_weight * LCD_STRIPE_ALPHA * 255 + alpha_weight / 2) / alpha_weight;
    const rgb = switch (panel_x % 3) {
        0 => stripe_channel << 16,
        1 => stripe_channel << 8,
        else => stripe_channel,
    };
    return (alpha << 24) | rgb;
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
