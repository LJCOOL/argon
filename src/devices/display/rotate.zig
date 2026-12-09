//! Copies an upright logical image into physical panel order in one pass, for every panel orientation.

const std = @import("std");
const PanelOrientation = @import("../config.zig").PanelOrientation;
const panel_order = @import("../panel_order.zig");

const tile: u32 = 8;

/// Copies a tight `src_w` by `src_h` image into `dst` rows of `dst_stride_px` pixels in panel order.
/// Reads row-major in 8x8 tiles; pixels past the physical width of each row stay untouched.
pub fn copy(comptime o: PanelOrientation, src: []const u32, src_w: u32, src_h: u32, dst: []u32, dst_stride_px: u32) void {
    const phys = panel_order.physicalSize(o, src_w, src_h);
    std.debug.assert(src.len >= @as(usize, src_w) * src_h);
    std.debug.assert(dst_stride_px >= phys.w);
    std.debug.assert(phys.h == 0 or dst.len >= @as(usize, dst_stride_px) * (phys.h - 1) + phys.w);
    switch (o) {
        .upright => for (0..src_h) |y| {
            @memcpy(dst[y * dst_stride_px ..][0..src_w], src[y * src_w ..][0..src_w]);
        },
        .rotated_180 => for (0..src_h) |y| {
            const row = dst[(src_h - 1 - y) * dst_stride_px ..][0..src_w];
            const from = src[y * src_w ..][0..src_w];
            for (from, 0..) |pixel, x| row[src_w - 1 - x] = pixel;
        },
        .rotated_90, .rotated_270 => {
            var ty: u32 = 0;
            while (ty < src_h) : (ty += tile) {
                const y_end = @min(ty + tile, src_h);
                var tx: u32 = 0;
                while (tx < src_w) : (tx += tile) {
                    const x_end = @min(tx + tile, src_w);
                    var y = ty;
                    while (y < y_end) : (y += 1) {
                        const row = src[@as(usize, y) * src_w ..];
                        var x = tx;
                        while (x < x_end) : (x += 1) {
                            const p = panel_order.point(o, x, y, src_w, src_h);
                            dst[@as(usize, p.y) * dst_stride_px + p.x] = row[x];
                        }
                    }
                }
            }
        },
    }
}

/// Reads panel-order rows of `src_stride_px` pixels back into a tight upright `dst_w` by `dst_h` image.
pub fn copyBack(comptime o: PanelOrientation, src: []const u32, src_stride_px: u32, dst: []u32, dst_w: u32, dst_h: u32) void {
    std.debug.assert(dst.len >= @as(usize, dst_w) * dst_h);
    var ty: u32 = 0;
    while (ty < dst_h) : (ty += tile) {
        const y_end = @min(ty + tile, dst_h);
        var tx: u32 = 0;
        while (tx < dst_w) : (tx += tile) {
            const x_end = @min(tx + tile, dst_w);
            var y = ty;
            while (y < y_end) : (y += 1) {
                var x = tx;
                while (x < x_end) : (x += 1) {
                    const p = panel_order.point(o, x, y, dst_w, dst_h);
                    dst[@as(usize, y) * dst_w + x] = src[@as(usize, p.y) * src_stride_px + p.x];
                }
            }
        }
    }
}

/// Builds physical row `py` of the panel-order image of a tight upright `src_w` by `src_h` frame.
/// `dst` holds at least the physical width; used where rows are written one at a time.
pub fn panelRow(comptime o: PanelOrientation, src: []const u32, src_w: u32, src_h: u32, py: u32, dst: []u32) void {
    const phys = panel_order.physicalSize(o, src_w, src_h);
    std.debug.assert(py < phys.h and dst.len >= phys.w);
    for (dst[0..phys.w], 0..) |*out, i| {
        const px: u32 = @intCast(i);
        // Inverts `panel_order.point`.
        const x: u32, const y: u32 = switch (o) {
            .upright => .{ px, py },
            .rotated_180 => .{ src_w - 1 - px, src_h - 1 - py },
            .rotated_90 => .{ py, src_h - 1 - px },
            .rotated_270 => .{ src_w - 1 - py, px },
        };
        out.* = src[@as(usize, y) * src_w + x];
    }
}
