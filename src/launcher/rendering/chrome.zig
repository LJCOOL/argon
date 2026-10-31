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
const render_mod = @import("render_dispatch");
const Layout = @import("ui_layout");
const input_map = @import("input_map");

const Ctx = ctx_mod.Ctx;

fn headerBandHeight(layout: Layout) u32 {
    return layout.px(25);
}

const BandRows = struct { header_top: u32, header_bottom: u32, footer_top: u32, footer_bottom: u32 };

/// Shifts header and footer bands by transition offsets, clipped to the viewport; bottoms are exclusive.
fn bandRows(layout: Layout, header_y: f64, footer_y: f64) BandRows {
    const top: i64 = layout.origin_y;
    const bottom: i64 = layout.origin_y + layout.px(layout.viewport_height);
    const header_shift: i64 = @intFromFloat(@round(header_y));
    const footer_shift: i64 = @intFromFloat(@round(footer_y));
    const footer_start: i64 = layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height);
    const clamp = struct {
        fn row(value: i64, lo: i64, hi: i64) u32 {
            return @intCast(std.math.clamp(value, lo, hi));
        }
    }.row;
    return .{
        .header_top = clamp(top + header_shift, top, bottom),
        .header_bottom = clamp(top + headerBandHeight(layout) + header_shift, top, bottom),
        .footer_top = clamp(footer_start + footer_shift, top, bottom),
        .footer_bottom = clamp(bottom + footer_shift, top, bottom),
    };
}

/// Tints header and footer bands, sliding them by launcher transition offsets.
pub fn drawTints(ctx: *Ctx, sfc: *z2d.Surface, layout: Layout, header_y: f64, footer_y: f64) void {
    const tint: z2d.pixel.ARGB = .{
        .b = @truncate(ctx.theme.background),
        .g = @truncate(ctx.theme.background >> 8),
        .r = @truncate(ctx.theme.background >> 16),
        .a = @truncate(ctx.theme.background >> 24),
    };
    const rows = bandRows(layout, header_y, footer_y);
    const x_end = layout.origin_x + layout.px(layout.viewport_width) - 1;
    if (rows.header_bottom > rows.header_top) blur.applyTintRegion(sfc.image_surface_argb.buf, layout.screen_width, rows.header_top, rows.header_bottom - 1, layout.origin_x, x_end, tint, blur.TINT_OPACITY);
    if (rows.footer_bottom > rows.footer_top) blur.applyTintRegion(sfc.image_surface_argb.buf, layout.screen_width, rows.footer_top, rows.footer_bottom - 1, layout.origin_x, x_end, tint, blur.TINT_OPACITY);
}

/// Writes equivalent translucent tint bands into a transparent foreground layer.
pub fn drawTintOverlay(ctx: *Ctx, pixels: []u32, layout: Layout, header_y: f64, footer_y: f64) void {
    const width = layout.screen_width;
    const height = layout.screen_height;
    const pixel_count = @as(usize, width) * @as(usize, height);
    if (pixels.len < pixel_count) return;
    const tint = z2d.pixel.ARGB{
        .b = @truncate(ctx.theme.background),
        .g = @truncate(ctx.theme.background >> 8),
        .r = @truncate(ctx.theme.background >> 16),
        .a = blur.TINT_OPACITY,
    };

    const rows = bandRows(layout, header_y, footer_y);
    tintOverlayRect(pixels, layout, rows.header_top, @min(rows.header_bottom, height), tint);
    tintOverlayRect(pixels, layout, rows.footer_top, rows.footer_bottom, tint);
}

fn tintOverlayRect(pixels: []u32, layout: Layout, top: u32, bottom: u32, tint: z2d.pixel.ARGB) void {
    const x_start = @as(usize, layout.origin_x);
    const x_end = @as(usize, layout.origin_x + layout.px(layout.viewport_width));
    for (top..bottom) |y| {
        const row = y * @as(usize, layout.screen_width);
        tintOverlayRange(pixels, row + x_start, row + x_end, tint);
    }
}

fn tintOverlayRange(pixels: []u32, start: usize, end: usize, tint: z2d.pixel.ARGB) void {
    const opacity = @as(u32, blur.TINT_OPACITY);
    const inverse_opacity = 255 - opacity;
    for (pixels[start..end]) |*encoded| {
        const pixel: z2d.pixel.ARGB = @bitCast(encoded.*);
        encoded.* = @bitCast(z2d.pixel.ARGB{
            .b = @intCast((@as(u32, tint.b) * opacity + @as(u32, pixel.b) * inverse_opacity) / 255),
            .g = @intCast((@as(u32, tint.g) * opacity + @as(u32, pixel.g) * inverse_opacity) / 255),
            .r = @intCast((@as(u32, tint.r) * opacity + @as(u32, pixel.r) * inverse_opacity) / 255),
            .a = @intCast(opacity + @as(u32, pixel.a) * inverse_opacity / 255),
        });
    }
}

/// Skips footer during active strips.
pub fn drawFooter(zctx: *z2d.Context, pixels: []u32, screen_width: u32, kind: footer.ScreenKind, theme: anytype, recents_exist: bool, button_layout: input_map.ButtonLayout, footer_y_offset: f64, ui_layout: Layout, resume_available: bool) !void {
    if (!osd.activeOsdIsStrip() or osd.get().anim_state == .idle) {
        try footer.drawFooterWithResume(zctx, pixels, screen_width, kind, theme, recents_exist, button_layout, footer_y_offset, ui_layout, resume_available);
    }
}

/// Draws error banner when present.
pub fn drawBanner(ctx: *Ctx, pixels: []u32, screen_width: u32, layout: Layout) void {
    if (ctx.banner_msg) |bmsg| {
        const metrics = .{ .body_font = layout.px(Layout.body_font), .footer_top = layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height), .font_ascent_offset = @as(f64, @floatFromInt(layout.px(6))) };
        const banner_atl = atlas.getAtlas(.regular, @floatFromInt(metrics.body_font));
        atlas.drawText(banner_atl, pixels, screen_width, bmsg, @floatFromInt(layout.origin_x + layout.px(10)), @floatCast(@as(f64, @floatFromInt(metrics.footer_top - layout.px(20))) + metrics.font_ascent_offset), 0xffff4444);
    }
}

/// Draws battery, charging, and headphone indicators.
pub fn drawBattery(zctx: *z2d.Context, fg: u32, headphone_plugged: bool, header_y_offset: f64, layout: Layout) !void {
    const scale: f64 = @as(f64, @floatFromInt(layout.scale)) / 2.0;
    const batt_pct = tmpfs.readBattery();
    const charging = tmpfs.readCharging();

    const batt_fg = ui.argbFromU32(fg);

    const viewport_right: f64 = @floatFromInt(layout.origin_x + layout.px(layout.viewport_width));
    const icon_right: f64 = viewport_right - footer.MARGIN_R * scale;
    const icon_top: f64 = @as(f64, @floatFromInt(layout.origin_y)) + 8.0 * scale + header_y_offset;
    const body_w: f64 = 56.0 * scale;
    const body_h: f64 = 32.0 * scale;
    const body_r: f64 = 4.0 * scale;
    const body_left: f64 = icon_right - body_w;

    try ui.roundedRectClipped(zctx, body_left, icon_top, body_w, body_h, body_r, batt_fg, .stroke, 2.0 * scale);

    const fill_color: z2d.pixel.ARGB = if (batt_pct < 15)
        .{ .b = 0x44, .g = 0x44, .r = 0xFF, .a = 0xFF }
    else
        batt_fg;
    if (batt_pct > 0) {
        try ui.barClipped(zctx, body_left, icon_top, body_w, body_h, 0.0, @as(f64, @floatFromInt(batt_pct)) / 100.0, fill_color);
    }

    if (charging) {
        const bolt_cx: f64 = body_left - 16.0 * scale;
        const bolt_top: f64 = icon_top + 4.0 * scale;
        const bolt_bot: f64 = icon_top + 28.0 * scale;
        const bolt_mid: f64 = icon_top + 16.0 * scale;
        zctx.resetPath();
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        try zctx.moveTo(bolt_cx + 10.0 * scale, bolt_top);
        try zctx.lineTo(bolt_cx - 8.0 * scale, bolt_mid);
        try zctx.lineTo(bolt_cx + 8.0 * scale, bolt_mid);
        try zctx.lineTo(bolt_cx - 10.0 * scale, bolt_bot);
        try zctx.closePath();
        try ui.fillPath(zctx);
    }

    if (headphone_plugged) {
        const hp_w: f64 = 28.0 * scale;
        const hp_h: f64 = 22.0 * scale;
        const hp_right: f64 = body_left - 14.0 * scale;
        const hp_left: f64 = hp_right - hp_w;
        const hp_top: f64 = icon_top + (body_h - hp_h) / 2.0;
        const ear_w: f64 = 5.0 * scale;
        const ear_h: f64 = 12.0 * scale;
        const ear_gap: f64 = (hp_h - ear_h) / 2.0;

        zctx.resetPath();
        zctx.setLineWidth(2.0 * scale);
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        const arc_cx: f64 = hp_left + hp_w / 2.0;
        const arc_cy: f64 = hp_top - ear_gap;
        const arc_r: f64 = hp_w / 2.0;
        try zctx.arc(arc_cx, arc_cy + arc_r, arc_r, std.math.pi, 0.0);
        try ui.strokePath(zctx);

        zctx.resetPath();
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        try zctx.moveTo(hp_left, hp_top + ear_gap);
        try zctx.lineTo(hp_left + ear_w, hp_top + ear_gap);
        try zctx.lineTo(hp_left + ear_w, hp_top + ear_gap + ear_h);
        try zctx.lineTo(hp_left, hp_top + ear_gap + ear_h);
        try zctx.closePath();
        try ui.fillPath(zctx);

        zctx.resetPath();
        zctx.setSourceToPixel(.{ .argb = batt_fg });
        try zctx.moveTo(hp_right - ear_w, hp_top + ear_gap);
        try zctx.lineTo(hp_right, hp_top + ear_gap);
        try zctx.lineTo(hp_right, hp_top + ear_gap + ear_h);
        try zctx.lineTo(hp_right - ear_w, hp_top + ear_gap + ear_h);
        try zctx.closePath();
        try ui.fillPath(zctx);
    }
}

/// Describes one prepared strip tile and its current animated placement.
pub const OsdStripFrame = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    legacy_tile: bool,
    card_type: osd.CardType,
    level: u8,
    pixels: []const z2d.pixel.ARGB,
};

/// Updates OSD animation, renders a stale tile, and returns a visible strip.
pub fn prepareOsdStrip(ctx: *Ctx, layout: Layout) ?OsdStripFrame {
    osd.updateAnimState(screen_mod.getMonotonicNs());
    if (!osd.osdShouldRender() or !osd.activeOsdIsStrip()) return null;
    const position = osd.layoutTilePosition(layout, osd.getActiveCardType(), osd.get().anim_t, osd.get().anim_state != .dismissing);
    const animated_y = position.y;
    if (animated_y >= device.config.screen_height) return null;

    const card_type = osd.getActiveCardType();
    std.debug.assert(card_type != .hints and card_type != .settings);
    osd.ensureLayout(layout);
    const legacy_tile = osd.usesLegacyFlipTiles(layout);
    const tile = if (legacy_tile) blk: {
        if (!osd.get().strip_tile_ready) {
            osd.renderStripTile(ctx.io, ctx.allocator, card_type, osd.get().osd_level_cache, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent);
        }
        break :blk osd.LayoutTile{ .pixels = &osd.strip_tile, .width = osd.STRIP_W, .height = osd.STRIP_H };
    } else osd.renderLayoutTile(ctx.io, ctx.allocator, layout, card_type, osd.get().osd_level_cache, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent);
    return .{
        .x = position.x,
        .y = animated_y,
        .width = tile.width,
        .height = tile.height,
        .legacy_tile = legacy_tile,
        .card_type = card_type,
        .level = osd.get().osd_level_cache,
        .pixels = tile.pixels,
    };
}

/// Composites a prepared strip tile into software-rendered pixels.
pub fn compositeOsdStrip(sfc: *z2d.Surface, strip: OsdStripFrame) void {
    const screen_w = device.config.screen_width;
    const screen_h = device.config.screen_height;
    const dst_buf = sfc.image_surface_argb.buf;
    var row: u32 = 0;
    while (row < strip.height) : (row += 1) {
        var col: u32 = 0;
        while (col < strip.width) : (col += 1) {
            const src = strip.pixels[@as(usize, row) * strip.width + col];
            if (src.a == 0) continue;
            const src_x = strip.x + col;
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
pub fn drawOsd(ctx: *Ctx, sfc: *z2d.Surface, layout: Layout) void {
    if (prepareOsdStrip(ctx, layout)) |strip| compositeOsdStrip(sfc, strip);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
    /// Provides the original declaration for regression tests.
    pub const blur = ModuleTestOwner.blur;
    /// Provides the original declaration for regression tests.
    pub const headerBandHeight = ModuleTestOwner.headerBandHeight;
    /// Provides the original declaration for regression tests.
    pub const tintOverlayRect = ModuleTestOwner.tintOverlayRect;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
