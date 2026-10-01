//! Exercises video neon behavior and regression cases.

const subject = @import("video_neon.zig");
const SoftwareFrame = subject.TestAccess.SoftwareFrame;
const c_neon = subject.TestAccess.c_neon;
const copyStagedArgbFrameToTightPage = subject.copyStagedArgbFrameToTightPage;
const device = subject.TestAccess.device;
const libretro = subject.TestAccess.libretro;
const stageNeonCoreFrame = subject.stageNeonCoreFrame;
const std = @import("std");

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
