//! Exercises widgets behavior and regression cases.

const subject = @import("widgets.zig");
const PlayStationGlyph = subject.PlayStationGlyph;
const drawLauncherHintScaled = subject.drawLauncherHintScaled;
const drawPlayStationGlyph = subject.TestAccess.drawPlayStationGlyph;
const std = @import("std");
const ui = subject.TestAccess.ui;
const z2d = subject.TestAccess.z2d;

test "launcher hint circles rasterize at Flip and 1024x768 layout sizes" {
    for ([_]u8{ 2, 3 }) |ui_scale| {
        var pixels: [128 * 128]z2d.pixel.ARGB = undefined;
        @memset(&pixels, ui.argbFromU32(0xff000000));
        var surface = z2d.Surface{ .image_surface_argb = .{ .buf = &pixels, .width = 128, .height = 128 } };
        var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
        defer ctx.deinit();
        const pixel_words = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&pixels));
        try drawLauncherHintScaled(&ctx, pixel_words, 128, 20, 64, null, null, "", .circle, 14, 0, 0xffffffff, 0xff000000, 0xffffffff, ui_scale);
        var min_x: usize = 128;
        var max_x: usize = 0;
        for (pixels, 0..) |pixel, index| {
            if (!std.meta.eql(pixel, ui.argbFromU32(0xffffffff))) continue;
            const x = index % 128;
            min_x = @min(min_x, x);
            max_x = @max(max_x, x);
        }
        try std.testing.expect(min_x < max_x);
        const expected_width: usize = if (ui_scale == 2) 32 else 48;
        try std.testing.expect(max_x - min_x + 1 >= expected_width - 2);
        try std.testing.expect(max_x - min_x + 1 <= expected_width + 1);
    }
}

test "PlayStation glyph pixels distinguish each vector symbol" {
    const symbols = [_]PlayStationGlyph{ .cross, .circle, .triangle, .square };
    for (symbols) |symbol| {
        var pixels: [48 * 48]z2d.pixel.ARGB = undefined;
        @memset(&pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
        var surface = z2d.Surface{ .image_surface_argb = .{ .buf = &pixels, .width = 48, .height = 48 } };
        var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
        defer ctx.deinit();

        try drawPlayStationGlyph(&ctx, 24.0, 24.0, 1.0, symbol, 0xffffffff);
        var colored: usize = 0;
        for (pixels) |pixel| colored += @intFromBool(pixel.a != 0);
        try std.testing.expect(colored > 20);
        try std.testing.expect((pixels[24 * 48 + 24].a != 0) == (symbol == .cross));
        try std.testing.expect((pixels[16 * 48 + 24].a != 0) == (symbol == .circle or symbol == .triangle or symbol == .square));
        try std.testing.expect((pixels[16 * 48 + 16].a != 0) == (symbol == .square));
    }
}

fn testPixel(pixels: []const z2d.pixel.ARGB, width: usize, x: usize, y: usize) z2d.pixel.ARGB {
    return pixels[y * width + x];
}

test "scroll bar thumb is null when everything fits" {
    try std.testing.expect(subject.scrollBarThumb(0, 100, 0, 5, 5, 4) == null);
    try std.testing.expect(subject.scrollBarThumb(0, 100, 0, 0, 5, 4) == null);
}

test "scroll bar thumb spans the track proportionally" {
    const top = subject.scrollBarThumb(0, 100, 0, 20, 5, 4).?;
    try std.testing.expectEqual(@as(f64, 0), top.y);
    try std.testing.expectEqual(@as(f64, 25), top.height);
    try std.testing.expectEqual(@as(f64, 75), subject.scrollBarThumb(0, 100, 15, 20, 5, 4).?.y);
    try std.testing.expectEqual(@as(f64, 37.5), subject.scrollBarThumb(0, 100, 7.5, 20, 5, 4).?.y);
}

test "scroll bar thumb keeps its minimum height on huge lists" {
    const thumb = subject.scrollBarThumb(0, 100, 995, 1000, 5, 16).?;
    try std.testing.expectEqual(@as(f64, 16), thumb.height);
    try std.testing.expectEqual(@as(f64, 84), thumb.y);
}

test "scroll bar draws accent thumb at the top" {
    var pixels: [16 * 100]z2d.pixel.ARGB = undefined;
    @memset(&pixels, ui.argbFromU32(0xff000000));
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = &pixels, .width = 16, .height = 100 } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();
    try subject.drawScrollBar(&ctx, 4, 0, 8, 100, 0, 20, 5, 4, 0xff222222, 0xffff0000);
    try std.testing.expect(std.meta.eql(testPixel(&pixels, 16, 8, 10), ui.argbFromU32(0xffff0000)));
    try std.testing.expect(!std.meta.eql(testPixel(&pixels, 16, 8, 80), ui.argbFromU32(0xffff0000)));
}

test "page dots are empty for zero or one item" {
    try std.testing.expectEqual(@as(usize, 0), subject.pageDotsLayout(50, 0, 0, 21, 10, 3).count);
    try std.testing.expectEqual(@as(usize, 0), subject.pageDotsLayout(50, 0, 1, 21, 10, 3).count);
}

test "page dots show every item when the list fits" {
    const row = subject.pageDotsLayout(100, 0, 5, 21, 10, 3);
    try std.testing.expectEqual(@as(usize, 5), row.count);
    try std.testing.expectEqual(@as(f64, 100), row.dots[2].cx);
    for (row.dots[0..row.count]) |dot| try std.testing.expectEqual(@as(f64, 3), dot.radius);
    try std.testing.expect(row.dots[0].active);
}

test "page dots window clamps at both ends" {
    const first = subject.pageDotsLayout(200, 0, 100, 21, 10, 4);
    try std.testing.expectEqual(@as(usize, 0), first.start);
    try std.testing.expectEqual(@as(f64, 4), first.dots[0].radius);
    try std.testing.expectEqual(@as(f64, 2), first.dots[20].radius);
    try std.testing.expectEqual(@as(f64, 3), first.dots[19].radius);
    const last = subject.pageDotsLayout(200, 99, 100, 21, 10, 4);
    try std.testing.expectEqual(@as(usize, 79), last.start);
    try std.testing.expectEqual(@as(f64, 2), last.dots[0].radius);
    try std.testing.expectEqual(@as(f64, 4), last.dots[20].radius);
    try std.testing.expect(last.dots[20].active);
}

test "page dots shrink both edges mid-list" {
    const row = subject.pageDotsLayout(200, 50, 100, 21, 10, 4);
    try std.testing.expectEqual(@as(usize, 40), row.start);
    try std.testing.expectEqual(@as(f64, 2), row.dots[0].radius);
    try std.testing.expectEqual(@as(f64, 2), row.dots[20].radius);
    try std.testing.expect(row.dots[10].active);
}

test "highlight interpolates between dot centres" {
    const row = subject.pageDotsLayout(200, 50.5, 100, 21, 10, 4);
    const x = subject.pageDotHighlightX(row, row.start, 50.5);
    const i = 50 - row.start;
    try std.testing.expectEqual((row.dots[i].cx + row.dots[i + 1].cx) / 2.0, x);
}

test "highlight moves steadily while the dot window slides" {
    var previous: f64 = -1;
    var step: usize = 0;
    while (step <= 20) : (step += 1) {
        const position: f32 = 50.0 + @as(f32, @floatFromInt(step)) / 20.0;
        const row = subject.pageDotsLayout(200, position, 200, 21, 10, 4);
        const x = subject.pageDotHighlightX(row, row.start, position);
        try std.testing.expect(x >= previous);
        previous = x;
    }
}
