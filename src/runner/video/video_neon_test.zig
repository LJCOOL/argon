//! Exercises video neon behavior and regression cases.

const subject = @import("video_neon.zig");
const SoftwareFrame = subject.TestAccess.SoftwareFrame;
const c_neon = subject.TestAccess.c_neon;
const copyStagedArgbFrameToTightPage = subject.copyStagedArgbFrameToTightPage;
const device = subject.TestAccess.device;
const libretro = subject.TestAccess.libretro;
const stageNeonCoreFrame = subject.stageNeonCoreFrame;
const std = @import("std");
const blur_reference = @import("video_filter.zig");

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

test "NEON XRGB staging scales into the reversed panel viewport" {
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

test "optimized CRT staging preserves sampling and beam output across formats and filters" {
    const filter_ops = @import("video_filter.zig");
    const display_effect = @import("display_effect");
    const rgb = [_]u16{ 0xf800, 0x001f, 0x07e0, 0xffff, 0x001f, 0xffff, 0xf800, 0x07e0 };
    const argb = [_]u32{ 0x00ff0000, 0x000000ff, 0x0000ff00, 0xffffffff, 0x000000ff, 0x00ffffff, 0x00ff0000, 0x0000ff00 };
    const stride = device.config.screen_width + 2;
    const output = try std.testing.allocator.alloc(u32, stride * device.config.screen_height);
    defer std.testing.allocator.free(output);
    var columns: [7]u32 = undefined;
    var rows: [5]u32 = undefined;
    for ([_]bool{ false, true }) |is_rgb| {
        const frame = SoftwareFrame{ .bytes = if (is_rgb) @ptrCast(&rgb) else @ptrCast(&argb), .width = 3, .height = 2, .pitch = if (is_rgb) 8 else 16, .bytes_per_pixel = if (is_rgb) 2 else 4, .format = if (is_rgb) .rgb565 else .xrgb8888 };
        for ([_]u32{ 1, 2, 3, 7 }) |width| {
            for ([_]u32{ 1, 2, 5 }) |height| {
                try std.testing.expect(subject.fillNeonFallbackLuts(&columns, &rows, 3, 2, width, height));
                for ([_]bool{ false, true }) |beam| {
                    try std.testing.expect(stageNeonCoreFrame(output, .{
                        .frame = frame,
                        .format = if (is_rgb) libretro.RETRO_PIXEL_FORMAT_RGB565 else libretro.RETRO_PIXEL_FORMAT_XRGB8888,
                        .destination_stride = stride,
                        .draw_w = width,
                        .draw_h = height,
                        .x_offset = 1,
                        .y_offset = 2,
                        .col_lut_rev = &columns,
                        .row_lut = &rows,
                        .filter = .nearest,
                        .crt = true,
                        .beam = beam,
                    }));
                    var prefiltered_pixels: [6]u32 = undefined;
                    const prefiltered = filter_ops.prefilterCrtFrame(&prefiltered_pixels, frame).?;
                    var reference: filter_ops.Plan = .{};
                    try std.testing.expect(reference.prepare(3, 2, width, height, .nearest));
                    for (0..height) |y| for (0..width) |x| {
                        const sampled = reference.sample(prefiltered, @intCast(x), @intCast(y));
                        const coverage = if (beam) display_effect.crtBeamCoverage(2, height, @intCast(y)) else 0;
                        const expected = display_effect.attenuatePixelCoverage(sampled, coverage);
                        const index = (device.config.screen_height - 3 - y) * stride + stride - 2 - x;
                        try std.testing.expectEqual(expected, output[index]);
                    };
                    try std.testing.expectEqual(@as(u32, 0xff000000), output[0]);
                    try std.testing.expectEqual(@as(u32, 0xff000000), output[output.len - 1]);
                }
            }
        }
    }
}

test "nearest crt staging dims rows by beam coverage" {
    const display_effect = @import("display_effect");
    const argb = [_]u32{ 0x00ff8040, 0x00204080 };
    const frame = SoftwareFrame{ .bytes = @ptrCast(&argb), .width = 1, .height = 2, .pitch = 4, .bytes_per_pixel = 4, .format = .xrgb8888 };
    const video_requests = @import("video_requests.zig");
    const stride = device.config.screen_width;
    const columns = [_]u32{0};
    const rows = [_]u32{ 0, 0, 1, 1 };
    inline for (@typeInfo(device.PanelOrientation).@"enum".fields) |field| {
        const orientation: device.PanelOrientation = @enumFromInt(field.value);
        const destination = try std.testing.allocator.alloc(u32, stride * device.config.screen_height);
        defer std.testing.allocator.free(destination);
        @memset(destination, 0xff000000);
        const input = video_requests.FrameInput{ .frame = frame, .back = 0, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .draw_w = 1, .draw_h = 4, .safe_w = 1, .safe_h = 4, .x_offset = 0, .y_offset = 0, .filter = .nearest, .col_lut_rev = &columns, .row_lut = &rows };
        const Stage = struct {
            fn stage(buffer: []u32, core: subject.NeonCoreInput) bool {
                return subject.stageNeonCoreFrameFor(orientation, buffer, core);
            }
        };
        const staged = device.frame_request.StagedImage{ .width = stride, .height = device.config.screen_height, .stride_bytes = stride * 4 };
        try std.testing.expect(video_requests.stageCoreFrame(destination, input, true, staged, Stage.stage));
        const plain = try std.testing.allocator.alloc(u32, stride * device.config.screen_height);
        defer std.testing.allocator.free(plain);
        @memset(plain, 0xff000000);
        try std.testing.expect(video_requests.stageCoreFrame(plain, input, false, staged, Stage.stage));
        const physical = device.panel_order.rect(orientation, .{ .x = 0, .y = 0, .width = 1, .height = 4 }, stride, device.config.screen_height);
        for (0..4) |y| {
            const index = (physical.y + device.panel_order.index(orientation, y, 4)) * stride + physical.x;
            const expected = display_effect.attenuatePixelCoverage(plain[index], display_effect.crtBeamCoverage(2, 4, @intCast(y)));
            try std.testing.expectEqual(expected, destination[index]);
        }
    }
}

test "NEON beam scaling matches exact channel attenuation including scalar tails" {
    const display_effect = @import("display_effect");
    var source: [257]u32 = undefined;
    var columns: [257]u32 = undefined;
    for (&source, 0..) |*color, x| {
        const channel: u32 = @intCast(x & 255);
        color.* = channel | ((255 - channel) << 8) | (((channel * 73) & 255) << 16);
    }
    for (&columns, 0..) |*column, x| column.* = @intCast(256 - x);
    const rows = [_]u32{0};
    var output: [259]u32 = undefined;
    for (0..256) |coverage| {
        const beam = [_]u8{@intCast(coverage)};
        c_neon.scale_neon_xrgb8888_beam_to_bgra32(&source, 257, &output, 259, 1, 257, 1, &columns, &rows, 1, 0, &beam);
        try std.testing.expectEqual(@as(u32, 0xff000000), output[0]);
        try std.testing.expectEqual(@as(u32, 0xff000000), output[258]);
        for (columns, 0..) |x, i| {
            try std.testing.expectEqual(display_effect.attenuatePixelCoverage(source[x], @intCast(coverage)), output[i + 1]);
        }
    }
}

test "non-nearest staging ignores the crt flag" {
    const argb = [_]u32{ 0x00ff0000, 0x000000ff, 0x0000ff00, 0xffffffff, 0x000000ff, 0x00ffffff, 0x00ff0000, 0x0000ff00 };
    const frame = SoftwareFrame{ .bytes = @ptrCast(&argb), .width = 2, .height = 2, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
    const video_requests = @import("video_requests.zig");
    var plain = [_]u32{0} ** 16;
    var crt = [_]u32{0} ** 16;
    const staged = device.frame_request.StagedImage{ .width = 4, .height = 4, .stride_bytes = 16 };
    for ([_]bool{ false, true }) |use_crt| {
        const input = video_requests.FrameInput{ .frame = frame, .back = 0, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .draw_w = 4, .draw_h = 4, .safe_w = 4, .safe_h = 4, .x_offset = 0, .y_offset = 0, .filter = .bilinear };
        try std.testing.expect(video_requests.stageCoreFrame(if (use_crt) &crt else &plain, input, use_crt, staged, stageNeonCoreFrame));
    }
    try std.testing.expectEqualSlices(u32, &plain, &crt);
}

test "NEON fallback lookups and staging follow each orientation" {
    inline for (@typeInfo(device.PanelOrientation).@"enum".fields) |field| {
        const orientation: device.PanelOrientation = @enumFromInt(field.value);
        var cols: [4]u32 = undefined;
        var rows: [1]u32 = undefined;
        try std.testing.expect(subject.fillNeonFallbackLutsFor(orientation, &cols, &rows, 4, 1, 4, 1));
        const expected_cols = switch (orientation) {
            .rotated_180 => [_]u32{ 3, 2, 1, 0 },
            .upright => [_]u32{ 0, 1, 2, 3 },
        };
        try std.testing.expectEqualSlices(u32, &expected_cols, &cols);

        var source: [8]u8 align(@alignOf(u16)) = .{
            0x00, 0xf8, 0xe0, 0x07,
            0x1f, 0x00, 0xff, 0xff,
        };
        const frame = SoftwareFrame{ .bytes = &source, .width = 2, .height = 2, .pitch = 4, .bytes_per_pixel = 2, .format = .rgb565 };
        const col_lut = [_]u32{ 0, 1 };
        const row_lut = [_]u32{ 0, 1 };
        const stride = device.config.screen_width;
        var destination = [_]u32{0xff000000} ** (stride * device.config.screen_height);
        try std.testing.expect(subject.stageNeonCoreFrameFor(orientation, destination[0..], .{
            .frame = frame,
            .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
            .destination_stride = stride,
            .draw_w = 2,
            .draw_h = 2,
            .x_offset = 0,
            .y_offset = 0,
            .col_lut_rev = &col_lut,
            .row_lut = &row_lut,
        }));
        const top_left = switch (orientation) {
            .rotated_180 => destination[(device.config.screen_height - 1) * stride + stride - 2],
            .upright => destination[0],
        };
        try std.testing.expectEqual(@as(u32, 0xffff0000), top_left);
    }
}

const osd = @import("osd");

fn stageMatrixCase(
    comptime orientation: device.PanelOrientation,
    allocator: std.mem.Allocator,
    comptime format: u32,
    filter: osd.ScalingFilter,
    crt: bool,
    beam: bool,
) ![]u32 {
    const src_w = 3;
    const src_h = 3;
    const draw_w = 7;
    const draw_h = 7;
    const stride = device.config.screen_width;
    var rgb565: [src_w * src_h]u16 align(4) = undefined;
    var xrgb: [src_w * src_h]u32 = undefined;
    for (0..src_w * src_h) |i| {
        rgb565[i] = @intCast(0x1234 + i * 0x0b3d);
        xrgb[i] = 0x00102030 + @as(u32, @intCast(i)) * 0x00071329;
    }
    const frame = if (format == libretro.RETRO_PIXEL_FORMAT_RGB565) SoftwareFrame{
        .bytes = @ptrCast(&rgb565),
        .width = src_w,
        .height = src_h,
        .pitch = src_w * 2,
        .bytes_per_pixel = 2,
        .format = .rgb565,
    } else SoftwareFrame{
        .bytes = @ptrCast(&xrgb),
        .width = src_w,
        .height = src_h,
        .pitch = src_w * 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    var logical_cols: [draw_w]u32 = undefined;
    var physical_cols: [draw_w]u32 = undefined;
    var rows: [draw_h]u32 = undefined;
    for (0..draw_w) |i| logical_cols[i] = @intCast(i * src_w / draw_w);
    for (0..draw_h) |i| rows[i] = @intCast(i * src_h / draw_h);
    for (0..draw_w) |i| physical_cols[i] = logical_cols[device.panel_order.index(orientation, i, draw_w)];

    const destination = try allocator.alloc(u32, stride * device.config.screen_height);
    @memset(destination, 0xff000000);
    try std.testing.expect(subject.stageNeonCoreFrameFor(orientation, destination, .{
        .frame = frame,
        .format = format,
        .destination_stride = stride,
        .draw_w = draw_w,
        .draw_h = draw_h,
        .x_offset = 5,
        .y_offset = 3,
        .col_lut_rev = &physical_cols,
        .row_lut = &rows,
        .filter = filter,
        .crt = crt,
        .beam = beam,
    }));
    return destination;
}

fn expectOrientationsAgree(
    allocator: std.mem.Allocator,
    comptime format: u32,
    filter: osd.ScalingFilter,
    crt: bool,
    beam: bool,
) !void {
    const stride = device.config.screen_width;
    const height = device.config.screen_height;
    const upright = try stageMatrixCase(.upright, allocator, format, filter, crt, beam);
    defer allocator.free(upright);
    const rotated = try stageMatrixCase(.rotated_180, allocator, format, filter, crt, beam);
    defer allocator.free(rotated);
    var differing: usize = 0;
    for (0..height) |y| {
        for (0..stride) |x| {
            const mapped = device.panel_order.point(.rotated_180, @intCast(x), @intCast(y), stride, height);
            const want = upright[y * stride + x];
            try std.testing.expectEqual(want, rotated[@as(usize, mapped.y) * stride + mapped.x]);
            if (want != 0xff000000) differing += 1;
        }
    }
    try std.testing.expect(differing >= 49);
    var corner_pixels: usize = 0;
    for (0..7) |y| {
        for (0..7) |x| {
            if (upright[(3 + y) * stride + 5 + x] != 0xff000000) corner_pixels += 1;
        }
    }
    try std.testing.expect(corner_pixels >= 40);
}

test "NEON staging places pixels identically in both orientations for every path" {
    const allocator = std.testing.allocator;
    const rgb = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const xrgb = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    try expectOrientationsAgree(allocator, rgb, .nearest, false, false);
    try expectOrientationsAgree(allocator, xrgb, .nearest, false, false);
    try expectOrientationsAgree(allocator, rgb, .nearest, false, true);
    try expectOrientationsAgree(allocator, xrgb, .nearest, false, true);
    try expectOrientationsAgree(allocator, rgb, .nearest, true, true);
    try expectOrientationsAgree(allocator, xrgb, .sharp_bilinear, false, false);
    try expectOrientationsAgree(allocator, xrgb, .sharp_bilinear, true, true);
    try expectOrientationsAgree(allocator, rgb, .sharp_bilinear, true, true);
}

test "upright NEON staging writes top-down at the requested offsets" {
    const allocator = std.testing.allocator;
    const stride = device.config.screen_width;
    inline for (.{ libretro.RETRO_PIXEL_FORMAT_RGB565, libretro.RETRO_PIXEL_FORMAT_XRGB8888 }) |format| {
        const upright = try stageMatrixCase(.upright, allocator, format, .nearest, false, false);
        defer allocator.free(upright);
        try std.testing.expectEqual(@as(u32, 0xff000000), upright[2 * stride + 5]);
        try std.testing.expect(upright[3 * stride + 5] != 0xff000000);
        try std.testing.expect(upright[9 * stride + 11] != 0xff000000);
        try std.testing.expectEqual(@as(u32, 0xff000000), upright[10 * stride + 11]);
        try std.testing.expectEqual(@as(u32, 0xff000000), upright[3 * stride + 4]);
        try std.testing.expectEqual(@as(u32, 0xff000000), upright[3 * stride + 12]);
        // The first source pixel covers the first three draw rows and columns.
        try std.testing.expectEqual(upright[3 * stride + 5], upright[5 * stride + 7]);
        try std.testing.expect(upright[3 * stride + 5] != upright[8 * stride + 5]);
    }
}

test "NEON nearest staging writes black borders without prior clear" {
    const allocator = std.testing.allocator;
    const stride = device.config.screen_width + 8;
    const height = device.config.screen_height;
    var rgb565 = [_]u16{ 0x1234, 0xabcd, 0x0f0f, 0xf0f0 };
    var xrgb = [_]u32{ 0x00123456, 0x00abcdef, 0x000f0f0f, 0x00f0f0f0 };
    const destination = try allocator.alloc(u32, stride * height);
    defer allocator.free(destination);
    const draw_w = device.config.screen_width - 6;
    const draw_h = height - 6;
    var cols: [device.config.screen_width]u32 = undefined;
    var rows: [device.config.screen_height]u32 = undefined;
    for (&cols, 0..) |*col, i| col.* = @intCast(i * 2 / draw_w);
    for (&rows, 0..) |*row, i| row.* = @intCast(i * 2 / draw_h);
    inline for (.{ device.PanelOrientation.upright, device.PanelOrientation.rotated_180 }) |orientation| {
        inline for (.{ libretro.RETRO_PIXEL_FORMAT_RGB565, libretro.RETRO_PIXEL_FORMAT_XRGB8888 }) |format| {
            const frame = if (format == libretro.RETRO_PIXEL_FORMAT_RGB565)
                SoftwareFrame{ .bytes = @ptrCast(&rgb565), .width = 2, .height = 2, .pitch = 4, .bytes_per_pixel = 2, .format = .rgb565 }
            else
                SoftwareFrame{ .bytes = @ptrCast(&xrgb), .width = 2, .height = 2, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
            @memset(destination, 0xa5a5a5a5);
            try std.testing.expect(subject.stageNeonCoreFrameFor(orientation, destination, .{
                .frame = frame,
                .format = format,
                .destination_stride = stride,
                .draw_w = draw_w,
                .draw_h = draw_h,
                .x_offset = 3,
                .y_offset = 3,
                .col_lut_rev = cols[0..draw_w],
                .row_lut = rows[0..draw_h],
            }));
            const physical = device.panel_order.rect(orientation, .{ .x = 3, .y = 3, .width = draw_w, .height = draw_h }, stride, height);
            for (0..height) |y| {
                for (0..stride) |x| {
                    const inside = x >= physical.x and x < physical.x + physical.width and y >= physical.y and y < physical.y + physical.height;
                    const pixel = destination[y * stride + x];
                    if (inside) try std.testing.expect(pixel != 0xa5a5a5a5) else try std.testing.expectEqual(@as(u32, 0xff000000), pixel);
                }
            }
        }
    }
}

test "NEON scaler keeps duplicate rows exact under varying coverage" {
    const display_effect = @import("display_effect");
    const fb_w = 12;
    const fb_h = 10;
    const source = [_]u32{
        0x00102030, 0x00405060, 0x00708090, 0x00a0b0c0,
        0x00d0e0f0, 0x00123456, 0x00654321, 0x00abcdef,
        0x00fedcba, 0x00111111, 0x00777777, 0x00eeeeee,
    };
    const cols = [_]u32{ 3, 3, 2, 2, 1, 1, 0, 0 };
    const rows = [_]u32{ 0, 0, 0, 1, 1, 2, 2, 2, 2 };
    const beam = [_]u8{ 0, 0, 90, 90, 90, 0, 0, 30, 30 };
    inline for (.{ true, false }) |reversed| {
        var output = [_]u32{0xa5a5a5a5} ** (fb_w * fb_h);
        (if (reversed) &c_neon.scale_neon_xrgb8888_beam_to_bgra32 else &c_neon.scale_neon_xrgb8888_beam_to_bgra32_upright)(
            &source,
            4,
            &output,
            fb_w,
            fb_h,
            cols.len,
            rows.len,
            &cols,
            &rows,
            2,
            0,
            &beam,
        );
        for (rows, 0..) |source_row, y| {
            const physical_y = if (reversed) fb_h - 1 - y else y;
            for (cols, 0..) |source_col, x| {
                const want = display_effect.attenuatePixelCoverage(source[source_row * 4 + source_col], beam[y]);
                try std.testing.expectEqual(want, output[physical_y * fb_w + 2 + x]);
            }
        }
    }
}

test "NEON RGB565 beam scaling matches exact channel attenuation" {
    const display_effect = @import("display_effect");
    var source: [257]u16 = undefined;
    var columns: [257]u32 = undefined;
    for (&source, 0..) |*color, x| color.* = @truncate(x *% 0x9e37 +% 0x1234);
    for (&columns, 0..) |*column, x| column.* = @intCast(256 - x);
    const rows = [_]u32{0};
    var output: [259]u32 = undefined;
    for (0..256) |coverage| {
        const beam = [_]u8{@intCast(coverage)};
        inline for (.{ true, false }) |reversed| {
            (if (reversed) &c_neon.scale_neon_rgb565_to_bgra32 else &c_neon.scale_neon_rgb565_to_bgra32_upright)(
                &source,
                257,
                &output,
                259,
                1,
                257,
                1,
                &columns,
                &rows,
                1,
                0,
                c_neon.SCALE_EFFECT_OFF,
                &beam,
            );
            try std.testing.expectEqual(@as(u32, 0xff000000), output[0]);
            try std.testing.expectEqual(@as(u32, 0xff000000), output[258]);
            for (columns, 0..) |x, i| {
                const pixel: u32 = source[x];
                const r5 = (pixel >> 11) & 31;
                const g6 = (pixel >> 5) & 63;
                const b5 = pixel & 31;
                const argb = 0xff000000 | (((r5 << 3) | (r5 >> 2)) << 16) | (((g6 << 2) | (g6 >> 4)) << 8) | (b5 << 3) | (b5 >> 2);
                try std.testing.expectEqual(display_effect.attenuatePixelCoverage(argb, @intCast(coverage)), output[i + 1]);
            }
        }
    }
}

test "integer column detection rejects non-uniform lookups" {
    const source = [_]u32{ 0x00112233, 0x00445566, 0x00778899, 0x00aabbcc, 0x00ddeeff };
    const lookups = [_][]const u32{
        &.{ 0, 0, 1, 1, 2, 2, 3, 3, 3 },
        &.{ 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 4, 4 },
        &.{ 4, 4, 3, 3, 2, 2, 1, 1, 0, 0, 0 },
        &.{ 0, 0, 0, 1, 1, 1, 2, 2, 3 },
    };
    const rows = [_]u32{0};
    for (lookups) |cols| {
        var output = [_]u32{0xa5a5a5a5} ** 14;
        c_neon.scale_neon_xrgb8888_beam_to_bgra32_upright(&source, 5, &output, 14, 1, @intCast(cols.len), 1, cols.ptr, &rows, 1, 0, null);
        for (cols, 0..) |col, i| try std.testing.expectEqual(source[col] | 0xff000000, output[i + 1]);
    }
}

fn fillNarrowSource(bytes: []u8, seed: u32) void {
    var state = seed;
    for (bytes) |*byte| {
        state = state *% 1664525 +% 1013904223;
        byte.* = @truncate(state >> 24);
    }
}

test "narrow crt stage matches scalar reference" {
    const display_effect = @import("display_effect");
    const widths = [_]u32{ 292, 256, 255, 224 };
    var source_bytes: [292 * 240 * 4]u8 align(4) = undefined;
    var destination: [292 * 560]u32 align(64) = undefined;
    var row_lut: [560]u32 = undefined;
    for (&row_lut, 0..) |*row, y| row.* = @intCast(y * 240 / 560);
    for ([_]bool{ true, false }) |wide| {
        for (widths) |width| {
            fillNarrowSource(&source_bytes, width);
            const frame = SoftwareFrame{
                .bytes = &source_bytes,
                .width = width,
                .height = 240,
                .pitch = width * @as(usize, if (wide) 4 else 2),
                .bytes_per_pixel = if (wide) 4 else 2,
                .format = if (wide) .xrgb8888 else .rgb565,
            };
            @memset(&destination, 0);
            try std.testing.expect(subject.stageCrtNarrowFrame(&destination, frame, width, 560, &row_lut));
            for (0..560) |y| {
                const coverage = display_effect.crtBeamCoverage(240, 560, @intCast(y));
                for (0..width) |x| {
                    const want = display_effect.attenuatePixelCoverage(blur_reference.crtPixel(frame, @intCast(x), row_lut[y]), coverage);
                    try std.testing.expectEqual(want, destination[y * width + x]);
                }
            }
        }
    }
}

test "narrow crt stage kernel matches exact attenuation for every coverage" {
    const display_effect = @import("display_effect");
    var source: [19]u32 = undefined;
    for (&source, 0..) |*pixel, i| pixel.* = @as(u32, @intCast(i)) *% 0x01234567 +% 0x00fedcba;
    source[0] = 0x00ffffff;
    source[1] = 0x00fefdfc;
    const row_lut = [_]u32{0};
    var output: [19]u32 = undefined;
    for (0..256) |coverage| {
        const beam = [_]u8{@intCast(coverage)};
        c_neon.crt_rows_neon_to_bgra32(&source, 19, 19, &output, 19, 1, &row_lut, &beam);
        for (source, output) |pixel, got| {
            try std.testing.expectEqual(display_effect.attenuatePixelCoverage(pixel, @intCast(coverage)), got);
        }
    }
}

test "narrow crt stage leaves zero-coverage rows unattenuated" {
    var source = [_]u32{0xff808080} ** 20;
    const row_lut = [_]u32{0};
    const beam = [_]u8{0};
    var output: [20]u32 = undefined;
    c_neon.crt_rows_neon_to_bgra32(&source, 20, 20, &output, 20, 1, &row_lut, &beam);
    try std.testing.expectEqualSlices(u32, &source, &output);
}

test "narrow crt stage rejects short destination" {
    var source_bytes: [16 * 4 * 4]u8 align(4) = undefined;
    fillNarrowSource(&source_bytes, 1);
    const frame = SoftwareFrame{ .bytes = &source_bytes, .width = 16, .height = 4, .pitch = 64, .bytes_per_pixel = 4, .format = .xrgb8888 };
    const row_lut = [_]u32{ 0, 1, 2, 3, 3, 3, 3, 3 };
    var destination: [16 * 8]u32 align(64) = undefined;
    try std.testing.expect(!subject.stageCrtNarrowFrame(destination[0 .. 16 * 8 - 1], frame, 16, 8, &row_lut));
    try std.testing.expect(!subject.stageCrtNarrowFrame(&destination, frame, 16, 0, &row_lut));
    try std.testing.expect(subject.stageCrtNarrowFrame(&destination, frame, 16, 8, &row_lut));
}

test "narrow crt stage handles frames too large for the blur buffer" {
    const display_effect = @import("display_effect");
    const width = device.config.screen_width + 1;
    const height = device.config.screen_height;
    const bytes = try std.testing.allocator.alignedAlloc(u8, .@"4", width * height * 4);
    defer std.testing.allocator.free(bytes);
    fillNarrowSource(bytes, 7);
    const row_lut = [_]u32{ 0, 1, 2, 3 };
    var destination: [width * 4]u32 align(64) = undefined;
    const narrow = SoftwareFrame{ .bytes = bytes.ptr, .width = width, .height = height, .pitch = width * 2, .bytes_per_pixel = 2, .format = .rgb565 };
    try std.testing.expect(!subject.stageCrtNarrowFrame(&destination, narrow, width, 4, &row_lut));
    const wide = SoftwareFrame{ .bytes = bytes.ptr, .width = width, .height = height, .pitch = width * 4, .bytes_per_pixel = 4, .format = .xrgb8888 };
    try std.testing.expect(subject.stageCrtNarrowFrame(&destination, wide, width, 4, &row_lut));
    const source: [*]const u32 = @ptrCast(@alignCast(bytes.ptr));
    for (0..4) |y| {
        const coverage = display_effect.crtBeamCoverage(height, 4, @intCast(y));
        for (0..width) |x| {
            const want = display_effect.attenuatePixelCoverage(source[row_lut[y] * width + x], coverage);
            try std.testing.expectEqual(want, destination[y * width + x]);
        }
    }
}

test "hardware staging accepts cropped frames only when lookups scale them" {
    const video_requests = @import("video_requests.zig");
    try std.testing.expect(video_requests.hardwareHonorsCrop(0, 8, .nearest, false));
    try std.testing.expect(video_requests.hardwareHonorsCrop(0, 8, .nearest, true));
    try std.testing.expect(video_requests.hardwareHonorsCrop(4, 0, .nearest, false));
    try std.testing.expect(!video_requests.hardwareHonorsCrop(4, 0, .nearest, true));
    try std.testing.expect(!video_requests.hardwareHonorsCrop(0, 8, .bilinear, false));
    try std.testing.expect(video_requests.hardwareHonorsCrop(0, 0, .bilinear, true));
}

test "a presenter that scales sharply takes Nearest frames at native size" {
    const video_requests = @import("video_requests.zig");
    try std.testing.expectEqual(.bilinear, video_requests.hardwareFilter(.nearest, false, true));
    try std.testing.expectEqual(.nearest, video_requests.hardwareFilter(.nearest, false, false));
    // CRT staging needs Nearest's row lookups.
    try std.testing.expectEqual(.nearest, video_requests.hardwareFilter(.nearest, true, true));
    try std.testing.expectEqual(.sharp_bilinear, video_requests.hardwareFilter(.sharp_bilinear, false, true));
    try std.testing.expectEqual(.bilinear, video_requests.hardwareFilter(.bilinear, false, false));
}
