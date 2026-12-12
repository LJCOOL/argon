//! Builds the full-screen LCD grid mask for an upright logical image: the Flip's unrotated
//! mask with source columns read forward. Shared by the Brick and XU Mini M presenters.

const std = @import("std");
const display_effect = @import("display_effect");
const frame_request = @import("frame_request.zig");

/// The geometry that fully determines a mask.
pub const Key = struct { source_w: u32, source_h: u32, draw_w: u32, draw_h: u32, rect: frame_request.Rect };

/// Reports whether each lookup entry is the uniform mapping of its destination index.
fn isUniform(mapped: []const u32, source_pixels: u32, draw_pixels: u32) bool {
    if (mapped.len > draw_pixels) return false;
    for (mapped, 0..) |source, index| {
        const expected = @min(@as(u64, index) * source_pixels / draw_pixels, @as(u64, source_pixels - 1));
        if (source != expected) return false;
    }
    return true;
}

fn coverage(regular: bool, mapped: []const u32, source_pixels: u32, draw_pixels: u32, index: u32, cells: u32) u8 {
    if (index == 0) return 255;
    if (regular) return display_effect.lcdGridCoverage(source_pixels, draw_pixels, index, cells);
    return if (display_effect.lcdGridBoundary(mapped, index, cells)) 255 else 0;
}

/// Writes a `stride_bytes`-row mask covering `screen_height` rows, zero outside `key.rect`.
/// Returns false when the geometry is empty, off the screen, or the lookups or buffer are short.
pub fn build(
    destination: []u8,
    stride_bytes: u32,
    screen_height: u32,
    key: Key,
    source_cols: []const u32,
    source_rows: []const u32,
) bool {
    const r = key.rect;
    if (key.source_w == 0 or key.source_h == 0 or key.draw_w == 0 or key.draw_h == 0) return false;
    if (r.width == 0 or r.height == 0) return false;
    const screen_width = stride_bytes / 4;
    if (r.x > screen_width or r.width > screen_width - r.x or r.y > screen_height or r.height > screen_height - r.y) return false;
    if (source_cols.len < r.width or source_rows.len < r.height) return false;
    const used = @as(usize, stride_bytes) * screen_height;
    if (destination.len < used) return false;
    @memset(destination[0..used], 0);

    const cols = source_cols[0..r.width];
    const rows = source_rows[0..r.height];
    const cells_x = display_effect.lcdGridCellsPerPeriod(key.source_w, key.draw_w);
    const cells_y = display_effect.lcdGridCellsPerPeriod(key.source_h, key.draw_h);
    const regular_cols = isUniform(cols, key.source_w, key.draw_w);
    const regular_rows = isUniform(rows, key.source_h, key.draw_h);

    for (0..r.height) |y| {
        const yi: u32 = @intCast(y);
        const horizontal = coverage(regular_rows, rows, key.source_h, key.draw_h, yi, cells_y);
        const row = destination[(@as(usize, r.y) + y) * stride_bytes ..];
        for (0..r.width) |x| {
            const xi: u32 = @intCast(x);
            const vertical = coverage(regular_cols, cols, key.source_w, key.draw_w, xi, cells_x);
            const value = display_effect.lcdOverlayPixelCoverage(display_effect.lcdStripeColumn(cols, x), vertical, horizontal);
            std.mem.writeInt(u32, row[(@as(usize, r.x) + x) * 4 ..][0..4], value, .little);
        }
    }
    return true;
}
