//! Exercises chrome behavior and regression cases.

const subject = @import("chrome.zig");
const Layout = subject.TestAccess.Layout;
const blur = subject.TestAccess.blur;
const headerBandHeight = subject.TestAccess.headerBandHeight;
const std = @import("std");
const tintOverlayRect = subject.TestAccess.tintOverlayRect;
const z2d = subject.TestAccess.z2d;
const Ctx = @import("input_dispatch").Ctx;
const osd = @import("osd");

test "software header tint remains visible throughout strip animations" {
    try expectHeaderTint(false);
}

test "layered header tint remains visible throughout strip animations" {
    try expectHeaderTint(true);
}

fn expectHeaderTint(layered: bool) !void {
    osd.resetAnimState();
    defer osd.resetAnimState();
    const layout = Layout.init(752, 560, null, 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    var ctx: Ctx = undefined;
    ctx.theme = .{ .background = 0xff808080 };
    const header_index = @as(usize, layout.origin_y) * layout.screen_width + layout.origin_x;
    const footer_index = @as(usize, layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height)) * layout.screen_width + layout.origin_x;

    for ([_]osd.OsdType{ .volume, .brightness, .warning }) |kind| {
        osd.get().active_osd = kind;
        for ([_]osd.OsdAnimState{ .appearing, .visible, .dismissing }) |phase| {
            osd.get().anim_state = phase;
            if (layered) {
                @memset(pixels, 0);
                subject.drawTintOverlay(&ctx, pixels, layout, 0, 0);
                try std.testing.expectEqual(@as(u32, 0xcc666666), pixels[header_index]);
                try std.testing.expectEqual(@as(u32, 0xcc666666), pixels[footer_index]);
            } else {
                @memset(surface.image_surface_argb.buf, .{ .a = 255, .r = 0, .g = 0, .b = 0 });
                subject.drawTints(&ctx, &surface, layout, 0, 0);
                try std.testing.expectEqual(@as(u8, 102), surface.image_surface_argb.buf[header_index].r);
                try std.testing.expectEqual(@as(u8, 102), surface.image_surface_argb.buf[footer_index].r);
            }
        }
    }
}

test "chrome bands and battery anchor preserve Flip and fit 1024x768 layout" {
    const flip = Layout.init(752, 560, null, 2);
    const large = Layout.init(1024, 768, null, 3);
    try std.testing.expectEqual(@as(u32, 50), headerBandHeight(flip));
    try std.testing.expectEqual(@as(u32, 504), flip.origin_y + flip.px(flip.viewport_height - Layout.footer_height));
    try std.testing.expectEqual(@as(u32, 75), headerBandHeight(large));
    try std.testing.expectEqual(@as(u32, 684), large.origin_y + large.px(large.viewport_height - Layout.footer_height));
    try std.testing.expectEqual(@as(u32, 1023), large.origin_x + large.px(large.viewport_width));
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

test "tint bands slide with header and footer transition offsets" {
    try expectSlidingBands(false);
    try expectSlidingBands(true);
}

fn expectSlidingBands(layered: bool) !void {
    const layout = Layout.init(752, 560, null, 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    var ctx: Ctx = undefined;
    ctx.theme = .{ .background = 0xff808080 };
    const band = headerBandHeight(layout);
    const footer_start = layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height);
    const at = struct {
        fn index(l: Layout, y: u32) usize {
            return @as(usize, y) * l.screen_width + l.origin_x;
        }
    }.index;

    if (layered) @memset(pixels, 0) else @memset(surface.image_surface_argb.buf, .{ .a = 255, .r = 0, .g = 0, .b = 0 });
    if (layered) subject.drawTintOverlay(&ctx, pixels, layout, -10.0, 20.0) else subject.drawTints(&ctx, &surface, layout, -10.0, 20.0);
    try std.testing.expect(isTinted(pixels, at(layout, layout.origin_y + band - 11), layered));
    try std.testing.expect(!isTinted(pixels, at(layout, layout.origin_y + band - 10), layered));
    try std.testing.expect(!isTinted(pixels, at(layout, footer_start + 19), layered));
    try std.testing.expect(isTinted(pixels, at(layout, footer_start + 20), layered));

    if (layered) @memset(pixels, 0) else @memset(surface.image_surface_argb.buf, .{ .a = 255, .r = 0, .g = 0, .b = 0 });
    const away: f64 = @floatFromInt(@max(band, layout.px(Layout.footer_height)));
    if (layered) subject.drawTintOverlay(&ctx, pixels, layout, -away, away) else subject.drawTints(&ctx, &surface, layout, -away, away);
    try std.testing.expect(!isTinted(pixels, at(layout, layout.origin_y), layered));
    try std.testing.expect(!isTinted(pixels, at(layout, layout.origin_y + layout.px(layout.viewport_height) - 1), layered));
}

fn isTinted(pixels: []const u32, index: usize, layered: bool) bool {
    return if (layered) pixels[index] != 0 else pixels[index] != 0xff000000;
}

test "battery status icons draw while the header slides off screen" {
    const layout = Layout.init(752, 560, null, 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    var zctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer zctx.deinit();
    const band: f64 = @floatFromInt(headerBandHeight(layout));
    var offset: f64 = 0.0;
    while (offset <= band) : (offset += 1.0) {
        try subject.drawBattery(&zctx, 0xffffffff, true, -offset, layout);
    }
}
