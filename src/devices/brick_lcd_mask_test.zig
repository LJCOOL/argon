//! Checks the Brick's upright LCD grid mask against the shared display-effect coverage.

const std = @import("std");
const display_effect = @import("display_effect");
const lcd_mask = @import("brick/lcd_mask.zig");

const width = 1024;
const height = 768;
const stride = width * 4;

fn pixel(mask: []const u8, x: u32, y: u32) u32 {
    return std.mem.readInt(u32, mask[y * stride + x * 4 ..][0..4], .little);
}

fn lookups(comptime n: usize, source: u32, draw: u32) [n]u32 {
    var out: [n]u32 = undefined;
    for (&out, 0..) |*v, i| v.* = @intCast(@as(u64, i) * source / draw);
    return out;
}

const key: lcd_mask.Key = .{ .source_w = 160, .source_h = 144, .draw_w = 640, .draw_h = 576, .rect = .{ .x = 192, .y = 96, .width = 640, .height = 576 } };

test "regular 4x mask matches display_effect coverage at every pixel" {
    const mask = try std.testing.allocator.alloc(u8, stride * height);
    defer std.testing.allocator.free(mask);
    const cols = lookups(640, 160, 640);
    const rows = lookups(576, 144, 576);
    try std.testing.expect(lcd_mask.build(mask, stride, height, key, &cols, &rows));
    const cells_x = display_effect.lcdGridCellsPerPeriod(160, 640);
    const cells_y = display_effect.lcdGridCellsPerPeriod(144, 576);
    for (0..576) |y| {
        for (0..640) |x| {
            const xi: u32 = @intCast(x);
            const yi: u32 = @intCast(y);
            const vertical: u8 = if (xi == 0) 255 else display_effect.lcdGridCoverage(160, 640, xi, cells_x);
            const horizontal: u8 = if (yi == 0) 255 else display_effect.lcdGridCoverage(144, 576, yi, cells_y);
            const expected = display_effect.lcdOverlayPixelCoverage(display_effect.lcdStripeColumn(&cols, x), vertical, horizontal);
            try std.testing.expectEqual(expected, pixel(mask, 192 + xi, 96 + yi));
        }
    }
}

test "irregular columns put grid lines on source boundaries" {
    const mask = try std.testing.allocator.alloc(u8, stride * height);
    defer std.testing.allocator.free(mask);
    // 3, 5, 3, 5 ... destination columns per source column: not the uniform mapping.
    var cols: [640]u32 = undefined;
    var source: u32 = 0;
    var run: u32 = 0;
    for (&cols) |*c| {
        c.* = source;
        run += 1;
        if (run == (if (source % 2 == 0) @as(u32, 3) else 5)) {
            source += 1;
            run = 0;
        }
    }
    const rows = lookups(576, 144, 576);
    try std.testing.expect(lcd_mask.build(mask, stride, height, key, &cols, &rows));
    const cells_x = display_effect.lcdGridCellsPerPeriod(160, 640);
    for (0..640) |x| {
        const boundary = display_effect.lcdGridBoundary(&cols, x, cells_x);
        const vertical: u8 = if (boundary) 255 else 0;
        const horizontal: u8 = 255;
        const expected = display_effect.lcdOverlayPixelCoverage(display_effect.lcdStripeColumn(&cols, x), vertical, horizontal);
        try std.testing.expectEqual(expected, pixel(mask, 192 + @as(u32, @intCast(x)), 96));
    }
}

test "mask is transparent outside the viewport" {
    const mask = try std.testing.allocator.alloc(u8, stride * height);
    defer std.testing.allocator.free(mask);
    @memset(mask, 0xaa);
    const cols = lookups(640, 160, 640);
    const rows = lookups(576, 144, 576);
    try std.testing.expect(lcd_mask.build(mask, stride, height, key, &cols, &rows));
    try std.testing.expectEqual(@as(u32, 0), pixel(mask, 0, 0));
    try std.testing.expectEqual(@as(u32, 0), pixel(mask, 1023, 767));
    try std.testing.expectEqual(@as(u32, 0), pixel(mask, 191, 96));
    try std.testing.expectEqual(@as(u32, 0), pixel(mask, 832, 671));
}

test "mask rejects lookups shorter than the viewport" {
    const mask = try std.testing.allocator.alloc(u8, stride * height);
    defer std.testing.allocator.free(mask);
    const cols = lookups(639, 160, 640);
    const rows = lookups(576, 144, 576);
    try std.testing.expect(!lcd_mask.build(mask, stride, height, key, &cols, &rows));
}

test "mask rejects a buffer smaller than the screen" {
    const mask = try std.testing.allocator.alloc(u8, stride * height - 1);
    defer std.testing.allocator.free(mask);
    const cols = lookups(640, 160, 640);
    const rows = lookups(576, 144, 576);
    try std.testing.expect(!lcd_mask.build(mask, stride, height, key, &cols, &rows));
}
