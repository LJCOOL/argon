//! Defines flat CRT beam coverage, display-effect settings, and LCD overlay pixels.
const std = @import("std");

/// Selects one supported display effect for the active viewport.
pub const DisplayEffect = enum(u32) { off = 0, crt = 1, lcd = 2 };

const LCD_STRIPE_ALPHA: u32 = 0x16;
const LCD_VERTICAL_GRID_ALPHA: u32 = 0x28;
const LCD_HORIZONTAL_GRID_ALPHA: u32 = 0x20;
const LCD_CORNER_GRID_ALPHA: u32 = 0x38;
const LCD_MIN_PITCH: u32 = 3;
// CRT rendering stays compiled but is hidden from selection until re-enabled.
const CRT_ENABLED = false;

/// Integrates soft CRT gaps per source row; fades unresolved beams and rejects invalid coordinates.
pub fn crtBeamCoverage(source_pixels: u32, destination_pixels: u32, destination_index: u32) u8 {
    if (source_pixels == 0 or destination_pixels <= source_pixels or destination_index >= destination_pixels) return 0;
    const source: f64 = @floatFromInt(source_pixels);
    const destination: f64 = @floatFromInt(destination_pixels);
    const strength = @min(1.0, destination / source - 1.0);
    var coverage: f64 = 0;
    for (0..8) |tap| {
        const coordinate = (@as(f64, @floatFromInt(destination_index)) + (@as(f64, @floatFromInt(tap)) + 0.5) / 8.0) * source / destination;
        const phase = coordinate - @floor(coordinate);
        const distance = @abs(phase - 0.5) * 2.0;
        coverage += distance * distance;
    }
    return @intFromFloat(@round(coverage * strength * 128.0 / 8.0));
}

/// Creates bounded CRT row storage that reuses coverage until source, draw, or visible height changes.
pub fn CrtBeamCache(comptime capacity: usize) type {
    return struct {
        /// Stores the source height used for cached rows.
        source_height: u32 = 0,
        /// Stores the destination height used for cached rows.
        draw_height: u32 = 0,
        /// Stores the number of cached visible rows.
        row_count: u32 = 0,
        /// Holds coverage in logical destination-row order.
        rows: [capacity]u8 = undefined,

        /// Returns cached coverage; rejects empty geometry, excessive capacity, or visible rows beyond the draw height.
        pub fn prepare(self: *@This(), source_height: u32, draw_height: u32, row_count: u32) ?[]const u8 {
            if (source_height == 0 or draw_height == 0 or row_count == 0 or row_count > capacity or row_count > draw_height) return null;
            if (self.source_height != source_height or self.draw_height != draw_height or self.row_count != row_count) {
                for (self.rows[0..row_count], 0..) |*coverage, row| {
                    coverage.* = crtBeamCoverage(source_height, draw_height, @intCast(row));
                }
                self.source_height = source_height;
                self.draw_height = draw_height;
                self.row_count = row_count;
            }
            return self.rows[0..row_count];
        }
    };
}

/// Attenuates opaque RGB channels by gain 255 minus twice the coverage, saturating at black.
pub fn attenuatePixelCoverage(color: u32, coverage: u8) u32 {
    if (coverage == 0) return color | 0xff000000;
    const gain = 255 - @min(255, @as(u32, coverage) * 2);
    var result: u32 = 0xff000000;
    inline for (.{ 0, 8, 16 }) |shift| {
        result |= (((color >> shift) & 255) * gain / 255) << shift;
    }
    return result;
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

/// Returns the red, green, or blue stripe for a column from its position within its source pixel's run.
pub fn lcdStripeColumn(mapped_source: []const u32, index: usize) u32 {
    if (index >= mapped_source.len) return 0;
    var first = index;
    while (first > 0 and mapped_source[first - 1] == mapped_source[index]) first -= 1;
    var last = index;
    while (last + 1 < mapped_source.len and mapped_source[last + 1] == mapped_source[index]) last += 1;
    return @intCast(((index - first) * 3) / (last - first + 1));
}

/// Returns the stripe for a destination column under uniform scaling from `source_pixels` to `destination_pixels`.
pub fn lcdStripeColumnScaled(source_pixels: u32, destination_pixels: u32, destination_index: u32) u32 {
    if (source_pixels == 0 or destination_pixels == 0) return 0;
    const phase = (@as(u64, destination_index) * source_pixels) % destination_pixels;
    return @intCast((phase * 3) / destination_pixels);
}

/// Parses a persisted effect name, mapping every unsupported value to off.
pub fn fromString(value: []const u8) DisplayEffect {
    if (std.mem.eql(u8, value, "crt") or std.mem.eql(u8, value, "scanlines")) return .crt;
    if (std.mem.eql(u8, value, "lcd")) return .lcd;
    return .off;
}

/// Returns the stable persisted name for an effect.
pub fn toString(effect: DisplayEffect) []const u8 {
    return switch (effect) {
        .off => "off",
        .crt => "crt",
        .lcd => "lcd",
    };
}

/// Returns the user-facing label for an effect.
pub fn label(effect: DisplayEffect) []const u8 {
    return switch (effect) {
        .off => "Off",
        .crt => "CRT",
        .lcd => "LCD",
    };
}

/// Advances through the supported effects cyclically.
pub fn next(effect: DisplayEffect) DisplayEffect {
    return switch (effect) {
        .off => .crt,
        .crt => .lcd,
        .lcd => .off,
    };
}

/// Moves backward through the supported effects cyclically.
pub fn previous(effect: DisplayEffect) DisplayEffect {
    return switch (effect) {
        .off => .lcd,
        .crt => .off,
        .lcd => .crt,
    };
}

/// Returns the effect matching a known system's original display, or Off for unknown systems.
pub fn systemEffect(system_tag: []const u8) DisplayEffect {
    for ([_][]const u8{ "GB", "GBA", "GG", "DS" }) |tag| {
        if (std.mem.eql(u8, system_tag, tag)) return .lcd;
    }
    if (!CRT_ENABLED) return .off;
    for ([_][]const u8{ "NES", "SNES", "SMS", "MD", "PS1" }) |tag| {
        if (std.mem.eql(u8, system_tag, tag)) return .crt;
    }
    return .off;
}

/// Disables effects that do not match the system's original display.
pub fn forSystem(effect: DisplayEffect, system_tag: []const u8) DisplayEffect {
    return if (effect == systemEffect(system_tag)) effect else .off;
}

/// Advances between Off and the effect matching the system's original display.
pub fn nextForSystem(effect: DisplayEffect, system_tag: []const u8) DisplayEffect {
    return if (forSystem(effect, system_tag) == .off) systemEffect(system_tag) else .off;
}

/// Reverses between Off and the effect matching the system's original display.
pub fn previousForSystem(effect: DisplayEffect, system_tag: []const u8) DisplayEffect {
    return nextForSystem(effect, system_tag);
}
