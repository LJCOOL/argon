//! Compares the target NEON RGB565 scaler with an independent scalar reference.
const std = @import("std");
const c_neon = @cImport(@cInclude("scale_neon.h"));

const frame_width: u32 = 11;
const frame_height: u32 = 7;
const draw_width: u32 = 7;
const draw_height: u32 = 4;
const source_width: u32 = 6;
const source_height: u32 = 3;
const source_stride: u32 = 8;
const destination_column: u32 = 2;
const y_offset: u32 = 1;

const column_lut_rev = [_]u32{ 5, 4, 3, 2, 1, 0, 3 };
const row_lut = [_]u32{ 0, 0, 1, 2 };
const source = [_]u16{
    0x0000, 0xFFFF, 0xF800, 0x07E0, 0x001F, 0x8410, 0xDEAD, 0xBEEF,
    0x1234, 0xABCD, 0x5A5A, 0x7BEF, 0x39E7, 0xC618, 0x1357, 0x2468,
    0x2222, 0x4444, 0x6666, 0x8888, 0xAAAA, 0xCCCC, 0xAAAA, 0x5555,
};

const effect_off: u32 = @intCast(c_neon.SCALE_EFFECT_OFF);
const effect_scanlines: u32 = @intCast(c_neon.SCALE_EFFECT_SCANLINES);

/// Compares every supported effect mode against the scalar reference.
pub fn main() !void {
    if (effect_off != 0 or effect_scanlines != 1) return error.InvalidEffectAbi;
    const modes = [_]u32{ effect_off, effect_scanlines };
    var expected = [_]u32{0} ** (frame_width * frame_height);
    var actual = [_]u32{0} ** (frame_width * frame_height);

    for (modes) |mode| {
        @memset(expected[0..], 0xA5A5A5A5);
        @memset(actual[0..], 0xA5A5A5A5);
        referenceScale(source[0..], expected[0..], mode);
        c_neon.scale_neon_rgb565_to_bgra32(
            source[0..].ptr,
            source_stride,
            actual[0..].ptr,
            frame_width,
            frame_height,
            draw_width,
            draw_height,
            column_lut_rev[0..].ptr,
            row_lut[0..].ptr,
            destination_column,
            y_offset,
            mode,
        );

        for (actual, expected, 0..) |got, want, index| {
            if (got != want) {
                std.debug.print("NEON mismatch mode={d} pixel={d} got=0x{x} want=0x{x}\n", .{ mode, index, got, want });
                return error.NEONMismatch;
            }
        }
    }
}

fn referenceScale(source_pixels: []const u16, destination: []u32, effect_mode: u32) void {
    var dst_row: u32 = 0;
    while (dst_row < draw_height) : (dst_row += 1) {
        const source_row = row_lut[dst_row];
        const physical_y = frame_height - 1 - (y_offset + dst_row);
        var dst_col: u32 = 0;
        while (dst_col < draw_width) : (dst_col += 1) {
            const source_col = column_lut_rev[dst_col];
            const source_pixel = source_pixels[@as(usize, source_row) * source_stride + source_col];
            var pixel = rgb565ToBgra(source_pixel);
            if (effect_mode == effect_scanlines and (source_row & 1) != 0) {
                pixel = attenuateRgb(pixel, 3, 4);
            }
            const physical_x = destination_column + dst_col;
            destination[@as(usize, physical_y) * frame_width + physical_x] = pixel;
        }
    }
}

fn rgb565ToBgra(pixel: u16) u32 {
    const r5: u32 = (pixel >> 11) & 0x1F;
    const g6: u32 = (pixel >> 5) & 0x3F;
    const b5: u32 = pixel & 0x1F;
    const r: u32 = (r5 << 3) | (r5 >> 2);
    const g: u32 = (g6 << 2) | (g6 >> 4);
    const b: u32 = (b5 << 3) | (b5 >> 2);
    return b | (g << 8) | (r << 16) | 0xFF000000;
}

fn attenuateRgb(pixel: u32, numerator: u32, denominator: u32) u32 {
    const b = ((pixel >> 0) & 0xFF) * numerator / denominator;
    const g = ((pixel >> 8) & 0xFF) * numerator / denominator;
    const r = ((pixel >> 16) & 0xFF) * numerator / denominator;
    return b | (g << 8) | (r << 16) | 0xFF000000;
}
