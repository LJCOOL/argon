//! Exercises charging render behavior and regression cases.

const subject = @import("charging_render.zig");
const Layout = subject.TestAccess.Layout;
const atlas = subject.TestAccess.atlas;
const drawFrame = subject.drawFrame;
const std = @import("std");
const z2d = subject.TestAccess.z2d;

fn logicalPixel(pixels: []const z2d.pixel.ARGB, width: u32, height: u32, x: u32, y: u32) z2d.pixel.ARGB {
    const pos = atlas.sourcePixelPosition(.software, width, height, @intCast(x), @intCast(y));
    return pixels[@as(usize, @intCast(pos.y)) * width + @as(usize, @intCast(pos.x))];
}

test "Flip frame draws battery bolt and percentage at original anchor" {
    const layout = Layout.init(752, 560, null, 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    @memset(surface.image_surface_argb.buf, @bitCast(@as(u32, 0xff000000)));
    try drawFrame(std.testing.allocator, std.testing.io, &surface, layout, 50, false, 0xff000000, 0xffffffff, 0xffffffff);
    const pixels = surface.image_surface_argb.buf;
    const bg: z2d.pixel.ARGB = @bitCast(@as(u32, 0xff000000));
    try std.testing.expect(!std.meta.eql(bg, logicalPixel(pixels, 752, 560, 350, 255)));
    try std.testing.expect(!std.meta.eql(bg, logicalPixel(pixels, 752, 560, 312, 256)));
    var glyph_count: usize = 0;
    var glyph_min_x: usize = 752;
    for (352..430) |x| for (290..340) |y| {
        if (!std.meta.eql(bg, logicalPixel(pixels, 752, 560, @intCast(x), @intCast(y)))) {
            glyph_count += 1;
            glyph_min_x = @min(glyph_min_x, x);
        }
    };
    try std.testing.expect(glyph_count > 30);
    try std.testing.expect(glyph_min_x >= 352 and glyph_min_x <= 356);
}

test "percentage glyphs use the theme accent" {
    const layout = Layout.init(752, 560, null, 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    const accent: u32 = 0xff00ff00;
    try drawFrame(std.testing.allocator, std.testing.io, &surface, layout, 50, false, 0xff000000, 0xffffffff, accent);
    var coloured_pixels: usize = 0;
    for (352..430) |x| for (290..340) |y| {
        const pixel = logicalPixel(surface.image_surface_argb.buf, 752, 560, @intCast(x), @intCast(y));
        if (pixel.g > 0) {
            try std.testing.expectEqual(@as(u8, 0), pixel.r);
            try std.testing.expectEqual(@as(u8, 0), pixel.b);
            coloured_pixels += 1;
        }
    };
    try std.testing.expect(coloured_pixels > 30);
}

test "Brick frame draws native 3x content inside viewport" {
    const layout = Layout.init(1024, 768, null, 3);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 1024, 768);
    defer surface.deinit(std.testing.allocator);
    @memset(surface.image_surface_argb.buf, @bitCast(@as(u32, 0xff000000)));
    try drawFrame(std.testing.allocator, std.testing.io, &surface, layout, 50, true, 0xff000000, 0xffffffff, 0xffffffff);
    const pixels = surface.image_surface_argb.buf;
    const bg: z2d.pixel.ARGB = @bitCast(@as(u32, 0xff000000));
    try std.testing.expect(!std.meta.eql(bg, logicalPixel(pixels, 1024, 768, 475, 350)));
    try std.testing.expect(!std.meta.eql(bg, logicalPixel(pixels, 1024, 768, 416, 348)));
    var glyph_count: usize = 0;
    var glyph_min_x: usize = 1024;
    for (475..590) |x| for (410..475) |y| {
        if (!std.meta.eql(bg, logicalPixel(pixels, 1024, 768, @intCast(x), @intCast(y)))) {
            glyph_count += 1;
            glyph_min_x = @min(glyph_min_x, x);
        }
    };
    try std.testing.expect(glyph_count > 50);
    try std.testing.expect(glyph_min_x >= 475 and glyph_min_x <= 482);
    try std.testing.expect(std.meta.eql(bg, logicalPixel(pixels, 1024, 768, 1023, 767)));
}
