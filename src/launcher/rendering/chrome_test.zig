//! Exercises chrome behavior and regression cases.

const subject = @import("chrome.zig");
const Layout = subject.TestAccess.Layout;
const blur = subject.TestAccess.blur;
const headerBandHeight = subject.TestAccess.headerBandHeight;
const std = @import("std");
const tintOverlayRect = subject.TestAccess.tintOverlayRect;
const z2d = subject.TestAccess.z2d;

test "chrome bands and battery anchor preserve Flip and fit Brick" {
    const flip = Layout.init(752, 560, null, 2);
    const brick = Layout.init(1024, 768, null, 3);
    try std.testing.expectEqual(@as(u32, 50), headerBandHeight(flip));
    try std.testing.expectEqual(@as(u32, 504), flip.origin_y + flip.px(flip.viewport_height - Layout.footer_height));
    try std.testing.expectEqual(@as(u32, 75), headerBandHeight(brick));
    try std.testing.expectEqual(@as(u32, 684), brick.origin_y + brick.px(brick.viewport_height - Layout.footer_height));
    try std.testing.expectEqual(@as(u32, 1023), brick.origin_x + brick.px(brick.viewport_width));
}

test "chrome tint stays within a centered nondivisible viewport" {
    const layout = Layout.init(1025, 769, null, 3);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, layout.screen_width) * layout.screen_height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0);
    const tint = z2d.pixel.ARGB{ .b = 10, .g = 20, .r = 30, .a = blur.TINT_OPACITY };
    tintOverlayRect(pixels, layout, layout.origin_y, layout.origin_y + headerBandHeight(layout), tint);
    tintOverlayRect(pixels, layout, layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height), layout.origin_y + layout.px(layout.viewport_height), tint);
    for (0..layout.screen_height) |y| {
        try std.testing.expectEqual(@as(u32, 0), pixels[y * layout.screen_width]);
        try std.testing.expectEqual(@as(u32, 0), pixels[y * layout.screen_width + layout.screen_width - 1]);
    }
    for (0..layout.screen_width) |x| try std.testing.expectEqual(@as(u32, 0), pixels[(layout.screen_height - 1) * layout.screen_width + x]);
    try std.testing.expect(pixels[layout.origin_x] != 0);
}
