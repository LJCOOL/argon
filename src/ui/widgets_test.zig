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
