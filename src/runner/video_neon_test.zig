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

test "filtered staging blends fractional boundaries and keeps integer pixel blocks sharp" {
    const filter = @import("osd").ScalingFilter;
    const pixels = [_]u32{ 0x00000000, 0x00ffffff };
    const frame = SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var destination: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    for ([_]filter{ .sharp_bilinear, .bilinear }) |method| {
        try std.testing.expect(stageNeonCoreFrame(&destination, .{ .frame = frame, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .destination_stride = device.config.screen_width, .draw_w = 3, .draw_h = 1, .x_offset = 0, .y_offset = 0, .col_lut_rev = &.{ 1, 0, 0 }, .row_lut = &.{0}, .filter = method }));
        const start = destination.len - 3;
        try std.testing.expectEqualSlices(u32, &.{ 0xffffffff, 0xff808080, 0xff000000 }, destination[start..]);
    }
    try std.testing.expect(stageNeonCoreFrame(&destination, .{ .frame = frame, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .destination_stride = device.config.screen_width, .draw_w = 4, .draw_h = 1, .x_offset = 0, .y_offset = 0, .col_lut_rev = &.{ 1, 1, 0, 0 }, .row_lut = &.{0}, .filter = .sharp_bilinear }));
    try std.testing.expectEqualSlices(u32, &.{ 0xffffffff, 0xffffffff, 0xff000000, 0xff000000 }, destination[destination.len - 4 ..]);
}

test "bilinear softens integer enlargement while sharp coverage preserves blocks" {
    const pixels = [_]u32{ 0, 0x00ffffff };
    const frame = SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var destination: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    try std.testing.expect(stageNeonCoreFrame(&destination, .{ .frame = frame, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .destination_stride = device.config.screen_width, .draw_w = 4, .draw_h = 1, .x_offset = 0, .y_offset = 0, .col_lut_rev = &.{ 1, 1, 0, 0 }, .row_lut = &.{0}, .filter = .bilinear }));
    try std.testing.expectEqualSlices(u32, &.{ 0xffffffff, 0xffbfbfbf, 0xff404040, 0xff000000 }, destination[destination.len - 4 ..]);
}

test "sharp bilinear uses native bilinear when shrinking and converts RGB565 before blending" {
    const pixels = [_]u32{ 0, 0x00ffffff, 0x00ff0000, 0x000000ff };
    const frame = SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 4, .height = 1, .pitch = 16, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var destination: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    try std.testing.expect(stageNeonCoreFrame(&destination, .{ .frame = frame, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .destination_stride = device.config.screen_width, .draw_w = 1, .draw_h = 1, .x_offset = 0, .y_offset = 0, .col_lut_rev = &.{0}, .row_lut = &.{0}, .filter = .sharp_bilinear }));
    try std.testing.expectEqual(@as(u32, 0xffff8080), destination[destination.len - 1]);
    const rgb = [_]u16{ 0xf800, 0x001f };
    const rgb_frame = SoftwareFrame{ .bytes = @ptrCast(&rgb), .width = 2, .height = 1, .pitch = 4, .bytes_per_pixel = 2, .format = .rgb565 };
    try std.testing.expect(stageNeonCoreFrame(&destination, .{ .frame = rgb_frame, .format = libretro.RETRO_PIXEL_FORMAT_RGB565, .destination_stride = device.config.screen_width, .draw_w = 3, .draw_h = 1, .x_offset = 0, .y_offset = 0, .col_lut_rev = &.{ 1, 0, 0 }, .row_lut = &.{0}, .filter = .sharp_bilinear }));
    try std.testing.expectEqualSlices(u32, &.{ 0xff0000ff, 0xff800080, 0xffff0000 }, destination[destination.len - 3 ..]);
}

test "sharp bilinear blends all four neighbours at a pixel corner" {
    const pixels = [_]u32{ 0, 0x00ffffff, 0x00ff0000, 0x000000ff };
    const frame = SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 2, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var destination: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    try std.testing.expect(stageNeonCoreFrame(&destination, .{ .frame = frame, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .destination_stride = device.config.screen_width, .draw_w = 3, .draw_h = 3, .x_offset = 0, .y_offset = 0, .col_lut_rev = &.{ 1, 0, 0 }, .row_lut = &.{ 0, 0, 1 }, .filter = .sharp_bilinear }));
    try std.testing.expectEqual(@as(u32, 0xff804080), destination[(device.config.screen_height - 2) * device.config.screen_width + device.config.screen_width - 2]);
}

test "integer staging duplicates XRGB rows and columns without reversing or interpolating" {
    const pixels = [_]u32{ 0x00112233, 0x00445566, 0x00deadbe, 0x00778899, 0x00aabbcc, 0x00deadbe };
    const frame = SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 2, .pitch = 12, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var destination = [_]u32{0xdeadbeef} ** 48;
    try std.testing.expect(subject.stageIntegerCoreFrame(&destination, frame, 8, 6, 4));
    const top = [_]u32{ 0xff112233, 0xff112233, 0xff112233, 0xff445566, 0xff445566, 0xff445566 };
    const bottom = [_]u32{ 0xff778899, 0xff778899, 0xff778899, 0xffaabbcc, 0xffaabbcc, 0xffaabbcc };
    try std.testing.expectEqualSlices(u32, &top, destination[0..6]);
    try std.testing.expectEqualSlices(u32, &top, destination[8..14]);
    try std.testing.expectEqualSlices(u32, &bottom, destination[16..22]);
    try std.testing.expectEqualSlices(u32, &bottom, destination[24..30]);
    try std.testing.expectEqual(@as(u32, 0xdeadbeef), destination[6]);
    try std.testing.expectEqual(@as(u32, 0xdeadbeef), destination[32]);
    try std.testing.expect(!subject.stageIntegerCoreFrame(destination[0..15], frame, 8, 6, 4));
    try std.testing.expect(!subject.stageIntegerCoreFrame(&destination, frame, 8, 5, 4));
}

test "integer staging vector branches and tails preserve exact pixels and padding" {
    const pixels = [_]u32{ 0x00112233, 0x00445566, 0x00778899, 0x00abcdef, 0x00fedcba };
    const rgb = [_]u16{ 0xf800, 0x07e0, 0x001f, 0xffff, 0 };
    const expected_rgb = [_]u32{ 0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff, 0xff000000 };
    for (1..7) |factor| {
        for ([_]bool{ false, true }) |is_rgb| {
            const frame = SoftwareFrame{ .bytes = if (is_rgb) @ptrCast(&rgb) else @ptrCast(&pixels), .width = 5, .height = 1, .pitch = if (is_rgb) 10 else 20, .bytes_per_pixel = if (is_rgb) 2 else 4, .format = if (is_rgb) .rgb565 else .xrgb8888 };
            var destination = [_]u32{0xdeadbeef} ** 96;
            const width: u32 = @intCast(5 * factor);
            try std.testing.expect(subject.stageIntegerCoreFrame(&destination, frame, 32, width, 2));
            for (0..2) |y| {
                for (0..width) |x| try std.testing.expectEqual(if (is_rgb) expected_rgb[x / factor] else pixels[x / factor] | 0xff000000, destination[y * 32 + x]);
                for (width..32) |x| try std.testing.expectEqual(@as(u32, 0xdeadbeef), destination[y * 32 + x]);
            }
            try std.testing.expectEqual(@as(u32, 0xdeadbeef), destination[64]);
        }
    }
}
