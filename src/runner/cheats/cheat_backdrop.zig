//! Builds the Cheats card backdrop: the paused game frame, dimmed, in panel scan order.
const std = @import("std");
const core_frame = @import("core_frame");

/// Halves each channel of an opaque colour.
pub fn dim(color: u32) u32 {
    return 0xff000000 | ((color >> 1) & 0x007f7f7f);
}

/// Dims a frame already composed with the display settings, in place.
pub fn dimInPlace(pixels: []u32) void {
    for (pixels) |*p| p.* = dim(p.*);
}

/// Paints `out` (sw x sh, panel order) with the frame aspect-fitted and dimmed, letterboxed in black;
/// without a usable frame it fills the dimmed `fallback`.
pub fn paint(out: []u32, sw: usize, sh: usize, rotated: bool, frame: ?core_frame.FrameView, fallback: u32) void {
    const f = usable(frame) orelse {
        @memset(out[0 .. sw * sh], dim(fallback));
        return;
    };
    @memset(out[0 .. sw * sh], 0xff000000);
    const fw: usize = f.width;
    const fh: usize = f.height;
    // Fit: compare fw/fh with sw/sh.
    const dw = if (fw * sh > sw * fh) sw else @max(1, fw * sh / fh);
    const dh = if (fw * sh > sw * fh) @max(1, fh * sw / fw) else sh;
    const ox = (sw - dw) / 2;
    const oy = (sh - dh) / 2;
    for (0..dh) |y| {
        const sy = y * fh / dh;
        for (0..dw) |x| {
            const sx = x * fw / dw;
            const lx = ox + x;
            const ly = oy + y;
            const index = if (rotated) (sh - 1 - ly) * sw + (sw - 1 - lx) else ly * sw + lx;
            out[index] = dim(sample(f, sx, sy));
        }
    }
}

fn usable(frame: ?core_frame.FrameView) ?core_frame.FrameView {
    const f = frame orelse return null;
    if (f.width == 0 or f.height == 0) return null;
    const need = @as(usize, f.width) * f.height * f.format.bytesPerPixel();
    return if (f.pixels.len >= need) f else null;
}

fn sample(f: core_frame.FrameView, x: usize, y: usize) u32 {
    const i = y * f.width + x;
    return switch (f.format) {
        .xrgb8888 => 0xff000000 | std.mem.readInt(u32, f.pixels[i * 4 ..][0..4], .little),
        .rgb565 => blk: {
            const p: u32 = std.mem.readInt(u16, f.pixels[i * 2 ..][0..2], .little);
            const r = (p >> 11) & 0x1f;
            const g = (p >> 5) & 0x3f;
            const b = p & 0x1f;
            break :blk 0xff000000 | ((r << 3 | r >> 2) << 16) | ((g << 2 | g >> 4) << 8) | (b << 3 | b >> 2);
        },
    };
}
