//! Stages core pixels and renders bounded NEON fallback images into caller storage.

const std = @import("std");
const device = @import("device");
const libretro = @import("libretro.zig");
const display_effect = @import("display_effect");
const frame_ops = @import("video_frame.zig");
const SoftwareFrame = frame_ops.SoftwareFrame;
const validateSoftwareFrameSpan = frame_ops.validateSoftwareFrameSpan;
const c_neon = @cImport(@cInclude("scale_neon.h"));

/// Describes borrowed core pixels, destination layout, and reversed sampling lookups.
pub const NeonCoreInput = struct {
    frame: SoftwareFrame,
    format: u32,
    destination_stride: u32,
    draw_w: u32,
    draw_h: u32,
    x_offset: u32,
    y_offset: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
};

/// Describes a bounded destination viewport and borrowed nearest-neighbour lookups.
pub const NeonViewportGeometry = struct {
    x_offset: u32,
    y_offset: u32,
    draw_w: u32,
    draw_h: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
};

/// Converts validated core pixels into reversed ARGB staging; rejects incompatible formats, alignment, storage, or geometry.
pub fn stageNeonCoreFrame(destination: []u32, input: NeonCoreInput) bool {
    const bytes_per_pixel: usize = switch (input.format) {
        libretro.RETRO_PIXEL_FORMAT_RGB565 => 2,
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => 4,
        else => return false,
    };
    if (input.frame.bytes_per_pixel != bytes_per_pixel or
        (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565 and input.frame.format != .rgb565) or
        (input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888 and input.frame.format != .xrgb8888)) return false;
    if (!validateSoftwareFrameSpan(input.frame, null)) return false;
    if (input.frame.width == 0 or input.frame.height == 0 or input.draw_w == 0 or input.draw_h == 0 or
        input.destination_stride < device.config.screen_width or
        input.draw_w > device.config.screen_width or input.draw_h > device.config.screen_height or
        input.x_offset > input.destination_stride or input.draw_w > input.destination_stride - input.x_offset or
        input.y_offset > device.config.screen_height or input.draw_h > device.config.screen_height - input.y_offset or
        input.col_lut_rev.len < @as(usize, input.draw_w) or input.row_lut.len < @as(usize, input.draw_h)) return false;

    const destination_pixels = std.math.mul(usize, @as(usize, input.destination_stride), @as(usize, device.config.screen_height)) catch return false;
    if (destination.len < destination_pixels) return false;

    const source_alignment: usize = if (bytes_per_pixel == 2) @alignOf(u16) else @alignOf(u32);
    if (@intFromPtr(input.frame.bytes) % source_alignment != 0 or @intFromPtr(destination.ptr) % @alignOf(u32) != 0) return false;

    var bounded_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var bounded_row_lut: [device.config.screen_height]u32 = undefined;
    var col: u32 = 0;
    while (col < input.draw_w) : (col += 1) {
        bounded_col_lut_rev[col] = @min(input.col_lut_rev[col], input.frame.width - 1);
    }
    var row: u32 = 0;
    while (row < input.draw_h) : (row += 1) {
        bounded_row_lut[row] = @min(input.row_lut[row], input.frame.height - 1);
    }

    @memset(destination[0..destination_pixels], 0xff000000);

    switch (input.format) {
        libretro.RETRO_PIXEL_FORMAT_RGB565 => c_neon.scale_neon_rgb565_to_bgra32(
            @ptrCast(@alignCast(input.frame.bytes)),
            @intCast(input.frame.pitch / @sizeOf(u16)),
            destination.ptr,
            input.destination_stride,
            device.config.screen_height,
            input.draw_w,
            input.draw_h,
            &bounded_col_lut_rev,
            &bounded_row_lut,
            input.destination_stride - input.x_offset - input.draw_w,
            input.y_offset,
            @intFromEnum(display_effect.DisplayEffect.off),
        ),
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => c_neon.scale_neon_xrgb8888_to_bgra32(
            @ptrCast(@alignCast(input.frame.bytes)),
            @intCast(input.frame.pitch / @sizeOf(u32)),
            destination.ptr,
            input.destination_stride,
            device.config.screen_height,
            input.draw_w,
            input.draw_h,
            &bounded_col_lut_rev,
            &bounded_row_lut,
            input.destination_stride - input.x_offset - input.draw_w,
            input.y_offset,
        ),
        else => unreachable,
    }
    return true;
}

/// Fills reversed-column and forward-row nearest-neighbour lookups; rejects invalid dimensions or insufficient storage.
pub fn fillNeonFallbackLuts(
    col_lut_rev: []u32,
    row_lut: []u32,
    source_width: u32,
    source_height: u32,
    draw_w: u32,
    draw_h: u32,
) bool {
    if (source_width == 0 or source_height == 0 or draw_w == 0 or draw_h == 0 or
        draw_w > device.config.screen_width or draw_h > device.config.screen_height or
        col_lut_rev.len < @as(usize, draw_w) or row_lut.len < @as(usize, draw_h)) return false;

    var col: u32 = 0;
    while (col < draw_w) : (col += 1) {
        const source_col = (@as(u64, draw_w - 1 - col) * source_width) / draw_w;
        col_lut_rev[col] = @intCast(@min(source_col, @as(u64, source_width - 1)));
    }
    var row: u32 = 0;
    while (row < draw_h) : (row += 1) {
        const source_row = (@as(u64, row) * source_height) / draw_h;
        row_lut[row] = @intCast(@min(source_row, @as(u64, source_height - 1)));
    }
    return true;
}

/// Renders a core image into supplied destination storage using bounded viewport lookups; rejects invalid frame or geometry.
pub fn renderNeonBaseFrame(destination: []u32, frame: SoftwareFrame, geometry: NeonViewportGeometry) bool {
    if (frame.width == 0 or frame.height == 0 or geometry.draw_w == 0 or geometry.draw_h == 0 or
        geometry.draw_w > device.config.screen_width or geometry.draw_h > device.config.screen_height or
        geometry.x_offset > device.config.screen_width or geometry.draw_w > device.config.screen_width - geometry.x_offset or
        geometry.y_offset > device.config.screen_height or geometry.draw_h > device.config.screen_height - geometry.y_offset or
        geometry.col_lut_rev.len < @as(usize, geometry.draw_w) or geometry.row_lut.len < @as(usize, geometry.draw_h)) return false;
    if (!validateSoftwareFrameSpan(frame, null)) return false;

    var bounded_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var bounded_row_lut: [device.config.screen_height]u32 = undefined;
    var col: u32 = 0;
    while (col < geometry.draw_w) : (col += 1) {
        bounded_col_lut_rev[col] = @min(geometry.col_lut_rev[col], frame.width - 1);
    }
    var row: u32 = 0;
    while (row < geometry.draw_h) : (row += 1) {
        bounded_row_lut[row] = @min(geometry.row_lut[row], frame.height - 1);
    }

    const format = switch (frame.format) {
        .rgb565 => libretro.RETRO_PIXEL_FORMAT_RGB565,
        .xrgb8888 => libretro.RETRO_PIXEL_FORMAT_XRGB8888,
    };
    return stageNeonCoreFrame(destination, .{
        .frame = frame,
        .format = format,
        .destination_stride = device.config.screen_width,
        .draw_w = geometry.draw_w,
        .draw_h = geometry.draw_h,
        .x_offset = geometry.x_offset,
        .y_offset = geometry.y_offset,
        .col_lut_rev = bounded_col_lut_rev[0..geometry.draw_w],
        .row_lut = bounded_row_lut[0..geometry.draw_h],
    });
}

/// Copies active ARGB rows between explicit strides; rejects empty dimensions, overflow, or insufficient storage.
pub fn copyStagedArgbFrameToTightPage(
    destination: []u8,
    destination_stride_bytes: usize,
    source: []const u8,
    source_stride_bytes: usize,
    width: u32,
    height: u32,
) bool {
    const row_bytes = std.math.mul(usize, @as(usize, width), @sizeOf(u32)) catch return false;
    const source_bytes = std.math.mul(usize, source_stride_bytes, @as(usize, height)) catch return false;
    const destination_bytes = std.math.mul(usize, destination_stride_bytes, @as(usize, height)) catch return false;
    if (width == 0 or height == 0 or source_stride_bytes < row_bytes or destination_stride_bytes < row_bytes or
        source.len < source_bytes or destination.len < destination_bytes) return false;

    var row: usize = 0;
    while (row < height) : (row += 1) {
        const source_offset = row * source_stride_bytes;
        const destination_offset = row * destination_stride_bytes;
        @memcpy(
            destination[destination_offset..][0..row_bytes],
            source[source_offset..][0..row_bytes],
        );
    }
    return true;
}

test "NEON core staging converts RGB565 with nearest-neighbour geometry" {
    var source: [16]u8 align(@alignOf(u16)) = .{
        0x00, 0xf8, 0x1f, 0x00, 0xe0, 0x07, 0xaa, 0xaa,
        0x1f, 0x00, 0x1f, 0x00, 0xff, 0xff, 0xbb, 0xbb,
    };
    const frame = SoftwareFrame{
        .bytes = &source,
        .width = 3,
        .height = 2,
        .pitch = 8,
        .bytes_per_pixel = 2,
        .format = .rgb565,
    };
    const col_lut_rev = [_]u32{ 99, 2, 99 };
    const row_lut = [_]u32{ 99, 0 };
    const destination_stride = device.config.screen_width + 2;
    var destination = [_]u32{0xff000000} ** (destination_stride * device.config.screen_height);
    const destination_col = destination_stride - 1 - 3;

    try std.testing.expect(stageNeonCoreFrame(destination[0..], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));

    const physical_row0 = device.config.screen_height - 2;
    const physical_row1 = device.config.screen_height - 3;
    try std.testing.expectEqual(@as(u32, 0xffffffff), destination[physical_row0 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xffffffff), destination[physical_row0 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xffffffff), destination[physical_row0 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), destination[physical_row1 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), destination[physical_row1 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), destination[physical_row1 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff000000), destination[0]);
    try std.testing.expectEqual(@as(u32, 0xff000000), destination[5 * destination_stride + destination_stride - 1]);

    var oversized_pitch = frame;
    oversized_pitch.pitch = @as(usize, std.math.maxInt(u32)) + 1;
    try std.testing.expect(!stageNeonCoreFrame(destination[0..], .{
        .frame = oversized_pitch,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
    try std.testing.expect(!stageNeonCoreFrame(destination[0 .. destination.len - 1], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
}

test "NEON core staging converts XRGB8888 with nearest-neighbour geometry" {
    var source: [24]u8 align(@alignOf(u32)) = .{
        0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00, 0xaa, 0xaa, 0xaa, 0xaa,
        0x99, 0x88, 0x77, 0x00, 0xcc, 0xbb, 0xaa, 0x00, 0xbb, 0xbb, 0xbb, 0xbb,
    };
    const frame = SoftwareFrame{
        .bytes = &source,
        .width = 2,
        .height = 2,
        .pitch = 12,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    const col_lut_rev = [_]u32{ 99, 99, 0 };
    const row_lut = [_]u32{ 99, 0 };
    const destination_stride = device.config.screen_width + 2;
    var destination = [_]u32{0xff000000} ** (destination_stride * device.config.screen_height);
    const destination_col = destination_stride - 1 - 3;

    try std.testing.expect(stageNeonCoreFrame(destination[0..], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));

    const physical_row0 = device.config.screen_height - 2;
    const physical_row1 = device.config.screen_height - 3;
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), destination[physical_row0 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), destination[physical_row0 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xff778899), destination[physical_row0 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff445566), destination[physical_row1 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xff445566), destination[physical_row1 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xff112233), destination[physical_row1 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff000000), destination[0]);

    var oversized_pitch = frame;
    oversized_pitch.pitch = @as(usize, std.math.maxInt(u32)) + 1;
    try std.testing.expect(!stageNeonCoreFrame(destination[0..], .{
        .frame = oversized_pitch,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
}

test "staged ARGB fallback copy respects source and tight page strides" {
    const source_stride = 5 * @sizeOf(u32);
    const destination_stride = 3 * @sizeOf(u32);
    const source = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0xaa, 0xaa, 0xaa, 0xaa, 0xbb, 0xbb, 0xbb, 0xbb, 0xcc, 0xcc, 0xcc, 0xcc,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0xdd, 0xdd, 0xdd, 0xdd, 0xee, 0xee, 0xee, 0xee, 0xff, 0xff, 0xff, 0xff,
    };
    var destination = [_]u8{0xa5} ** (destination_stride * 2);

    try std.testing.expect(copyStagedArgbFrameToTightPage(
        destination[0..],
        destination_stride,
        source[0..],
        source_stride,
        3,
        2,
    ));

    try std.testing.expectEqualSlices(u8, source[0..12], destination[0..12]);
    try std.testing.expectEqualSlices(u8, source[20..32], destination[12..24]);
}

test "NEON core staging rejects draw widths beyond the framebuffer" {
    var source: [4]u8 align(@alignOf(u32)) = .{ 0x33, 0x22, 0x11, 0x00 };
    const frame = SoftwareFrame{
        .bytes = &source,
        .width = 1,
        .height = 1,
        .pitch = 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    var col_lut_rev: [device.config.screen_width + 1]u32 = undefined;
    @memset(&col_lut_rev, 0);
    const row_lut = [_]u32{0};
    const destination_stride = device.config.screen_width + 1;
    var destination = [_]u32{0xff000000} ** (destination_stride * device.config.screen_height);

    try std.testing.expect(!stageNeonCoreFrame(destination[0..], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .destination_stride = destination_stride,
        .draw_w = device.config.screen_width + 1,
        .draw_h = 1,
        .x_offset = 0,
        .y_offset = 0,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
}

test "NEON XRGB staging scales into the reversed MI_GFX viewport" {
    const source = [_]u32{
        0x00112233, 0x00445566,
        0x00778899, 0x00aabbcc,
    };
    const col_lut_rev = [_]u32{ 1, 1, 0 };
    const row_lut = [_]u32{ 0, 1 };
    var destination = [_]u32{0xdeadbeef} ** (5 * 3);

    c_neon.scale_neon_xrgb8888_to_bgra32(
        source[0..].ptr,
        2,
        destination[0..].ptr,
        5,
        3,
        3,
        2,
        col_lut_rev[0..].ptr,
        row_lut[0..].ptr,
        1,
        0,
    );

    try std.testing.expectEqualSlices(u32, &[_]u32{
        0xFF000000, 0xFF000000, 0xFF000000, 0xFF000000, 0xFF000000,
        0xFF000000, 0xFFAABBCC, 0xFFAABBCC, 0xFF778899, 0xFF000000,
        0xFF000000, 0xFF445566, 0xFF445566, 0xFF112233, 0xFF000000,
    }, &destination);
}
