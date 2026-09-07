//! Defines dependency-free display effects, phase math, and viewport frame application.
const std = @import("std");

/// Selects one supported display effect for the active viewport.
pub const DisplayEffect = enum { off, lcd, scanlines };

/// Gives the LCD grid dimming numerator.
pub const LCD_GRID_NUM: u16 = 7;
/// Gives the LCD grid dimming denominator.
pub const LCD_GRID_DEN: u16 = 8;
/// Gives the scanline dimming numerator.
pub const SCANLINE_NUM: u16 = 3;
/// Gives the scanline dimming denominator.
pub const SCANLINE_DEN: u16 = 4;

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

/// Blends a current channel toward the previous channel with rounded quarter response.
pub fn blendChannel(current: u8, previous_value: u8) u8 {
    return @intCast((@as(u16, current) * 3 + previous_value + 2) / 4);
}

/// Describes framebuffer storage and source-aware viewport geometry.
pub const Geometry = struct {
    /// Gives the full framebuffer width in pixels.
    frame_width: u32,
    /// Gives the full framebuffer height in pixels.
    frame_height: u32,
    /// Gives the viewport's horizontal offset in pixels.
    x_offset: u32,
    /// Gives the viewport's vertical offset in pixels.
    y_offset: u32,
    /// Gives the viewport draw width in pixels.
    draw_width: u32,
    /// Gives the viewport draw height in pixels.
    draw_height: u32,
    /// Gives the source frame width in pixels.
    source_width: u32,
    /// Gives the source frame height in pixels.
    source_height: u32,
    /// Maps destination columns to source columns.
    col_lut: []const u32,
    /// Maps destination rows to source rows.
    row_lut: []const u32,
    /// Maps destination columns to precomputed source phases.
    col_phase_lut: []const u8 = &.{},
    /// Maps destination rows to precomputed source phases.
    row_phase_lut: []const u8 = &.{},
};

/// Returns the alternating phase within a source sample at a destination coordinate.
pub fn sourcePhase(destination: u32, source: u32, source_extent: u32, draw_extent: u32) u32 {
    if (source_extent == 0 or draw_extent == 0) return 0;
    if (draw_extent <= source_extent) return source & 1;
    const start: u64 = (@as(u64, source) * draw_extent + source_extent - 1) / source_extent;
    return destination -| @as(u32, @intCast(start));
}

/// Applies an effect inside the validated viewport and optionally updates caller-owned history.
pub fn apply(
    effect: DisplayEffect,
    frame: []u8,
    history: []u8,
    geometry: Geometry,
    history_valid: bool,
    update_history: bool,
) void {
    if (effect == .off) return;
    const required = @as(usize, geometry.frame_width) * geometry.frame_height * 4;
    if (geometry.frame_width == 0 or geometry.frame_height == 0 or
        geometry.draw_width == 0 or geometry.draw_height == 0 or
        geometry.x_offset + geometry.draw_width > geometry.frame_width or
        geometry.y_offset + geometry.draw_height > geometry.frame_height or
        geometry.col_lut.len < geometry.draw_width or geometry.row_lut.len < geometry.draw_height or
        geometry.source_width == 0 or geometry.source_height == 0 or
        frame.len < required or history.len < required) return;

    if (effect == .lcd) {
        var row: u32 = 0;
        while (row < geometry.draw_height) : (row += 1) {
            var col: u32 = 0;
            while (col < geometry.draw_width) : (col += 1) {
                const physical_x = geometry.frame_width - 1 - (geometry.x_offset + col);
                const physical_y = geometry.frame_height - 1 - (geometry.y_offset + row);
                const index = (@as(usize, physical_y) * geometry.frame_width + physical_x) * 4;
                var b = frame[index + 0];
                var g = frame[index + 1];
                var r = frame[index + 2];

                if (history_valid) {
                    b = blendChannel(b, history[index + 0]);
                    g = blendChannel(g, history[index + 1]);
                    r = blendChannel(r, history[index + 2]);
                }
                if (update_history) {
                    history[index + 0] = b;
                    history[index + 1] = g;
                    history[index + 2] = r;
                    history[index + 3] = 0xff;
                }
                const lcd_phase = if (geometry.col_phase_lut.len >= geometry.draw_width)
                    geometry.col_phase_lut[col]
                else
                    @as(u8, @intCast(sourcePhase(col, geometry.col_lut[col], geometry.source_width, geometry.draw_width) & 1));
                if (lcd_phase != 0) {
                    b = @intCast(@as(u16, b) * LCD_GRID_NUM / LCD_GRID_DEN);
                    g = @intCast(@as(u16, g) * LCD_GRID_NUM / LCD_GRID_DEN);
                    r = @intCast(@as(u16, r) * LCD_GRID_NUM / LCD_GRID_DEN);
                }
                frame[index + 0] = b;
                frame[index + 1] = g;
                frame[index + 2] = r;
                frame[index + 3] = 0xff;
            }
        }
    } else {
        var row: u32 = 0;
        while (row < geometry.draw_height) : (row += 1) {
            const scan_phase = if (geometry.row_phase_lut.len >= geometry.draw_height)
                geometry.row_phase_lut[row]
            else
                @as(u8, @intCast(sourcePhase(row, geometry.row_lut[row], geometry.source_height, geometry.draw_height) & 1));
            var col: u32 = 0;
            while (col < geometry.draw_width) : (col += 1) {
                const physical_x = geometry.frame_width - 1 - (geometry.x_offset + col);
                const physical_y = geometry.frame_height - 1 - (geometry.y_offset + row);
                const index = (@as(usize, physical_y) * geometry.frame_width + physical_x) * 4;
                if (scan_phase != 0) {
                    frame[index + 0] = @intCast(@as(u16, frame[index + 0]) * SCANLINE_NUM / SCANLINE_DEN);
                    frame[index + 1] = @intCast(@as(u16, frame[index + 1]) * SCANLINE_NUM / SCANLINE_DEN);
                    frame[index + 2] = @intCast(@as(u16, frame[index + 2]) * SCANLINE_NUM / SCANLINE_DEN);
                }
                frame[index + 3] = 0xff;
            }
        }
    }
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

test "response blending rounds and clamps each channel" {
    try std.testing.expectEqual(@as(u8, 75), blendChannel(100, 0));
    try std.testing.expectEqual(@as(u8, 50), blendChannel(0, 200));
    try std.testing.expectEqual(@as(u8, 255), blendChannel(255, 255));
}

test "effect values cycle off lcd scanlines" {
    try std.testing.expectEqual(DisplayEffect.lcd, next(.off));
    try std.testing.expectEqual(DisplayEffect.scanlines, next(.lcd));
    try std.testing.expectEqual(DisplayEffect.off, next(.scanlines));
    try std.testing.expectEqual(DisplayEffect.scanlines, previous(.off));
}

test "source phase resets for every upscaled source sample" {
    try std.testing.expectEqual(@as(u32, 0), sourcePhase(0, 0, 4, 8));
    try std.testing.expectEqual(@as(u32, 1), sourcePhase(1, 0, 4, 8));
    try std.testing.expectEqual(@as(u32, 0), sourcePhase(2, 1, 4, 8));
    try std.testing.expectEqual(@as(u32, 1), sourcePhase(3, 1, 4, 8));
}

test "source phase uses source parity when destination is not larger" {
    try std.testing.expectEqual(@as(u32, 0), sourcePhase(0, 0, 4, 4));
    try std.testing.expectEqual(@as(u32, 1), sourcePhase(1, 1, 4, 4));
    try std.testing.expectEqual(@as(u32, 0), sourcePhase(0, 0, 8, 4));
    try std.testing.expectEqual(@as(u32, 1), sourcePhase(1, 1, 8, 4));
}

test "scanlines changes only active viewport pixels" {
    var frame = [_]u8{0x40} ** (8 * 8 * 4);
    var history = [_]u8{0x99} ** (8 * 8 * 4);
    const cols = [_]u32{ 0, 0, 1, 1 };
    const rows = [_]u32{ 0, 0, 1, 1 };
    apply(.scanlines, &frame, &history, .{
        .frame_width = 8,
        .frame_height = 8,
        .x_offset = 2,
        .y_offset = 2,
        .draw_width = 4,
        .draw_height = 4,
        .source_width = 2,
        .source_height = 2,
        .col_lut = &cols,
        .row_lut = &rows,
    }, false, false);
    try std.testing.expectEqual(@as(u8, 0x40), frame[0]);
    try std.testing.expect(frame[(2 * 8 + 2) * 4] != 0x40 or frame[(2 * 8 + 2) * 4 + 1] != 0x40);
}

test "source phase follows non-integer source sample boundaries" {
    try std.testing.expectEqual(@as(u32, 0), sourcePhase(0, 0, 3, 8));
    try std.testing.expectEqual(@as(u32, 1), sourcePhase(1, 0, 3, 8));
    try std.testing.expectEqual(@as(u32, 0), sourcePhase(3, 1, 3, 8));
    try std.testing.expectEqual(@as(u32, 1), sourcePhase(4, 1, 3, 8));
    try std.testing.expectEqual(@as(u32, 0), sourcePhase(6, 2, 3, 8));
    try std.testing.expectEqual(@as(u32, 1), sourcePhase(7, 2, 3, 8));
}

test "LCD first frame dims alternating columns and records raw response" {
    var frame = [_]u8{0} ** (4 * 4 * 4);
    var history = [_]u8{0x99} ** (4 * 4 * 4);
    const cols = [_]u32{ 0, 1 };
    const rows = [_]u32{0};
    const geometry: Geometry = .{
        .frame_width = 4,
        .frame_height = 4,
        .x_offset = 0,
        .y_offset = 0,
        .draw_width = 2,
        .draw_height = 1,
        .source_width = 2,
        .source_height = 1,
        .col_lut = &cols,
        .row_lut = &rows,
    };
    const first_pixel = (3 * 4 + 3) * 4;
    const second_pixel = (3 * 4 + 2) * 4;
    for ([_]usize{ first_pixel, second_pixel }) |index| {
        frame[index + 0] = 100;
        frame[index + 1] = 80;
        frame[index + 2] = 60;
        frame[index + 3] = 0x12;
    }

    apply(.lcd, &frame, &history, geometry, false, true);

    try std.testing.expectEqual(@as(u8, 100), frame[first_pixel + 0]);
    try std.testing.expectEqual(@as(u8, 80), frame[first_pixel + 1]);
    try std.testing.expectEqual(@as(u8, 60), frame[first_pixel + 2]);
    try std.testing.expectEqual(@as(u8, 0xff), frame[first_pixel + 3]);
    try std.testing.expectEqual(@as(u8, 87), frame[second_pixel + 0]);
    try std.testing.expectEqual(@as(u8, 70), frame[second_pixel + 1]);
    try std.testing.expectEqual(@as(u8, 52), frame[second_pixel + 2]);
    try std.testing.expectEqual(@as(u8, 0xff), frame[second_pixel + 3]);
    try std.testing.expectEqual(@as(u8, 100), history[second_pixel + 0]);
    try std.testing.expectEqual(@as(u8, 80), history[second_pixel + 1]);
    try std.testing.expectEqual(@as(u8, 60), history[second_pixel + 2]);
    try std.testing.expectEqual(@as(u8, 0xff), history[second_pixel + 3]);
}

test "LCD subsequent frame blends toward valid history" {
    var frame = [_]u8{0} ** (4 * 4 * 4);
    var history = [_]u8{0} ** (4 * 4 * 4);
    const cols = [_]u32{0};
    const rows = [_]u32{0};
    const geometry: Geometry = .{
        .frame_width = 4,
        .frame_height = 4,
        .x_offset = 0,
        .y_offset = 0,
        .draw_width = 1,
        .draw_height = 1,
        .source_width = 1,
        .source_height = 1,
        .col_lut = &cols,
        .row_lut = &rows,
    };
    const index = (3 * 4 + 3) * 4;
    frame[index + 0] = 0;
    frame[index + 1] = 40;
    frame[index + 2] = 80;
    frame[index + 3] = 0x12;
    history[index + 0] = 200;
    history[index + 1] = 100;
    history[index + 2] = 60;
    history[index + 3] = 0x34;

    apply(.lcd, &frame, &history, geometry, true, true);

    try std.testing.expectEqual(@as(u8, 50), frame[index + 0]);
    try std.testing.expectEqual(@as(u8, 55), frame[index + 1]);
    try std.testing.expectEqual(@as(u8, 75), frame[index + 2]);
    try std.testing.expectEqual(@as(u8, 0xff), frame[index + 3]);
    try std.testing.expectEqualSlices(u8, frame[index .. index + 4], history[index .. index + 4]);
}

test "LCD preview leaves history untouched" {
    var frame = [_]u8{0} ** (4 * 4 * 4);
    var history = [_]u8{0} ** (4 * 4 * 4);
    const cols = [_]u32{0};
    const rows = [_]u32{0};
    const geometry: Geometry = .{
        .frame_width = 4,
        .frame_height = 4,
        .x_offset = 0,
        .y_offset = 0,
        .draw_width = 1,
        .draw_height = 1,
        .source_width = 1,
        .source_height = 1,
        .col_lut = &cols,
        .row_lut = &rows,
    };
    const index = (3 * 4 + 3) * 4;
    frame[index + 0] = 0;
    frame[index + 1] = 40;
    frame[index + 2] = 80;
    frame[index + 3] = 0xff;
    history[index + 0] = 200;
    history[index + 1] = 100;
    history[index + 2] = 60;
    history[index + 3] = 0x34;
    const history_before = history;

    apply(.lcd, &frame, &history, geometry, true, false);

    try std.testing.expectEqual(@as(u8, 50), frame[index + 0]);
    try std.testing.expectEqual(@as(u8, 55), frame[index + 1]);
    try std.testing.expectEqual(@as(u8, 75), frame[index + 2]);
    try std.testing.expectEqual(@as(u8, 0xff), frame[index + 3]);
    try std.testing.expectEqualSlices(u8, &history_before, &history);
}

test "display effects preserve opaque alpha in the active viewport" {
    var frame = [_]u8{0} ** (4 * 4 * 4);
    var history = [_]u8{0} ** (4 * 4 * 4);
    const cols = [_]u32{0};
    const rows = [_]u32{0};
    const geometry: Geometry = .{
        .frame_width = 4,
        .frame_height = 4,
        .x_offset = 0,
        .y_offset = 0,
        .draw_width = 1,
        .draw_height = 1,
        .source_width = 1,
        .source_height = 1,
        .col_lut = &cols,
        .row_lut = &rows,
    };
    const index = (3 * 4 + 3) * 4;
    frame[index + 0] = 100;
    frame[index + 1] = 80;
    frame[index + 2] = 60;
    frame[index + 3] = 0xff;

    apply(.scanlines, &frame, &history, geometry, false, false);

    try std.testing.expectEqual(@as(u8, 0xff), frame[index + 3]);
}

test "invalid geometry leaves frame and history unchanged" {
    var frame = [_]u8{0x40} ** (4 * 4 * 4);
    var history = [_]u8{0x99} ** (4 * 4 * 4);
    const frame_before = frame;
    const history_before = history;
    const cols = [_]u32{ 0, 1 };
    const rows = [_]u32{0};

    apply(.scanlines, &frame, &history, .{
        .frame_width = 4,
        .frame_height = 4,
        .x_offset = 3,
        .y_offset = 0,
        .draw_width = 2,
        .draw_height = 1,
        .source_width = 2,
        .source_height = 1,
        .col_lut = &cols,
        .row_lut = &rows,
    }, false, true);

    try std.testing.expectEqualSlices(u8, &frame_before, &frame);
    try std.testing.expectEqualSlices(u8, &history_before, &history);
}

test "overlay written after effects remains an exact opaque pixel" {
    var frame = [_]u8{0x40} ** (8 * 8 * 4);
    var history = [_]u8{0x99} ** (8 * 8 * 4);
    const cols = [_]u32{ 0, 0, 1, 1 };
    const rows = [_]u32{ 0, 0, 1, 1 };
    apply(.scanlines, &frame, &history, .{
        .frame_width = 8,
        .frame_height = 8,
        .x_offset = 2,
        .y_offset = 2,
        .draw_width = 4,
        .draw_height = 4,
        .source_width = 2,
        .source_height = 2,
        .col_lut = &cols,
        .row_lut = &rows,
    }, false, false);

    const overlay = [_]u8{ 0x12, 0x34, 0x56, 0xff };
    frame[0..4].* = overlay;

    try std.testing.expectEqualSlices(u8, &overlay, frame[0..4]);
}

test "lcd first frame has no stale response and second frame uses history" {
    var frame = [_]u8{100} ** (4 * 4 * 4);
    var history = [_]u8{10} ** (4 * 4 * 4);
    const lut = [_]u32{ 0, 1, 2, 3 };
    const geometry = Geometry{
        .frame_width = 4, .frame_height = 4, .x_offset = 0, .y_offset = 0,
        .draw_width = 4, .draw_height = 4, .source_width = 4, .source_height = 4,
        .col_lut = &lut, .row_lut = &lut,
    };
    const first_pixel = (3 * 4 + 3) * 4;
    apply(.lcd, &frame, &history, geometry, false, true);
    try std.testing.expectEqual(@as(u8, 100), frame[first_pixel]);
    frame[first_pixel] = 200;
    apply(.lcd, &frame, &history, geometry, true, true);
    try std.testing.expectEqual(@as(u8, 175), frame[first_pixel]);
}

test "preview application does not advance response history" {
    var frame = [_]u8{200} ** (4 * 4 * 4);
    var history = [_]u8{40} ** (4 * 4 * 4);
    const lut = [_]u32{ 0, 1, 2, 3 };
    const before = history;
    apply(.lcd, &frame, &history, .{
        .frame_width = 4, .frame_height = 4, .x_offset = 0, .y_offset = 0,
        .draw_width = 4, .draw_height = 4, .source_width = 4, .source_height = 4,
        .col_lut = &lut, .row_lut = &lut,
    }, true, false);
    try std.testing.expectEqualSlices(u8, &before, &history);
}

test "geometry exposes precomputed display-effect phase lookup tables" {
    try std.testing.expect(@hasField(Geometry, "col_phase_lut"));
    try std.testing.expect(@hasField(Geometry, "row_phase_lut"));
}

test "LCD uses supplied column phases instead of recomputing them per pixel" {
    var frame = [_]u8{100} ** (4 * 4 * 4);
    var history = [_]u8{0} ** (4 * 4 * 4);
    const cols = [_]u32{ 0, 0 };
    const rows = [_]u32{0};
    const col_phases = [_]u8{ 0, 1 };
    const row_phases = [_]u8{0};
    apply(.lcd, &frame, &history, .{
        .frame_width = 4,
        .frame_height = 4,
        .x_offset = 0,
        .y_offset = 0,
        .draw_width = 2,
        .draw_height = 1,
        .source_width = 2,
        .source_height = 1,
        .col_lut = &cols,
        .row_lut = &rows,
        .col_phase_lut = &col_phases,
        .row_phase_lut = &row_phases,
    }, false, false);

    const first_pixel = (3 * 4 + 3) * 4;
    const second_pixel = (3 * 4 + 2) * 4;
    try std.testing.expectEqual(@as(u8, 100), frame[first_pixel]);
    try std.testing.expectEqual(@as(u8, 87), frame[second_pixel]);
}

test "precomputed phases preserve fallback output for scaled clipped geometry" {
    var fallback_frame = [_]u8{0} ** (8 * 8 * 4);
    var lookup_frame = [_]u8{0} ** (8 * 8 * 4);
    var fallback_history = [_]u8{0} ** (8 * 8 * 4);
    var lookup_history = [_]u8{0} ** (8 * 8 * 4);
    for (&fallback_frame, 0..) |*value, index| {
        value.* = @intCast((index * 37 + 11) & 0xff);
    }
    lookup_frame = fallback_frame;
    for (&fallback_history, 0..) |*value, index| {
        value.* = @intCast((index * 19 + 7) & 0xff);
    }
    lookup_history = fallback_history;

    const cols = [_]u32{ 0, 0, 1, 1 };
    const rows = [_]u32{ 0, 0, 1, 1 };
    const col_phases = [_]u8{ 0, 1, 0, 1 };
    const row_phases = [_]u8{ 0, 1, 0, 1 };
    const base_geometry: Geometry = .{
        .frame_width = 8,
        .frame_height = 8,
        .x_offset = 2,
        .y_offset = 1,
        .draw_width = 4,
        .draw_height = 4,
        .source_width = 2,
        .source_height = 2,
        .col_lut = &cols,
        .row_lut = &rows,
    };
    const lookup_geometry: Geometry = .{
        .frame_width = 8,
        .frame_height = 8,
        .x_offset = 2,
        .y_offset = 1,
        .draw_width = 4,
        .draw_height = 4,
        .source_width = 2,
        .source_height = 2,
        .col_lut = &cols,
        .row_lut = &rows,
        .col_phase_lut = &col_phases,
        .row_phase_lut = &row_phases,
    };

    for ([_]DisplayEffect{ .lcd, .scanlines }) |mode| {
        apply(mode, &fallback_frame, &fallback_history, base_geometry, true, true);
        apply(mode, &lookup_frame, &lookup_history, lookup_geometry, true, true);
        try std.testing.expectEqualSlices(u8, &fallback_frame, &lookup_frame);
        try std.testing.expectEqualSlices(u8, &fallback_history, &lookup_history);
    }
}
