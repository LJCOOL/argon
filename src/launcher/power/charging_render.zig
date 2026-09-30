//! Renders the charging screen battery and shutdown warning.

const std = @import("std");
const z2d = @import("z2d");
const atlas = @import("atlas");
const Layout = @import("ui_layout");
const charging_layout = @import("charging_layout.zig");

/// Draws battery charge and optional shutdown warning using scaled layout and theme colours; propagates rendering errors.
pub fn drawFrame(allocator: std.mem.Allocator, io: std.Io, sfc: *z2d.Surface, layout: Layout, pct: u8, warning_active: bool, theme_bg: u32, theme_fg: u32) !void {
    const geometry = charging_layout.geometry(layout);
    const scale: f64 = @floatFromInt(layout.scale);
    const ch_body_w = geometry.body_width;
    const ch_body_h = geometry.body_height;
    const ch_body_r = geometry.body_radius;
    const ch_cx = geometry.center_x;
    const ch_body_left = geometry.body_left;
    const ch_body_right = ch_body_left + ch_body_w;
    const ch_icon_top = geometry.body_top;
    const ch_body_bottom = ch_icon_top + ch_body_h;
    const pct_y = geometry.pct_y;
    const ch_bolt_cx = geometry.bolt_x;
    const ch_bolt_top = geometry.bolt_top;
    const ch_bolt_bot = ch_icon_top + 21.0 * scale;
    const ch_bolt_mid = ch_icon_top + 12.0 * scale;

    var ch_ctx = z2d.Context.init(io, allocator, sfc);
    defer ch_ctx.deinit();
    ch_ctx.translate(
        @as(f64, @floatFromInt(layout.screen_width)),
        @as(f64, @floatFromInt(layout.screen_height)),
    );
    ch_ctx.rotate(std.math.pi);

    const ch_bg_argb: z2d.pixel.ARGB = .{
        .b = @truncate(theme_bg),
        .g = @truncate(theme_bg >> 8),
        .r = @truncate(theme_bg >> 16),
        .a = @truncate(theme_bg >> 24),
    };
    @memset(sfc.image_surface_argb.buf, @bitCast(ch_bg_argb));

    const ch_fg_argb: z2d.pixel.ARGB = .{
        .b = @truncate(theme_fg),
        .g = @truncate(theme_fg >> 8),
        .r = @truncate(theme_fg >> 16),
        .a = @truncate(theme_fg >> 24),
    };
    ch_ctx.resetPath();
    ch_ctx.setLineWidth(1.0 * scale);
    ch_ctx.setSourceToPixel(.{ .argb = ch_fg_argb });
    try ch_ctx.moveTo(ch_body_left + ch_body_r, ch_icon_top);
    try ch_ctx.lineTo(ch_body_right - ch_body_r, ch_icon_top);
    try ch_ctx.arc(ch_body_right - ch_body_r, ch_icon_top + ch_body_r, ch_body_r, 3.0 * std.math.pi / 2.0, 0.0);
    try ch_ctx.lineTo(ch_body_right, ch_body_bottom - ch_body_r);
    try ch_ctx.arc(ch_body_right - ch_body_r, ch_body_bottom - ch_body_r, ch_body_r, 0.0, std.math.pi / 2.0);
    try ch_ctx.lineTo(ch_body_left + ch_body_r, ch_body_bottom);
    try ch_ctx.arc(ch_body_left + ch_body_r, ch_body_bottom - ch_body_r, ch_body_r, std.math.pi / 2.0, std.math.pi);
    try ch_ctx.lineTo(ch_body_left, ch_icon_top + ch_body_r);
    try ch_ctx.arc(ch_body_left + ch_body_r, ch_icon_top + ch_body_r, ch_body_r, std.math.pi, 3.0 * std.math.pi / 2.0);
    try ch_ctx.closePath();
    try ch_ctx.stroke();

    if (pct > 0) {
        const ch_fill_w: f64 = (@as(f64, @floatFromInt(pct)) / 100.0) * ch_body_w;
        ch_ctx.resetPath();
        ch_ctx.setSourceToPixel(.{ .argb = ch_fg_argb });
        try ch_ctx.moveTo(ch_body_left, ch_icon_top);
        try ch_ctx.lineTo(ch_body_left + ch_fill_w, ch_icon_top);
        try ch_ctx.lineTo(ch_body_left + ch_fill_w, ch_body_bottom);
        try ch_ctx.lineTo(ch_body_left, ch_body_bottom);
        try ch_ctx.closePath();
        try ch_ctx.fill();
    }

    ch_ctx.resetPath();
    ch_ctx.setSourceToPixel(.{ .argb = ch_fg_argb });
    try ch_ctx.moveTo(ch_bolt_cx + 7.0 * scale, ch_bolt_top);
    try ch_ctx.lineTo(ch_bolt_cx - 6.0 * scale, ch_bolt_mid);
    try ch_ctx.lineTo(ch_bolt_cx + 6.0 * scale, ch_bolt_mid);
    try ch_ctx.lineTo(ch_bolt_cx - 7.0 * scale, ch_bolt_bot);
    try ch_ctx.closePath();
    try ch_ctx.fill();

    var pct_buf: [8]u8 = undefined;
    const pct_str = std.fmt.bufPrint(&pct_buf, "{d}%", .{pct}) catch "?%";
    const ch_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(sfc.image_surface_argb.buf));
    const ch_atl = atlas.getAtlas(.regular, geometry.font_size);
    atlas.drawTextClipped(ch_atl, ch_pixels, layout.screen_width, pct_str, @floatCast(geometry.pct_x), @floatCast(pct_y), 0xFFFFFFFF, geometry.clip_left, geometry.clip_right);

    if (warning_active) {
        const ch_warn_text: []const u8 = "POWERING OFF SOON";
        const ch_warn_w = atlas.measureText(ch_atl, ch_warn_text);
        atlas.drawTextClipped(
            ch_atl,
            ch_pixels,
            layout.screen_width,
            ch_warn_text,
            @floatCast(ch_cx - ch_warn_w / 2.0),
            @floatCast(geometry.center_y + 6.0 * scale),
            0xFFFFFFFF,
            geometry.clip_left,
            geometry.clip_right,
        );
    }
}

fn logicalPixel(pixels: []const z2d.pixel.ARGB, width: u32, height: u32, x: u32, y: u32) z2d.pixel.ARGB {
    const pos = atlas.sourcePixelPosition(.software, width, height, @intCast(x), @intCast(y));
    return pixels[@as(usize, @intCast(pos.y)) * width + @as(usize, @intCast(pos.x))];
}

test "Flip frame draws battery bolt and percentage at original anchor" {
    const layout = Layout.init(752, 560, null, 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    @memset(surface.image_surface_argb.buf, @bitCast(@as(u32, 0xff000000)));
    try drawFrame(std.testing.allocator, std.testing.io, &surface, layout, 50, false, 0xff000000, 0xffffffff);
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

test "Brick frame draws native 3x content inside viewport" {
    const layout = Layout.init(1024, 768, null, 3);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 1024, 768);
    defer surface.deinit(std.testing.allocator);
    @memset(surface.image_surface_argb.buf, @bitCast(@as(u32, 0xff000000)));
    try drawFrame(std.testing.allocator, std.testing.io, &surface, layout, 50, true, 0xff000000, 0xffffffff);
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
