//! Exercises integer prescale selection and virtual bilinear sampling.

const std = @import("std");
const filter = @import("video_filter.zig");

test "sharp bilinear chooses independent integer factors within staging and viewport bounds" {
    const result = filter.prescaleGeometry(320, 240, 746, 560).?;
    try std.testing.expectEqual(@as(u32, 640), result.width);
    try std.testing.expectEqual(@as(u32, 480), result.height);
    const stretched = filter.prescaleGeometry(240, 160, 752, 560).?;
    try std.testing.expectEqual(@as(u32, 720), stretched.width);
    try std.testing.expectEqual(@as(u32, 480), stretched.height);
    const asymmetric = filter.prescaleGeometry(256, 224, 752, 448).?;
    try std.testing.expectEqual(@as(u32, 512), asymmetric.width);
    try std.testing.expectEqual(@as(u32, 448), asymmetric.height);
    const native = filter.prescaleGeometry(640, 480, 752, 560).?;
    try std.testing.expectEqual(@as(u32, 640), native.width);
    try std.testing.expect(filter.prescaleGeometry(0, 240, 746, 560) == null);
    try std.testing.expect(filter.prescaleGeometry(768, 240, 746, 560) == null);
}

test "sharp bilinear samples a virtual integer enlargement before the fractional resize" {
    const pixels = [_]u32{ 0, 0x00ffffff };
    const frame = @import("video_frame.zig").SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var plan: filter.Plan = .{};
    try std.testing.expect(plan.prepare(2, 1, 5, 1, .sharp_bilinear));
    const expected = [_]u32{ 0xff000000, 0xff000000, 0xff808080, 0xffffffff, 0xffffffff };
    for (expected, 0..) |value, x| try std.testing.expectEqual(value, plan.sample(frame, @intCast(x), 0));
}

test "CRT blending preserves flat fields and bright color transitions" {
    const pixels = [_]u32{ 0x00ff0000, 0x000000ff, 0x00202020, 0x00202020 };
    const frame = @import("video_frame.zig").SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 2, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 };
    try std.testing.expectEqual(@as(u32, 0xffef005a), filter.crtPixel(frame, 0, 0));
    try std.testing.expectEqual(@as(u32, 0xff5a00ef), filter.crtPixel(frame, 1, 0));
    try std.testing.expectEqual(@as(u32, 0xff202020), filter.crtPixel(frame, 0, 1));
    var plan: filter.Plan = .{ .crt = true };
    try std.testing.expect(plan.prepare(2, 2, 4, 4, .nearest));
    try std.testing.expectEqual(@as(u32, 0xffef005a), plan.sample(frame, 1, 0));
    try std.testing.expectEqual(@as(u32, 0xff5a00ef), plan.sample(frame, 2, 0));
}

test "CRT source prefilter matches direct sampling across formats and filters" {
    const rgb = [_]u16{ 0xf800, 0x001f, 0x07e0, 0xffff, 0x001f, 0xffff, 0xf800, 0x07e0 };
    const argb = [_]u32{ 0x00ff0000, 0x000000ff, 0x0000ff00, 0xffffffff, 0x000000ff, 0x00ffffff, 0x00ff0000, 0x0000ff00 };
    for ([_]bool{ false, true }) |is_rgb| {
        const frame = @import("video_frame.zig").SoftwareFrame{ .bytes = if (is_rgb) @ptrCast(&rgb) else @ptrCast(&argb), .width = 3, .height = 2, .pitch = if (is_rgb) 8 else 16, .bytes_per_pixel = if (is_rgb) 2 else 4, .format = if (is_rgb) .rgb565 else .xrgb8888 };
        var storage: [6]u32 = undefined;
        const prefiltered = filter.prefilterCrtFrame(&storage, frame).?;
        for ([_]@import("osd").ScalingFilter{ .nearest, .bilinear, .sharp_bilinear }) |selected_filter| {
            for ([_]u32{ 2, 3, 7 }) |width| {
                var original: filter.Plan = .{ .crt = true };
                var optimized: filter.Plan = .{};
                try std.testing.expect(original.prepare(3, 2, width, 5, selected_filter));
                try std.testing.expect(optimized.prepare(3, 2, width, 5, selected_filter));
                for (0..5) |y| for (0..width) |x| {
                    try std.testing.expectEqual(original.sample(frame, @intCast(x), @intCast(y)), optimized.sample(prefiltered, @intCast(x), @intCast(y)));
                };
            }
        }
        try std.testing.expect(filter.prefilterCrtFrame(storage[0..5], frame) == null);
    }
}

test "CRT row filtering preserves edges and rejects invalid row storage" {
    const pixels = [_]u32{ 0x00ff0000, 0x000000ff, 0xdeadbeef, 0x00202020, 0x00202020, 0xdeadbeef };
    const frame = @import("video_frame.zig").SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = 2, .height = 2, .pitch = 12, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var row = [_]u32{0x12345678} ** 3;
    try std.testing.expect(filter.prefilterCrtRow(&row, frame, 0));
    try std.testing.expectEqualSlices(u32, &.{ 0xffef005a, 0xff5a00ef, 0x12345678 }, &row);
    try std.testing.expect(filter.prefilterCrtRow(&row, frame, 1));
    try std.testing.expectEqualSlices(u32, &.{ 0xff202020, 0xff202020, 0x12345678 }, &row);
    try std.testing.expect(!filter.prefilterCrtRow(row[0..1], frame, 0));
    try std.testing.expect(!filter.prefilterCrtRow(&row, frame, 2));
}

test "sliding CRT energy matches independent pixel blending across row widths" {
    var pixels: [17]u32 = undefined;
    for (&pixels, 0..) |*color, i| color.* = @intCast((i * 7654321 + 12345) & 0xffffff);
    for (1..18) |width| {
        const frame = @import("video_frame.zig").SoftwareFrame{ .bytes = @ptrCast(&pixels), .width = @intCast(width), .height = 1, .pitch = 68, .bytes_per_pixel = 4, .format = .xrgb8888 };
        var row: [17]u32 = undefined;
        try std.testing.expect(filter.prefilterCrtRow(&row, frame, 0));
        for (0..width) |x| try std.testing.expectEqual(filter.crtPixel(frame, @intCast(x), 0), row[x]);
    }
}
