//! Scales XRGB8888 frames into rotated BGRA output with source-space effects.
const std = @import("std");
const display_effect = @import("display_effect");

/// Describes a nearest-neighbor XRGB8888 scaling operation.
pub const ScaleRequest = struct {
    /// Gives the destination framebuffer width.
    frame_width: u32,
    /// Gives the destination framebuffer height.
    frame_height: u32,
    /// Gives the source frame width.
    source_width: u32,
    /// Gives the source frame height.
    source_height: u32,
    /// Gives the viewport draw width.
    draw_width: u32,
    /// Gives the viewport draw height.
    draw_height: u32,
    /// Gives the viewport horizontal offset.
    x_offset: u32,
    /// Gives the viewport vertical offset.
    y_offset: u32,
    /// Maps logical destination columns to source columns.
    col_lut: []const u32,
    /// Maps physical destination columns to source columns.
    col_lut_rev: []const u32,
    /// Maps logical destination rows to source rows.
    row_lut: []const u32,
    /// Selects RGB attenuation by mapped source parity.
    effect: display_effect.DisplayEffect,
};

/// Scales packed XRGB8888 bytes into a reversed BGRA framebuffer.
///
/// Assumes valid extents, lookups, and destination viewport.
pub fn scaleXrgb8888(
    source: []const u8,
    source_pitch: usize,
    destination: []u8,
    request: ScaleRequest,
) void {
    if (request.source_width == 0 or request.source_height == 0 or
        request.draw_width == 0 or request.draw_height == 0) return;

    const dst_col0 = request.frame_width - request.x_offset - request.draw_width;
    switch (request.effect) {
        .off => scaleUnmodified(source, source_pitch, destination, request, dst_col0),
        .scanlines => scaleWithEffect(source, source_pitch, destination, request, dst_col0),
        .lcd => scaleUnmodified(source, source_pitch, destination, request, dst_col0),
    }
}

fn scaleUnmodified(
    source: []const u8,
    source_pitch: usize,
    destination: []u8,
    request: ScaleRequest,
    dst_col0: u32,
) void {
    const destination_pixels = std.mem.bytesAsSlice(u32, destination);
    var dst_row: u32 = 0;
    while (dst_row < request.draw_height) : (dst_row += 1) {
        const source_row = @min(request.row_lut[dst_row], request.source_height - 1);
        const source_row_base = @as(usize, source_row) * source_pitch;
        const physical_y = request.frame_height - 1 - (request.y_offset + dst_row);
        const destination_row = destination_pixels[@as(usize, physical_y) * @as(usize, request.frame_width) ..][0..@as(usize, request.frame_width)];

        var dst_col: u32 = 0;
        while (dst_col < request.draw_width) : (dst_col += 1) {
            const source_col = @min(request.col_lut_rev[dst_col], request.source_width - 1);
            const source_index = source_row_base + @as(usize, source_col) * 4;
            const xrgb = std.mem.readInt(u32, source[source_index..][0..4], .little);
            destination_row[@as(usize, dst_col0 + dst_col)] = xrgb | 0xff000000;
        }
    }
}

fn scaleWithEffect(
    source: []const u8,
    source_pitch: usize,
    destination: []u8,
    request: ScaleRequest,
    dst_col0: u32,
) void {
    const destination_pixels = std.mem.bytesAsSlice(u32, destination);
    var dst_row: u32 = 0;
    while (dst_row < request.draw_height) : (dst_row += 1) {
        const source_row = @min(request.row_lut[dst_row], request.source_height - 1);
        const source_row_base = @as(usize, source_row) * source_pitch;
        const dimmed_row = request.effect == .scanlines and display_effect.sourceBandDimmed(source_row);
        const physical_y = request.frame_height - 1 - (request.y_offset + dst_row);
        const destination_row = destination_pixels[@as(usize, physical_y) * @as(usize, request.frame_width) ..][0..@as(usize, request.frame_width)];

        var dst_col: u32 = 0;
        while (dst_col < request.draw_width) : (dst_col += 1) {
            const source_col = @min(request.col_lut_rev[dst_col], request.source_width - 1);
            const source_index = source_row_base + @as(usize, source_col) * 4;
            destination_row[@as(usize, dst_col0 + dst_col)] = effectedPixel(source, source_index, request.effect, dimmed_row);
        }
    }
}

fn effectedPixel(
    source: []const u8,
    source_index: usize,
    effect: display_effect.DisplayEffect,
    dimmed: bool,
) u32 {
    var b = source[source_index + 0];
    var g = source[source_index + 1];
    var r = source[source_index + 2];
    if (dimmed) {
        b = display_effect.attenuateChannel(effect, b);
        g = display_effect.attenuateChannel(effect, g);
        r = display_effect.attenuateChannel(effect, r);
    }
    return @as(u32, b) | (@as(u32, g) << 8) | (@as(u32, r) << 16) | 0xff000000;
}
