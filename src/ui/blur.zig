//! Applies blur and tint to pixels.

const std = @import("std");
const z2d = @import("z2d");

/// Launcher header region height.
pub const HEADER_REGION_HEIGHT: u32 = 50;
/// Launcher footer region height.
pub const FOOTER_REGION_HEIGHT: u32 = 56;
/// Default blur radius.
pub const BLUR_RADIUS: u32 = 3;
/// Default tint opacity byte.
pub const TINT_OPACITY: u8 = 204;

/// Blurs caller-owned columns in range.
pub fn applyBoxBlur(buf: []z2d.pixel.ARGB, width: u32, _: u32, y_start: u32, y_end: u32, radius: u32) void {
    applyBoxBlurRegion(buf, width, y_start, y_end, 0, width - 1, radius);
}

/// Blurs an inclusive rectangle.
pub fn applyBoxBlurRegion(buf: []z2d.pixel.ARGB, width: u32, y_start: u32, y_end: u32, x_start: u32, x_end: u32, radius: u32) void {
    const w = @as(usize, width);
    const kernel_size: u64 = 2 * radius + 1;
    const region_height = y_end - y_start + 1;

    var temp_row: [1024]z2d.pixel.ARGB = undefined;
    var temp_col: [128]z2d.pixel.ARGB = undefined;

    var y = y_start;
    while (y <= y_end) : (y += 1) {
        const row_start = @as(usize, y) * w;
        @memcpy(temp_row[0..w], buf[row_start .. row_start + w]);

        var x = x_start;
        while (x <= x_end) : (x += 1) {
            var r_sum: u64 = 0;
            var g_sum: u64 = 0;
            var b_sum: u64 = 0;
            var k: u32 = 0;
            while (k < kernel_size) : (k += 1) {
                const cx = clampU32(x + k - radius, x_start, x_end);
                const px = temp_row[@as(usize, cx)];
                r_sum += px.r;
                g_sum += px.g;
                b_sum += px.b;
            }
            buf[row_start + @as(usize, x)] = .{
                .b = @intCast(b_sum / kernel_size),
                .g = @intCast(g_sum / kernel_size),
                .r = @intCast(r_sum / kernel_size),
                .a = temp_row[@as(usize, x)].a,
            };
        }
    }

    var x = x_start;
    while (x <= x_end) : (x += 1) {
        var k: u32 = 0;
        while (k < region_height) : (k += 1) {
            temp_col[@as(usize, k)] = buf[@as(usize, y_start + k) * w + @as(usize, x)];
        }

        var vy = y_start;
        while (vy <= y_end) : (vy += 1) {
            var r_sum: u64 = 0;
            var g_sum: u64 = 0;
            var b_sum: u64 = 0;
            var ki: u32 = 0;
            while (ki < kernel_size) : (ki += 1) {
                const cy = clampU32(vy + ki - radius, y_start, y_end) - y_start;
                const px = temp_col[@as(usize, cy)];
                r_sum += px.r;
                g_sum += px.g;
                b_sum += px.b;
            }
            buf[@as(usize, vy) * w + @as(usize, x)] = .{
                .b = @intCast(b_sum / kernel_size),
                .g = @intCast(g_sum / kernel_size),
                .r = @intCast(r_sum / kernel_size),
                .a = temp_col[@as(usize, vy - y_start)].a,
            };
        }
    }
}

/// Tints columns and preserves alpha.
pub fn applyTint(buf: []z2d.pixel.ARGB, width: u32, y_start: u32, y_end: u32, tint_color: z2d.pixel.ARGB, opacity: u8) void {
    applyTintRegion(buf, width, y_start, y_end, 0, width - 1, tint_color, opacity);
}

/// Tints a rectangle using byte opacity.
pub fn applyTintRegion(buf: []z2d.pixel.ARGB, width: u32, y_start: u32, y_end: u32, x_start: u32, x_end: u32, tint_color: z2d.pixel.ARGB, opacity: u8) void {
    const w = @as(usize, width);
    const inv_opacity = 255 - @as(u32, opacity);
    const t_b = @as(u32, tint_color.b);
    const t_g = @as(u32, tint_color.g);
    const t_r = @as(u32, tint_color.r);

    var y = y_start;
    while (y <= y_end) : (y += 1) {
        const row_start = @as(usize, y) * w;
        var x = x_start;
        while (x <= x_end) : (x += 1) {
            const idx = row_start + @as(usize, x);
            const px = buf[idx];
            buf[idx] = .{
                .b = @intCast((@as(u32, px.b) * inv_opacity + t_b * @as(u32, opacity)) / 255),
                .g = @intCast((@as(u32, px.g) * inv_opacity + t_g * @as(u32, opacity)) / 255),
                .r = @intCast((@as(u32, px.r) * inv_opacity + t_r * @as(u32, opacity)) / 255),
                .a = px.a,
            };
        }
    }
}

fn clampU32(val: u32, lo: u32, hi: u32) u32 {
    if (val < lo) return lo;
    if (val > hi) return hi;
    return val;
}
