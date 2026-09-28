//! Draws launcher chrome, banners, overlays.

const std = @import("std");
const z2d = @import("z2d");
const device = @import("device");
const atlas = @import("atlas");
const blur = @import("blur");
const footer = @import("footer");
const osd = @import("osd");
const ui = @import("ui");
const tmpfs = @import("tmpfs");
const screen_mod = @import("screen");
const ctx_mod = @import("input_dispatch");
const render_mod = @import("render_mod");
const input_map = @import("input_map");

const Ctx = ctx_mod.Ctx;

/// Tints header bands around active strips.
pub fn drawTints(ctx: *Ctx, sfc: *z2d.Surface) void {
    if (!osd.activeOsdIsStrip() or osd.anim_state == .idle) {
        const strip_band_tint: z2d.pixel.ARGB = .{
            .b = @truncate(ctx.theme.background),
            .g = @truncate(ctx.theme.background >> 8),
            .r = @truncate(ctx.theme.background >> 16),
            .a = @truncate(ctx.theme.background >> 24),
        };
        blur.applyTint(sfc.image_surface_argb.buf, device.config.screen_width, 0, blur.HEADER_REGION_HEIGHT - 1, strip_band_tint, blur.TINT_OPACITY);
    }

    const header_band_y_start = device.config.screen_height - blur.FOOTER_REGION_HEIGHT;
    const header_band_tint: z2d.pixel.ARGB = .{
        .b = @truncate(ctx.theme.background),
        .g = @truncate(ctx.theme.background >> 8),
        .r = @truncate(ctx.theme.background >> 16),
        .a = @truncate(ctx.theme.background >> 24),
    };
    blur.applyTint(sfc.image_surface_argb.buf, device.config.screen_width, header_band_y_start, device.config.screen_height - 1, header_band_tint, blur.TINT_OPACITY);
}

/// Writes equivalent translucent tint bands into a transparent foreground layer.
pub fn drawTintOverlay(ctx: *Ctx, pixels: []u32) void {
    const width = device.config.screen_width;
    const height = device.config.screen_height;
    const pixel_count = @as(usize, width) * @as(usize, height);
    if (pixels.len < pixel_count) return;
    const tint = z2d.pixel.ARGB{
        .b = @truncate(ctx.theme.background),
        .g = @truncate(ctx.theme.background >> 8),
        .r = @truncate(ctx.theme.background >> 16),
        .a = blur.TINT_OPACITY,
    };

    if (!osd.activeOsdIsStrip() or osd.anim_state == .idle) {
        const header_end = @min(blur.HEADER_REGION_HEIGHT, height);
        tintOverlayRange(pixels, 0, @as(usize, width) * @as(usize, header_end), tint);
    }

    const footer_start = height - blur.FOOTER_REGION_HEIGHT;
    tintOverlayRange(pixels, @as(usize, footer_start) * @as(usize, width), pixel_count, tint);
}

fn tintOverlayRange(pixels: []u32, start: usize, end: usize, tint: z2d.pixel.ARGB) void {
    const opacity = @as(u32, blur.TINT_OPACITY);
    const inverse_opacity = 255 - opacity;
    for (pixels[start..end]) |*encoded| {
        const pixel: z2d.pixel.ARGB = @bitCast(encoded.*);
        const alpha_numerator = opacity * 255 + @as(u32, pixel.a) * inverse_opacity;
        encoded.* = @bitCast(z2d.pixel.ARGB{
            .b = @intCast((@as(u32, tint.b) * opacity * 255 + @as(u32, pixel.b) * pixel.a * inverse_opacity) / alpha_numerator),
            .g = @intCast((@as(u32, tint.g) * opacity * 255 + @as(u32, pixel.g) * pixel.a * inverse_opacity) / alpha_numerator),
            .r = @intCast((@as(u32, tint.r) * opacity * 255 + @as(u32, pixel.r) * pixel.a * inverse_opacity) / alpha_numerator),
            .a = @intCast(alpha_numerator / 255),
        });
    }
}

/// Skips footer during active strips.
pub fn drawFooter(zctx: *z2d.Context, pixels: []u32, screen_width: u32, kind: footer.ScreenKind, theme: anytype, recents_exist: bool, layout: input_map.ButtonLayout, footer_y_offset: f64) !void {
    if (!osd.activeOsdIsStrip() or osd.anim_state == .idle) {
        try footer.drawFooter(zctx, pixels, screen_width, kind, theme, recents_exist, layout, footer_y_offset);
    }
}

/// Draws error banner when present.
pub fn drawBanner(ctx: *Ctx, pixels: []u32, screen_width: u32) void {
    if (ctx.banner_msg) |bmsg| {
        const banner_atl = atlas.getAtlas(.regular, render_mod.FONT_SIZE);
        atlas.drawText(banner_atl, pixels, screen_width, bmsg, 20.0, @floatCast(@as(f64, @floatFromInt(device.config.screen_height - 40 - footer.FOOTER_HEIGHT)) + render_mod.FONT_ASCENT_OFFSET), 0xffff4444);
    }
}

/// Draws battery, charging, and headphone indicators.
pub fn drawBattery(zctx: *z2d.Context, fg: u32, headphone_plugged: bool, header_y_offset: f64) !void {
    const batt_pct = tmpfs.readBattery();
    const charging = tmpfs.readCharging();

    const batt_fg = ui.argbFromU32(fg);

    const screen_width_f: f64 = @as(f64, @floatFromInt(device.config.screen_width));
    const icon_right: f64 = screen_width_f - footer.MARGIN_R;
    const icon_top: f64 = 8.0 + header_y_offset;
    const body_w: f64 = 56.0;
    const body_h: f64 = 32.0;
    const body_r: f64 = 4.0;
    const body_left: f64 = icon_right - body_w;

    try ui.roundedRectClipped(zctx, body_left, icon_top, body_w, body_h, body_r, batt_fg, .stroke, 2.0);

    const fill_color: z2d.pixel.ARGB = if (batt_pct < 15)
        .{ .b = 0x44, .g = 0x44, .r = 0xFF, .a = 0xFF }
    else
        batt_fg;
    if (batt_pct > 0) {
        try ui.barClipped(zctx, body_left, icon_top, body_w, body_h, 0.0, @as(f64, @floatFromInt(batt_pct)) / 100.0, fill_color);
    }

    if (charging) {
        const bolt_cx: f64 = body_left - 16.0;
        const bolt_top: f64 = icon_top + 4.0;
        const bolt_bot: f64 = icon_top + 28.0;
        const bolt_mid: f64 = icon_top + 16.0;
        zctx.resetPath();
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        try zctx.moveTo(bolt_cx + 10.0, bolt_top);
        try zctx.lineTo(bolt_cx - 8.0, bolt_mid);
        try zctx.lineTo(bolt_cx + 8.0, bolt_mid);
        try zctx.lineTo(bolt_cx - 10.0, bolt_bot);
        try zctx.closePath();
        try zctx.fill();
    }

    if (headphone_plugged) {
        const hp_w: f64 = 28.0;
        const hp_h: f64 = 22.0;
        const hp_right: f64 = body_left - 14.0;
        const hp_left: f64 = hp_right - hp_w;
        const hp_top: f64 = icon_top + (body_h - hp_h) / 2.0;
        const ear_w: f64 = 5.0;
        const ear_h: f64 = 12.0;
        const ear_gap: f64 = (hp_h - ear_h) / 2.0;

        zctx.resetPath();
        zctx.setLineWidth(2.0);
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        const arc_cx: f64 = hp_left + hp_w / 2.0;
        const arc_cy: f64 = hp_top - ear_gap;
        const arc_r: f64 = hp_w / 2.0;
        try zctx.arc(arc_cx, arc_cy + arc_r, arc_r, std.math.pi, 0.0);
        try zctx.stroke();

        zctx.resetPath();
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        try zctx.moveTo(hp_left, hp_top + ear_gap);
        try zctx.lineTo(hp_left + ear_w, hp_top + ear_gap);
        try zctx.lineTo(hp_left + ear_w, hp_top + ear_gap + ear_h);
        try zctx.lineTo(hp_left, hp_top + ear_gap + ear_h);
        try zctx.closePath();
        try zctx.fill();

        zctx.resetPath();
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        try zctx.moveTo(hp_right - ear_w, hp_top + ear_gap);
        try zctx.lineTo(hp_right, hp_top + ear_gap);
        try zctx.lineTo(hp_right, hp_top + ear_gap + ear_h);
        try zctx.lineTo(hp_right - ear_w, hp_top + ear_gap + ear_h);
        try zctx.closePath();
        try zctx.fill();
    }
}

/// Describes one prepared strip tile and its current animated placement.
pub const OsdStripFrame = struct {
    y: u32,
    card_type: osd.CardType,
    level: u8,
    pixels: []const z2d.pixel.ARGB,
};

/// Updates OSD animation, renders a stale tile, and returns a visible strip.
pub fn prepareOsdStrip(ctx: *Ctx) ?OsdStripFrame {
    osd.updateAnimState(screen_mod.getMonotonicNs());
    if (!osd.osdShouldRender() or !osd.activeOsdIsStrip()) return null;
    const animated_y = osd.getAnimatedStripY(osd.anim_t, osd.anim_state != .dismissing);
    if (animated_y >= device.config.screen_height) return null;

    const card_type = osd.getActiveCardType();
    std.debug.assert(card_type != .hints and card_type != .settings);
    if (!osd.strip_tile_ready) {
        osd.renderStripTile(ctx.io, ctx.allocator, card_type, osd.osd_level_cache, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent);
    }
    return .{
        .y = animated_y,
        .card_type = card_type,
        .level = osd.osd_level_cache,
        .pixels = &osd.strip_tile,
    };
}

/// Composites a prepared strip tile into software-rendered pixels.
pub fn compositeOsdStrip(sfc: *z2d.Surface, strip: OsdStripFrame) void {
    const screen_w = device.config.screen_width;
    const screen_h = device.config.screen_height;
    const dst_buf = sfc.image_surface_argb.buf;
    var row: u32 = 0;
    while (row < osd.STRIP_H) : (row += 1) {
        var col: u32 = 0;
        while (col < osd.STRIP_W) : (col += 1) {
            const src = strip.pixels[@as(usize, row) * osd.STRIP_W + col];
            if (src.a == 0) continue;
            const src_x = col;
            const src_y = strip.y + row;
            if (src_x >= screen_w or src_y >= screen_h) continue;
            const source = atlas.sourcePixelPosition(atlas.pixelTarget(), screen_w, screen_h, @intCast(src_x), @intCast(src_y));
            if (source.x < 0 or source.y < 0) continue;
            const px: u32 = @intCast(source.x);
            const py: u32 = @intCast(source.y);
            if (px >= screen_w or py >= screen_h) continue;
            const idx: usize = (@as(usize, py) * screen_w) + @as(usize, px);
            if (idx >= dst_buf.len) continue;
            if (src.a == 255) {
                dst_buf[idx] = .{ .b = src.b, .g = src.g, .r = src.r, .a = 0xFF };
            } else {
                const alpha: u32 = src.a;
                const inv_alpha: u32 = 255 - alpha;
                const dst = dst_buf[idx];
                dst_buf[idx] = .{
                    .b = @intCast(@as(u32, src.b) + @as(u32, dst.b) * inv_alpha / 255),
                    .g = @intCast(@as(u32, src.g) + @as(u32, dst.g) * inv_alpha / 255),
                    .r = @intCast(@as(u32, src.r) + @as(u32, dst.r) * inv_alpha / 255),
                    .a = 0xFF,
                };
            }
        }
    }
}

/// Updates OSD animation and composites strips through the software path.
pub fn drawOsd(ctx: *Ctx, sfc: *z2d.Surface) void {
    if (prepareOsdStrip(ctx)) |strip| compositeOsdStrip(sfc, strip);
}
