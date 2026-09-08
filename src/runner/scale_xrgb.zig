//! Scales XRGB8888 frames into rotated BGRA output with source-space effects.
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

    switch (request.effect) {
        .off => scaleUnmodified(source, source_pitch, destination, request),
        .lcd, .scanlines => scaleWithEffect(source, source_pitch, destination, request),
    }
}

fn scaleUnmodified(
    source: []const u8,
    source_pitch: usize,
    destination: []u8,
    request: ScaleRequest,
) void {
    var dst_row: u32 = 0;
    while (dst_row < request.draw_height) : (dst_row += 1) {
        const source_row = @min(request.row_lut[dst_row], request.source_height - 1);
        const source_row_base = @as(usize, source_row) * source_pitch;
        const physical_y = request.frame_height - 1 - (request.y_offset + dst_row);
        const destination_row_base = @as(usize, physical_y) * @as(usize, request.frame_width) * 4;

        var dst_col: u32 = 0;
        while (dst_col < request.draw_width) : (dst_col += 1) {
            const source_col = @min(request.col_lut[dst_col], request.source_width - 1);
            const source_index = source_row_base + @as(usize, source_col) * 4;
            const physical_x = request.frame_width - 1 - (request.x_offset + dst_col);
            const destination_index = destination_row_base + @as(usize, physical_x) * 4;
            writeOpaquePixel(destination, destination_index, source, source_index);
        }
    }
}

fn scaleWithEffect(
    source: []const u8,
    source_pitch: usize,
    destination: []u8,
    request: ScaleRequest,
) void {
    var dst_row: u32 = 0;
    while (dst_row < request.draw_height) : (dst_row += 1) {
        const source_row = @min(request.row_lut[dst_row], request.source_height - 1);
        const source_row_base = @as(usize, source_row) * source_pitch;
        const dimmed_row = request.effect == .scanlines and display_effect.sourceBandDimmed(source_row);
        const physical_y = request.frame_height - 1 - (request.y_offset + dst_row);
        const destination_row_base = @as(usize, physical_y) * @as(usize, request.frame_width) * 4;

        var dst_col: u32 = 0;
        while (dst_col < request.draw_width) : (dst_col += 1) {
            const source_col = @min(request.col_lut[dst_col], request.source_width - 1);
            const source_index = source_row_base + @as(usize, source_col) * 4;
            const physical_x = request.frame_width - 1 - (request.x_offset + dst_col);
            const destination_index = destination_row_base + @as(usize, physical_x) * 4;
            const dimmed = if (request.effect == .lcd)
                display_effect.sourceBandDimmed(source_col)
            else
                dimmed_row;
            writeEffectedPixel(destination, destination_index, source, source_index, request.effect, dimmed);
        }
    }
}

fn writeOpaquePixel(destination: []u8, destination_index: usize, source: []const u8, source_index: usize) void {
    destination[destination_index + 0] = source[source_index + 0];
    destination[destination_index + 1] = source[source_index + 1];
    destination[destination_index + 2] = source[source_index + 2];
    destination[destination_index + 3] = 0xFF;
}

fn writeEffectedPixel(
    destination: []u8,
    destination_index: usize,
    source: []const u8,
    source_index: usize,
    effect: display_effect.DisplayEffect,
    dimmed: bool,
) void {
    var b = source[source_index + 0];
    var g = source[source_index + 1];
    var r = source[source_index + 2];
    if (dimmed) {
        b = display_effect.attenuateChannel(effect, b);
        g = display_effect.attenuateChannel(effect, g);
        r = display_effect.attenuateChannel(effect, r);
    }
    destination[destination_index + 0] = b;
    destination[destination_index + 1] = g;
    destination[destination_index + 2] = r;
    destination[destination_index + 3] = 0xFF;
}
