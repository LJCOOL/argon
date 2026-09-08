//! Defines source-parity display-effect policy and exact channel attenuation.
const std = @import("std");

/// Selects one supported display effect for the active viewport.
pub const DisplayEffect = enum(u32) { off = 0, lcd = 1, scanlines = 2 };

/// Gives the LCD grid dimming numerator.
pub const LCD_GRID_NUM: u16 = 7;
/// Gives the LCD grid dimming denominator.
pub const LCD_GRID_DEN: u16 = 8;
/// Gives the scanline dimming numerator.
pub const SCANLINE_NUM: u16 = 3;
/// Gives the scanline dimming denominator.
pub const SCANLINE_DEN: u16 = 4;

/// Reports whether a source-space band uses effect attenuation.
pub fn sourceBandDimmed(source_index: u32) bool {
    return (source_index & 1) != 0;
}

/// Applies the selected effect's exact integer channel attenuation.
pub fn attenuateChannel(effect: DisplayEffect, value: u8) u8 {
    return switch (effect) {
        .off => value,
        .lcd => @intCast(@as(u16, value) * LCD_GRID_NUM / LCD_GRID_DEN),
        .scanlines => @intCast(@as(u16, value) * SCANLINE_NUM / SCANLINE_DEN),
    };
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

test "reversed LCD lookup keeps physical source parity" {
    const col_lut_rev = [_]u32{ 3, 2, 1, 0 };
    const expected = [_]bool{ true, false, true, false };

    for (col_lut_rev, expected) |source_index, want_dimmed| {
        try std.testing.expectEqual(want_dimmed, sourceBandDimmed(source_index));
    }
}

test "attenuation preserves exact integer ratios" {
    try std.testing.expectEqual(@as(u8, 100), attenuateChannel(.off, 100));
    try std.testing.expectEqual(@as(u8, 87), attenuateChannel(.lcd, 100));
    try std.testing.expectEqual(@as(u8, 75), attenuateChannel(.scanlines, 100));
    try std.testing.expectEqual(@as(u8, 6), attenuateChannel(.lcd, 7));
    try std.testing.expectEqual(@as(u8, 5), attenuateChannel(.scanlines, 7));
}

test "display effect mode values match the scaler ABI" {
    try std.testing.expectEqual(@as(u32, 0), @intFromEnum(DisplayEffect.off));
    try std.testing.expectEqual(@as(u32, 1), @intFromEnum(DisplayEffect.lcd));
    try std.testing.expectEqual(@as(u32, 2), @intFromEnum(DisplayEffect.scanlines));
}

/// Parses a persisted effect name, mapping every unsupported value to off.
pub fn fromString(value: []const u8) DisplayEffect {
    if (std.mem.eql(u8, value, "lcd")) return .lcd;
    if (std.mem.eql(u8, value, "scanlines")) return .scanlines;
    return .off;
}

/// Returns the stable persisted name for an effect.
pub fn toString(effect: DisplayEffect) []const u8 {
    return switch (effect) {
        .off => "off",
        .lcd => "lcd",
        .scanlines => "scanlines",
    };
}

/// Returns the user-facing label for an effect.
pub fn label(effect: DisplayEffect) []const u8 {
    return switch (effect) {
        .off => "Off",
        .lcd => "LCD",
        .scanlines => "Scanlines",
    };
}

/// Advances through off, lcd, and scanlines cyclically.
pub fn next(effect: DisplayEffect) DisplayEffect {
    return switch (effect) {
        .off => .lcd,
        .lcd => .scanlines,
        .scanlines => .off,
    };
}

/// Moves backward through off, lcd, and scanlines cyclically.
pub fn previous(effect: DisplayEffect) DisplayEffect {
    return switch (effect) {
        .off => .scanlines,
        .lcd => .off,
        .scanlines => .lcd,
    };
}

test "display effect strings expose only the supported modes" {
    try std.testing.expectEqual(DisplayEffect.off, fromString("off"));
    try std.testing.expectEqual(DisplayEffect.lcd, fromString("lcd"));
    try std.testing.expectEqual(DisplayEffect.scanlines, fromString("scanlines"));
    try std.testing.expectEqual(DisplayEffect.off, fromString("unsupported"));
    try std.testing.expectEqual(DisplayEffect.off, fromString("unknown"));
    try std.testing.expectEqualStrings("lcd", toString(.lcd));
    try std.testing.expectEqualStrings("LCD", label(.lcd));
}

test "effect values cycle off lcd scanlines" {
    try std.testing.expectEqual(DisplayEffect.lcd, next(.off));
    try std.testing.expectEqual(DisplayEffect.scanlines, next(.lcd));
    try std.testing.expectEqual(DisplayEffect.off, next(.scanlines));
    try std.testing.expectEqual(DisplayEffect.scanlines, previous(.off));
}
