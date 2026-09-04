//! Owns OSD state, transitions, and tiles.

const std = @import("std");
const z2d = @import("z2d");
const atlas = @import("atlas");
const ui = @import("ui");
const widgets = @import("widgets");

/// Standard OSD card width (pixels).
pub const CARD_W: u32 = 360;
/// Standard OSD card height (pixels).
pub const CARD_H: u32 = 120;
/// Standard card corner radius (pixels).
pub const CARD_R: f64 = ui.CARD_RADIUS;
/// Standard card alpha (0–255).
pub const CARD_ALPHA: u8 = ui.CARD_ALPHA;
/// Card bottom margin (pixels).
pub const CARD_MARGIN_BOTTOM: u32 = 80;

/// Fast-forward badge height (pixels).
pub const BADGE_H: u32 = 32;
/// Fast-forward badge font size (pixels).
pub const BADGE_FONT_SIZE: f64 = 30.0;
/// Fast-forward badge text padding (pixels).
pub const BADGE_PAD: f64 = 4.0;
/// Fast-forward badge width (pixels).
pub const FF_BADGE_W: u32 = 80;

/// Segmented strip bar corner radius (pixels).
pub const BAR_SEG_R: f64 = 2.0;

/// Standard card tile width (pixels).
pub const CARD_TILE_W: u32 = CARD_W;
/// Standard card tile height (pixels).
pub const CARD_TILE_H: u32 = CARD_H;
/// Module-owned standard card pixels for compositing.
pub var card_tile: [CARD_TILE_W * CARD_TILE_H]z2d.pixel.ARGB = undefined;
/// Standard card tile readiness flag for compositor use.
pub var card_tile_ready: bool = false;

/// Module-owned fast-forward badge pixels for compositing.
pub var ff_badge_tile: [FF_BADGE_W * BADGE_H]z2d.pixel.ARGB = undefined;
/// Fast-forward badge tile readiness flag.
pub var ff_badge_tile_ready: bool = false;
/// Last successful badge glyph.
pub var ff_badge_last_glyph: []const u8 = "";

fn commitFfBadgeRender(glyph: []const u8, drew_ok: bool) void {
    // Preserve the old glyph when rendering fails.
    if (drew_ok) ff_badge_last_glyph = glyph;
    ff_badge_tile_ready = drew_ok;
}

fn ffBadgeNeedsRender(glyph: []const u8) bool {
    return !ff_badge_tile_ready or !std.mem.eql(u8, glyph, ff_badge_last_glyph);
}

/// Hints card height (pixels).
pub const HINTS_CARD_H: u32 = 240;
/// Hints card tile width (pixels).
pub const HINTS_CARD_TILE_W: u32 = CARD_W;
/// Hints card tile height (pixels).
pub const HINTS_CARD_TILE_H: u32 = HINTS_CARD_H;
/// Module-owned hints card pixels for compositing.
pub var hints_card_tile: [HINTS_CARD_TILE_W * HINTS_CARD_TILE_H]z2d.pixel.ARGB = undefined;
/// Hints card tile readiness flag for compositor use.
pub var hints_card_tile_ready: bool = false;
/// Final hints-card top coordinate (pixels).
pub const HINTS_CARD_Y_FINAL: u32 = 560 - CARD_MARGIN_BOTTOM - HINTS_CARD_H;
/// Off-screen hints-card top coordinate (pixels).
pub const HINTS_CARD_Y_OFFSCREEN: u32 = 560 + SLIDE_OFFSET;
/// Hints-card slide distance (pixels).
pub const HINTS_SLIDE_DISTANCE: u32 = HINTS_CARD_Y_OFFSCREEN - HINTS_CARD_Y_FINAL;

/// Settings card height (pixels).
pub const SETTINGS_CARD_H: u32 = 190;
/// Settings card tile width (pixels).
pub const SETTINGS_CARD_TILE_W: u32 = CARD_W;
/// Settings card tile height (pixels).
pub const SETTINGS_CARD_TILE_H: u32 = SETTINGS_CARD_H;
/// Module-owned settings card pixels for compositing.
pub var settings_card_tile: [SETTINGS_CARD_TILE_W * SETTINGS_CARD_TILE_H]z2d.pixel.ARGB = undefined;
/// Settings card tile readiness flag for compositor use.
pub var settings_card_tile_ready: bool = false;
/// Final settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_FINAL: u32 = 560 - CARD_MARGIN_BOTTOM - SETTINGS_CARD_H;
/// Off-screen settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_OFFSCREEN: u32 = 560 + SLIDE_OFFSET;
/// Settings-card slide distance (pixels).
pub const SETTINGS_SLIDE_DISTANCE: u32 = SETTINGS_CARD_Y_OFFSCREEN - SETTINGS_CARD_Y_FINAL;

/// Strip width (pixels).
pub const STRIP_W: u32 = 752;
/// Strip height (pixels).
pub const STRIP_H: u32 = 56;
/// Final strip top coordinate (pixels).
pub const STRIP_Y_FINAL: u32 = 560 - STRIP_H;
/// Off-screen strip top coordinate (pixels).
pub const STRIP_Y_OFFSCREEN: u32 = 560 + SLIDE_OFFSET;
/// Strip slide distance (pixels).
pub const STRIP_SLIDE_DISTANCE: u32 = STRIP_Y_OFFSCREEN - STRIP_Y_FINAL;
/// Strip backdrop alpha (0–255).
pub const STRIP_BACKDROP_ALPHA: u8 = 204;

/// Module-owned strip pixels for compositing.
pub var strip_tile: [STRIP_W * STRIP_H]z2d.pixel.ARGB = undefined;
/// Strip tile readiness flag for compositor use.
pub var strip_tile_ready: bool = false;

/// Clears every tile whose pixels depend on theme colours.
pub fn invalidateThemeTiles() void {
    card_tile_ready = false;
    ff_badge_tile_ready = false;
    hints_card_tile_ready = false;
    settings_card_tile_ready = false;
    strip_tile_ready = false;
}

test "theme invalidation clears every themed tile cache" {
    card_tile_ready = true;
    ff_badge_tile_ready = true;
    hints_card_tile_ready = true;
    settings_card_tile_ready = true;
    strip_tile_ready = true;

    invalidateThemeTiles();

    try std.testing.expect(!card_tile_ready);
    try std.testing.expect(!ff_badge_tile_ready);
    try std.testing.expect(!hints_card_tile_ready);
    try std.testing.expect(!settings_card_tile_ready);
    try std.testing.expect(!strip_tile_ready);
}

fn expectTilePixel(tile: []const z2d.pixel.ARGB, expected: z2d.pixel.ARGB) !void {
    for (tile) |pixel| {
        if (std.meta.eql(pixel, expected)) return;
    }
    return error.ExpectedTilePixelNotFound;
}

test "runner OSD tiles render supplied accent pixels" {
    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;

    renderStripTile(std.testing.io, std.testing.allocator, .volume, 80, bg, fg, accent);
    try std.testing.expect(strip_tile_ready);
    try expectTilePixel(&strip_tile, ui.argbFromU32(accent));

    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, bg, fg, accent);
    try std.testing.expect(hints_card_tile_ready);
    try expectTilePixel(&hints_card_tile, ui.argbFromU32(accent));

    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);
    try std.testing.expect(settings_card_tile_ready);
    try expectTilePixel(&settings_card_tile, ui.argbFromU32(accent));

    renderFfBadgeTile(std.testing.io, std.testing.allocator, "FF", bg, fg, accent);
    try std.testing.expect(ff_badge_tile_ready);
    try expectTilePixel(&ff_badge_tile, ui.withAlpha(ui.argbFromU32(accent), CARD_ALPHA));
}

/// Selected settings scaling mode.
pub var settings_scale_mode: ScaleMode = .fit;
/// Module-owned overlay label formatting buffer.
pub var settings_overlay_label_buf: [64]u8 = undefined;
/// Current overlay display label.
pub var settings_overlay_label: []const u8 = "none";

/// Video scaling mode selection.
pub const ScaleMode = enum { fit, integer, stretch };

/// Parses a mode string; unknown values return `.fit`.
pub fn scaleModeFromString(s: []const u8) ScaleMode {
    if (std.mem.eql(u8, s, "integer")) return .integer;
    if (std.mem.eql(u8, s, "stretch")) return .stretch;
    return .fit;
}

/// Returns the persisted lowercase spelling for a mode.
pub fn scaleModeToString(m: ScaleMode) []const u8 {
    return switch (m) {
        .fit => "fit",
        .integer => "integer",
        .stretch => "stretch",
    };
}

/// Returns the display label for a mode.
pub fn scaleModeLabel(m: ScaleMode) []const u8 {
    return switch (m) {
        .fit => "Fit",
        .integer => "Integer",
        .stretch => "Stretch",
    };
}

/// Returns the next mode, wrapping from `.stretch` to `.fit`.
pub fn scaleModeNext(m: ScaleMode) ScaleMode {
    return switch (m) {
        .fit => .integer,
        .integer => .stretch,
        .stretch => .fit,
    };
}

/// Returns the previous mode, wrapping from `.fit` to `.stretch`.
pub fn scaleModePrev(m: ScaleMode) ScaleMode {
    return switch (m) {
        .fit => .stretch,
        .integer => .fit,
        .stretch => .integer,
    };
}

/// Reports whether the input exactly names a supported mode.
pub fn isKnownScaleModeString(s: []const u8) bool {
    return std.mem.eql(u8, s, "fit") or std.mem.eql(u8, s, "integer") or std.mem.eql(u8, s, "stretch");
}

/// Returns zero for out-of-range fit/integer indices; stretch preserves every index.
pub fn clampOverlayIndexForMode(mode: ScaleMode, index: usize, array_len: usize) usize {
    // Overlay index zero disables overlays; valid indices start at one.
    return switch (mode) {
        .stretch => index,
        .fit, .integer => if (index > array_len) 0 else index,
    };
}

/// OSD card tile content selection.
pub const CardType = enum { volume, brightness, disc, warning, hints, settings };

/// OSD animation phase selection.
pub const OsdAnimState = enum { idle, appearing, visible, dismissing, held_visible };

/// Active OSD content selection.
pub const OsdType = enum { none, volume, brightness, disc, warning, hints, settings };

/// OSD animation duration (monotonic nanoseconds).
pub const ANIM_DURATION_NS: i64 = 120_000_000;

/// Card slide offset beyond screen height (pixels).
pub const SLIDE_OFFSET: u32 = 20;

/// Standard card off-screen top coordinate (pixels).
pub const CARD_Y_OFFSCREEN: u32 = 560 + SLIDE_OFFSET;

/// Standard card final top coordinate (pixels).
pub const CARD_Y_FINAL: u32 = 560 - CARD_MARGIN_BOTTOM - CARD_H;

/// Standard card slide distance (pixels).
pub const SLIDE_DISTANCE: u32 = CARD_Y_OFFSCREEN - CARD_Y_FINAL;

/// Active OSD content type.
pub var active_osd: OsdType = .none;

/// Current OSD animation phase.
pub var anim_state: OsdAnimState = .idle;

/// Current animation progress, from zero through one.
pub var anim_t: f32 = 0.0;

/// Animation start timestamp (monotonic nanoseconds).
pub var anim_start_ns: i64 = 0;

/// OSD hide deadline (monotonic nanoseconds).
pub var hide_at_ns: i64 = 0;

/// Active OSD level or warning segment count.
pub var osd_level_cache: u8 = 0;

/// Active disc number.
pub var disc_num_cache: u8 = 0;

/// Returns the current monotonic time in nanoseconds.
pub fn nowNs() i64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}

/// Starts or refreshes OSD state, updates caches, invalidates card and strip readiness, and re-anchors interrupted dismissal.
pub fn triggerOsd(osd_type: OsdType, level: u8, disc_num: u8, duration_ns: i64, now_ns: i64) void {
    const now = now_ns;
    if (active_osd == osd_type) {
        osd_level_cache = level;
        disc_num_cache = disc_num;
        hide_at_ns = now + duration_ns;

        if (anim_state == .dismissing) {
            // Re-anchor interrupted dismissal at the current timestamp.
            anim_state = .appearing;
            anim_t = 0.0;
            anim_start_ns = now;
        }
        card_tile_ready = false;
        strip_tile_ready = false;
        hints_card_tile_ready = false;
        settings_card_tile_ready = false;
        return;
    }

    active_osd = osd_type;
    osd_level_cache = level;
    disc_num_cache = disc_num;
    anim_state = .appearing;
    anim_t = 0.0;
    anim_start_ns = now;
    hide_at_ns = now + duration_ns;
    card_tile_ready = false;
    strip_tile_ready = false;
    hints_card_tile_ready = false;
    settings_card_tile_ready = false;
}

/// Advances animation through visible states; warning segment changes invalidate strip readiness.
pub fn updateAnimState(now_ns: i64) void {
    switch (anim_state) {
        .appearing => {
            const elapsed = now_ns - anim_start_ns;
            anim_t = @min(1.0, @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(ANIM_DURATION_NS)));
            if (anim_t >= 1.0) {
                anim_state = .visible;
            }
        },
        .visible => {
            if (active_osd == .warning) {
                const remaining_ns = hide_at_ns - now_ns;
                const clamped_remaining = if (remaining_ns < 0) @as(i64, 0) else remaining_ns;
                const segments = @as(u8, @intCast(@min(@as(i64, 10), @max(0, @divFloor(clamped_remaining * 10, 10_000_000_000) + 1))));
                if (segments != osd_level_cache) {
                    // Retile warning strip when its segment count changes.
                    osd_level_cache = segments;
                    strip_tile_ready = false;
                }
            }

            if (active_osd == .hints) {
                anim_state = .held_visible;
                anim_t = 1.0;
                hide_at_ns = 0;
                return;
            }

            if (active_osd == .settings) {
                anim_state = .held_visible;
                anim_t = 1.0;
                hide_at_ns = 0;
                return;
            }
            if (now_ns >= hide_at_ns) {
                anim_state = .dismissing;
                anim_t = 0.0;
                anim_start_ns = now_ns;
            }
        },
        .held_visible => {},
        .dismissing => {
            const elapsed = now_ns - anim_start_ns;
            anim_t = @min(1.0, @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(ANIM_DURATION_NS)));
            if (anim_t >= 1.0) {
                anim_state = .idle;
                active_osd = .none;
                hide_at_ns = 0;
            }
        },
        .idle => {},
    }
}

/// Returns a cubic-eased standard-card top coordinate for progress and direction.
pub fn getAnimatedCardY(anim_t_val: f32, is_appearing: bool) u32 {
    const eased = 1.0 - std.math.pow(f32, 1.0 - anim_t_val, 3.0);
    if (is_appearing) {
        const y_offset = @as(f32, @floatFromInt(SLIDE_DISTANCE)) * (1.0 - eased);
        return CARD_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    } else {
        const y_offset = @as(f32, @floatFromInt(SLIDE_DISTANCE)) * eased;
        return CARD_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    }
}

/// Returns a cubic-eased hints-card top coordinate for progress and direction.
pub fn getAnimatedHintsCardY(anim_t_val: f32, is_appearing: bool) u32 {
    const eased = 1.0 - std.math.pow(f32, 1.0 - anim_t_val, 3.0);
    if (is_appearing) {
        const y_offset = @as(f32, @floatFromInt(HINTS_SLIDE_DISTANCE)) * (1.0 - eased);
        return HINTS_CARD_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    } else {
        const y_offset = @as(f32, @floatFromInt(HINTS_SLIDE_DISTANCE)) * eased;
        return HINTS_CARD_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    }
}

/// Returns a cubic-eased settings-card top coordinate for progress and direction.
pub fn getAnimatedSettingsCardY(anim_t_val: f32, is_appearing: bool) u32 {
    const eased = 1.0 - std.math.pow(f32, 1.0 - anim_t_val, 3.0);
    if (is_appearing) {
        const y_offset = @as(f32, @floatFromInt(SETTINGS_SLIDE_DISTANCE)) * (1.0 - eased);
        return SETTINGS_CARD_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    } else {
        const y_offset = @as(f32, @floatFromInt(SETTINGS_SLIDE_DISTANCE)) * eased;
        return SETTINGS_CARD_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    }
}

/// Returns a cubic-eased strip top coordinate for progress and direction.
pub fn getAnimatedStripY(anim_t_val: f32, is_appearing: bool) u32 {
    const eased = 1.0 - std.math.pow(f32, 1.0 - anim_t_val, 3.0);
    if (is_appearing) {
        const y_offset = @as(f32, @floatFromInt(STRIP_SLIDE_DISTANCE)) * (1.0 - eased);
        return STRIP_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    } else {
        const y_offset = @as(f32, @floatFromInt(STRIP_SLIDE_DISTANCE)) * eased;
        return STRIP_Y_FINAL + @as(u32, @intFromFloat(y_offset));
    }
}

/// Reports whether active OSD content should be composited.
pub fn osdShouldRender() bool {
    return active_osd != .none;
}

/// Maps active OSD type to tile content; `.none` falls back to volume.
pub fn getActiveCardType() CardType {
    return switch (active_osd) {
        .volume => CardType.volume,
        .brightness => CardType.brightness,
        .disc => CardType.disc,
        .warning => CardType.warning,
        .hints => CardType.hints,
        .settings => CardType.settings,
        .none => CardType.volume,
    };
}

/// Reports whether active OSD content uses a full-width strip.
pub fn activeOsdIsStrip() bool {
    return switch (active_osd) {
        .volume, .brightness, .disc, .warning => true,
        else => false,
    };
}

/// Maps a percentage level to ten floor-rounded segments, capped at ten.
pub fn stripFilledSegments(level: u8) u8 {
    // Floor division keeps partial segments unfilled.
    const raw = @as(u16, level) * 10 / 100;
    return @intCast(@min(raw, 10));
}

/// Renders a module-owned strip tile from supplied colors and level; successful drawing marks it ready.
pub fn renderStripTile(
    io: std.Io,
    allocator: std.mem.Allocator,
    card_type: CardType,
    level: u8,
    bg: u32,
    fg: u32,
    accent: u32,
) void {
    ff_badge_tile_ready = false;
    var drew_ok = true;

    @memset(&strip_tile, .{ .b = 0x00, .g = 0x00, .r = 0x00, .a = 0x00 });

    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&strip_tile));
    const strip_pixels_width = STRIP_W;

    var sfc = z2d.Surface{ .image_surface_argb = .{
        .buf = &strip_tile,
        .width = @intCast(STRIP_W),
        .height = @intCast(STRIP_H),
    } };
    var ctx = z2d.Context.init(io, allocator, &sfc);
    defer ctx.deinit();

    const bg_argb = ui.argbFromU32(bg);

    const strip_w: f64 = @floatFromInt(STRIP_W);
    const strip_h: f64 = @floatFromInt(STRIP_H);
    ctx.resetPath();
    ctx.moveTo(0.0, 0.0) catch {
        drew_ok = false;
    };
    ctx.lineTo(strip_w, 0.0) catch {
        drew_ok = false;
    };
    ctx.lineTo(strip_w, strip_h) catch {
        drew_ok = false;
    };
    ctx.lineTo(0.0, strip_h) catch {
        drew_ok = false;
    };
    ctx.closePath() catch {
        drew_ok = false;
    };
    ctx.setSourceToPixel(.{ .argb = .{
        .b = @intCast(@as(u32, bg_argb.b) * STRIP_BACKDROP_ALPHA / 255),
        .g = @intCast(@as(u32, bg_argb.g) * STRIP_BACKDROP_ALPHA / 255),
        .r = @intCast(@as(u32, bg_argb.r) * STRIP_BACKDROP_ALPHA / 255),
        .a = STRIP_BACKDROP_ALPHA,
    } });
    ctx.fill() catch {
        drew_ok = false;
    };

    const atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE);
    var label_text: []const u8 = "VOLUME";
    switch (card_type) {
        .volume => label_text = "VOLUME",
        .brightness => label_text = "BRIGHTNESS",
        .disc => {
            var text_buf: [8]u8 = undefined;
            label_text = std.fmt.bufPrint(&text_buf, "DISC {d}", .{level}) catch "DISC ?";
        },
        .warning => label_text = "AUTO POWER OFF",
        else => {},
    }
    const label_first_char: u21 = switch (card_type) {
        .volume => 'V',
        .brightness => 'B',
        .warning => 'A',
        else => 'D',
    };
    const f = atlas.getGlyph(atl, label_first_char) orelse return;
    const text_y: f64 = (@as(f64, @floatFromInt(STRIP_H)) - @as(f64, f.bitmap_h)) / 2.0 + @as(f64, f.bearing_y);
    const label_x: f64 = 24.0;
    atlas.drawTextUpright(atl, pixels, strip_pixels_width, label_text, @floatCast(label_x), @floatCast(text_y), fg);

    const label_w: f64 = atlas.measureText(atl, label_text);
    const cluster_x: f64 = label_x + label_w + 32.0;
    const filled = if (card_type == .volume or card_type == .brightness) stripFilledSegments(level) else if (card_type == .warning) osd_level_cache else 0;
    if (card_type == .volume or card_type == .brightness or card_type == .warning) {
        widgets.drawSegmentedBar(&ctx, cluster_x, 14.0, 10.0, 28.0, BAR_SEG_R, @as(f64, @floatFromInt(filled)) / 10.0, bg, accent, STRIP_BACKDROP_ALPHA) catch {
            drew_ok = false;
        };
    }

    // Publish readiness only after drawing completes.
    strip_tile_ready = drew_ok;
}

/// Starts dismissal at `now_ns` unless idle, resetting progress and re-anchoring animation.
pub fn startDismissal(now_ns: i64) void {
    if (anim_state == .idle) return;
    anim_state = .dismissing;
    anim_t = 0.0;
    anim_start_ns = now_ns;
}

/// Resets active OSD, animation, caches, glyph state, and tile readiness.
pub fn resetAnimState() void {
    active_osd = .none;
    anim_state = .idle;
    anim_t = 0.0;
    anim_start_ns = 0;
    hide_at_ns = 0;
    osd_level_cache = 0;
    disc_num_cache = 0;
    hints_card_tile_ready = false;
    strip_tile_ready = false;
    settings_card_tile_ready = false;
    ff_badge_tile_ready = false;
    ff_badge_last_glyph = "";
}

/// Renders hints or settings into module-owned storage and marks the selected tile ready.
pub fn renderCardTile(
    io: std.Io,
    allocator: std.mem.Allocator,
    card_type: CardType,
    level: u8,
    bg: u32,
    fg: u32,
    accent: u32,
) void {
    _ = level;

    if (card_type == .hints) {
        @memset(&hints_card_tile, .{ .b = 0x00, .g = 0x00, .r = 0x00, .a = 0x00 });
        const hints_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&hints_card_tile));
        const hints_card_pixels_width = HINTS_CARD_TILE_W;

        var hints_sfc = z2d.Surface{ .image_surface_argb = .{
            .buf = &hints_card_tile,
            .width = @intCast(HINTS_CARD_TILE_W),
            .height = @intCast(HINTS_CARD_TILE_H),
        } };
        var hints_ctx = z2d.Context.init(io, allocator, &hints_sfc);
        defer hints_ctx.deinit();

        const hints_card_h: f64 = @floatFromInt(HINTS_CARD_TILE_H);
        widgets.drawCard(&hints_ctx, 0.0, 0.0, @floatFromInt(HINTS_CARD_TILE_W), hints_card_h, CARD_R, bg, CARD_ALPHA) catch {};

        const entries = [_]struct { icon: []const u8, label: []const u8 }{
            .{ .icon = "VOL", .label = "Volume" },
            .{ .icon = "VOL+MENU", .label = "Brightness" },
            .{ .icon = "SEL+MENU", .label = "Change disc" },
            .{ .icon = "STRT+MENU", .label = "Settings" },
            .{ .icon = "R+MENU", .label = "Fast-forward" },
        };

        const RR_PAD: f64 = 10.0;
        const entry_h: f64 = hints_card_h / 5.0;
        const entry_left_pad: f64 = 12.0;
        const y_offset: f64 = 6.0;

        for (entries, 0..) |entry, i| {
            const y_center: f64 = entry_h * @as(f64, @floatFromInt(i)) + entry_h / 2.0 + y_offset;
            const badge_x = entry_left_pad;
            widgets.drawControllerHint(&hints_ctx, hints_pixels, hints_card_pixels_width, badge_x, y_center + 4.0, entry.icon, entry.label, .rounded_rect, .outlined, .tile, RR_PAD, 5.0, accent, bg) catch {};
        }

        // Publish readiness only after drawing completes.
        hints_card_tile_ready = true;
    } else if (card_type == .settings) {
        @memset(&settings_card_tile, .{ .b = 0x00, .g = 0x00, .r = 0x00, .a = 0x00 });
        const settings_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&settings_card_tile));
        const settings_card_pixels_width = SETTINGS_CARD_TILE_W;

        var settings_sfc = z2d.Surface{ .image_surface_argb = .{
            .buf = &settings_card_tile,
            .width = @intCast(SETTINGS_CARD_TILE_W),
            .height = @intCast(SETTINGS_CARD_TILE_H),
        } };
        var settings_ctx = z2d.Context.init(io, allocator, &settings_sfc);
        defer settings_ctx.deinit();

        const settings_card_h: f64 = @floatFromInt(SETTINGS_CARD_TILE_H);
        const settings_card_w: f64 = @floatFromInt(SETTINGS_CARD_TILE_W);
        widgets.drawCard(&settings_ctx, 0.0, 0.0, settings_card_w, settings_card_h, CARD_R, bg, CARD_ALPHA) catch {};

        const atl = atlas.getAtlas(.regular, 28.0);
        const TRI_W: f64 = 16.0;
        const TRI_H: f64 = 14.0;
        const TEXT_PAD_L: f64 = 16.0;

        {
            const row1_baseline: f64 = 28.0;

            const tri1_cy: f64 = row1_baseline + 14.0;
            widgets.drawTriangle(&settings_ctx, TEXT_PAD_L + TRI_W / 2.0, tri1_cy, TRI_W, TRI_H, .down, .filled, accent, 0.0) catch {};

            const tri1_right_x: f64 = settings_card_w - TEXT_PAD_L - TRI_W;
            widgets.drawTriangle(&settings_ctx, tri1_right_x + TRI_W / 2.0, tri1_cy, TRI_W, TRI_H, .up, .filled, accent, 0.0) catch {};

            const mode_label: []const u8 = scaleModeLabel(settings_scale_mode);
            var row1_buf: [32]u8 = undefined;
            const row1_text = std.fmt.bufPrint(&row1_buf, "Scaling: {s}", .{mode_label}) catch "Scaling: Fit";
            const row1_text_w = atlas.measureText(atl, row1_text);
            const row1_text_x: f64 = (settings_card_w - row1_text_w) / 2.0;
            atlas.drawTextUpright(atl, settings_pixels, settings_card_pixels_width, row1_text, @floatCast(row1_text_x), @floatCast(row1_baseline), fg);
        }

        {
            const row2_baseline: f64 = 76.0;
            if (settings_scale_mode != .stretch) {
                const tri2_cy: f64 = row2_baseline + 14.0;
                widgets.drawTriangle(&settings_ctx, TEXT_PAD_L, tri2_cy, TRI_H, TRI_W, .left, .filled, accent, 0.0) catch {};

                const tri2_right_x: f64 = settings_card_w - TEXT_PAD_L - TRI_H;
                widgets.drawTriangle(&settings_ctx, tri2_right_x, tri2_cy, TRI_H, TRI_W, .right, .filled, accent, 0.0) catch {};
            }

            var row2_buf: [96]u8 = undefined;
            const row2_text = std.fmt.bufPrint(&row2_buf, "Overlay: {s}", .{settings_overlay_label}) catch "Overlay: ?";
            const row2_text_w = atlas.measureText(atl, row2_text);
            const row2_text_x: f64 = (settings_card_w - row2_text_w) / 2.0;
            atlas.drawTextUpright(atl, settings_pixels, settings_card_pixels_width, row2_text, @floatCast(row2_text_x), @floatCast(row2_baseline), fg);
        }

        {
            const row3_baseline: f64 = 150.0;
            const CIRCLE_R: f64 = 16.0;
            const CIRCLE_D: f64 = 32.0;
            const CIRCLE_GAP: f64 = 6.0;
            const DESC_GAP: f64 = 18.0;
            const MARGIN_R: f64 = 12.0;
            const back_w = atlas.measureText(atl, "Back");
            const apply_w = atlas.measureText(atl, "Apply");
            const group_b_w = CIRCLE_D + CIRCLE_GAP + back_w;
            const group_a_w = CIRCLE_D + CIRCLE_GAP + apply_w;
            const hints_total_w = group_a_w + DESC_GAP + group_b_w;
            const hints_x_start = settings_card_w - MARGIN_R - hints_total_w;

            {
                const b_cx = hints_x_start + group_a_w + DESC_GAP + CIRCLE_R;
                const b_cy = row3_baseline + 18.0;

                widgets.drawControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, b_cx - CIRCLE_R - (-1.0), b_cy, "B", "Back", .circle, .outlined, .tile, 14.0, 0.0, fg, bg) catch {};
            }

            {
                const a_cx = hints_x_start + CIRCLE_R;
                const a_cy = row3_baseline + 18.0;
                widgets.drawControllerHint(
                    &settings_ctx,
                    settings_pixels,
                    settings_card_pixels_width,
                    a_cx - CIRCLE_R - (-1.0),
                    a_cy,
                    "A",
                    "Apply",
                    .circle,
                    .filled,
                    .tile,
                    14.0,
                    0.0,
                    accent,
                    ui.accentTextColour(accent, bg, fg),
                ) catch {};
            }
        }

        // Publish readiness only after drawing completes.
        settings_card_tile_ready = true;
    }
}

/// Renders a badge glyph into module-owned storage; failed drawing leaves readiness false and preserves the prior glyph.
pub fn renderFfBadgeTile(
    io: std.Io,
    allocator: std.mem.Allocator,
    glyph: []const u8,
    bg: u32,
    fg: u32,
    accent: u32,
) void {
    var drew_ok = true;

    @memset(&ff_badge_tile, .{ .b = 0x00, .g = 0x00, .r = 0x00, .a = 0x00 });

    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&ff_badge_tile));

    var sfc = z2d.Surface{ .image_surface_argb = .{
        .buf = &ff_badge_tile,
        .width = FF_BADGE_W,
        .height = BADGE_H,
    } };
    var ctx = z2d.Context.init(io, allocator, &sfc);
    defer ctx.deinit();

    widgets.drawBadge(&ctx, 0.0, 0.0, @floatFromInt(FF_BADGE_W), @floatFromInt(BADGE_H), accent, CARD_ALPHA, .filled, 0.0) catch {
        drew_ok = false;
    };

    const atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE);
    const f = atlas.getGlyph(atl, 'F') orelse {
        commitFfBadgeRender(glyph, false);
        return;
    };
    const text_x: f64 = (@as(f64, @floatFromInt(FF_BADGE_W)) - @as(f64, atlas.measureText(atl, glyph))) / 2.0;
    const text_y: f64 = (@as(f64, @floatFromInt(BADGE_H)) - @as(f64, f.bitmap_h)) / 2.0 + @as(f64, f.bearing_y);
    atlas.drawTextUpright(atl, pixels, FF_BADGE_W, glyph, @floatCast(text_x), @floatCast(text_y), ui.accentTextColour(accent, bg, fg));

    commitFfBadgeRender(glyph, drew_ok);
}

test "FF badge lifecycle preserves failed state and retries" {
    const old_ready = ff_badge_tile_ready;
    const old_glyph = ff_badge_last_glyph;
    defer {
        ff_badge_tile_ready = old_ready;
        ff_badge_last_glyph = old_glyph;
    }

    ff_badge_tile_ready = true;
    ff_badge_last_glyph = "old";
    commitFfBadgeRender("new", false);
    try std.testing.expect(!ff_badge_tile_ready);
    try std.testing.expectEqualStrings("old", ff_badge_last_glyph);

    try std.testing.expect(ffBadgeNeedsRender("new"));
    commitFfBadgeRender("new", true);
    try std.testing.expect(ff_badge_tile_ready);
    try std.testing.expectEqualStrings("new", ff_badge_last_glyph);
    try std.testing.expect(!ffBadgeNeedsRender("new"));
    try std.testing.expect(ffBadgeNeedsRender("other"));
}

test "triggerOsd: idle→appearing" {
    resetAnimState();
    card_tile_ready = true;

    triggerOsd(.volume, 50, 0, 1_000_000_000, 0);

    try std.testing.expectEqual(OsdType.volume, active_osd);
    try std.testing.expectEqual(OsdAnimState.appearing, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 0), anim_start_ns);
    try std.testing.expectEqual(@as(i64, 1_000_000_000), hide_at_ns);
    try std.testing.expectEqual(@as(u8, 50), osd_level_cache);
    try std.testing.expectEqual(@as(u8, 0), disc_num_cache);
    try std.testing.expectEqual(@as(bool, false), card_tile_ready);
}

test "triggerOsd: same-type update during visible" {
    resetAnimState();
    card_tile_ready = true;
    active_osd = .volume;
    anim_state = .visible;
    anim_start_ns = 0;
    hide_at_ns = 5_000_000_000;
    osd_level_cache = 50;

    triggerOsd(.volume, 75, 0, 2_000_000_000, 10_000_000_000);

    try std.testing.expectEqual(@as(u8, 75), osd_level_cache);
    try std.testing.expectEqual(@as(i64, 12_000_000_000), hide_at_ns);
    try std.testing.expectEqual(OsdAnimState.visible, anim_state);
    try std.testing.expectEqual(@as(bool, false), card_tile_ready);
}

test "triggerOsd: same-type update during appearing" {
    resetAnimState();
    card_tile_ready = true;
    active_osd = .volume;
    anim_state = .appearing;
    anim_start_ns = 0;
    hide_at_ns = 5_000_000_000;
    osd_level_cache = 50;

    triggerOsd(.volume, 30, 0, 1_000_000_000, 10_000_000_000);

    try std.testing.expectEqual(@as(u8, 30), osd_level_cache);
    try std.testing.expectEqual(@as(i64, 11_000_000_000), hide_at_ns);
    try std.testing.expectEqual(OsdAnimState.appearing, anim_state);
    try std.testing.expectEqual(@as(bool, false), card_tile_ready);
}

test "triggerOsd: same-type interrupt during dismissing" {
    resetAnimState();
    card_tile_ready = true;
    active_osd = .brightness;
    anim_state = .dismissing;
    anim_start_ns = 0;
    hide_at_ns = 50_000_000;
    osd_level_cache = 80;

    triggerOsd(.brightness, 80, 0, 1_000_000_000, 60_000_000);

    try std.testing.expectEqual(OsdAnimState.appearing, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 60_000_000), anim_start_ns);
    try std.testing.expectEqual(@as(i64, 1_060_000_000), hide_at_ns);
    try std.testing.expectEqual(@as(bool, false), card_tile_ready);
}

test "triggerOsd: different-type replacement" {
    resetAnimState();
    card_tile_ready = true;
    active_osd = .volume;
    anim_state = .visible;
    anim_start_ns = 0;
    hide_at_ns = 5_000_000_000;
    osd_level_cache = 50;

    triggerOsd(.brightness, 60, 0, 1_000_000_000, 50_000_000);

    try std.testing.expectEqual(OsdType.brightness, active_osd);
    try std.testing.expectEqual(OsdAnimState.appearing, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 50_000_000), anim_start_ns);
    try std.testing.expectEqual(@as(bool, false), card_tile_ready);
}

test "triggerOsd: disc type trigger" {
    resetAnimState();
    card_tile_ready = true;

    triggerOsd(.disc, 0, 3, 1_000_000_000, 0);

    try std.testing.expectEqual(OsdType.disc, active_osd);
    try std.testing.expectEqual(@as(u8, 3), disc_num_cache);
    try std.testing.expectEqual(OsdAnimState.appearing, anim_state);
    try std.testing.expectEqual(@as(i64, 0), anim_start_ns);
    try std.testing.expectEqual(@as(bool, false), card_tile_ready);
}

test "triggerOsd: warning type trigger" {
    resetAnimState();
    card_tile_ready = true;

    triggerOsd(.warning, 10, 0, 10_000_000_000, 0);

    try std.testing.expectEqual(OsdType.warning, active_osd);
    try std.testing.expectEqual(@as(u8, 10), osd_level_cache);
    try std.testing.expectEqual(OsdAnimState.appearing, anim_state);
    try std.testing.expectEqual(@as(bool, false), card_tile_ready);
}

test "updateAnimState: appearing progress" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .appearing;
    anim_start_ns = 0;

    updateAnimState(60_000_000);

    try std.testing.expectEqual(OsdAnimState.appearing, anim_state);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), anim_t, 0.001);
}

test "updateAnimState: appearing→visible" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .appearing;
    anim_start_ns = 0;

    updateAnimState(ANIM_DURATION_NS + 1);

    try std.testing.expectEqual(OsdAnimState.visible, anim_state);
    try std.testing.expectEqual(@as(f32, 1.0), anim_t);
}

test "updateAnimState: visible→dismissing" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .visible;
    anim_start_ns = 0;
    hide_at_ns = 1_000_000_000;

    updateAnimState(2_000_000_000);

    try std.testing.expectEqual(OsdAnimState.dismissing, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 2_000_000_000), anim_start_ns);
}

test "updateAnimState: visible stays visible" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .visible;
    anim_start_ns = 0;
    hide_at_ns = 10_000_000_000;

    updateAnimState(5_000_000_000);

    try std.testing.expectEqual(OsdAnimState.visible, anim_state);
}

test "updateAnimState: visible warning countdown" {
    resetAnimState();
    strip_tile_ready = true;
    active_osd = .warning;
    anim_state = .visible;
    hide_at_ns = 10_000_000_000;
    osd_level_cache = 10;

    updateAnimState(5_000_000_000);

    try std.testing.expectEqual(@as(u8, 6), osd_level_cache);
    try std.testing.expectEqual(@as(bool, false), strip_tile_ready);
}

test "updateAnimState: visible warning zero remaining" {
    resetAnimState();
    strip_tile_ready = true;
    active_osd = .warning;
    anim_state = .visible;
    hide_at_ns = 10_000_000_000;
    osd_level_cache = 10;

    updateAnimState(10_000_000_001);

    try std.testing.expectEqual(OsdAnimState.dismissing, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 10_000_000_001), anim_start_ns);
}

test "updateAnimState: dismissing progress" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .dismissing;
    anim_start_ns = 0;

    updateAnimState(60_000_000);

    try std.testing.expectEqual(OsdAnimState.dismissing, anim_state);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), anim_t, 0.001);
}

test "updateAnimState: dismissing→idle" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .dismissing;
    anim_start_ns = 0;

    updateAnimState(ANIM_DURATION_NS + 1);

    try std.testing.expectEqual(OsdAnimState.idle, anim_state);
    try std.testing.expectEqual(OsdType.none, active_osd);
    try std.testing.expectEqual(@as(i64, 0), hide_at_ns);
}

test "updateAnimState: idle is no-op" {
    resetAnimState();

    updateAnimState(1_000_000_000);

    try std.testing.expectEqual(OsdAnimState.idle, anim_state);
    try std.testing.expectEqual(OsdType.none, active_osd);
}

test "getAnimatedCardY: appearing t=0 (off-screen)" {
    const result = getAnimatedCardY(0.0, true);
    try std.testing.expectEqual(CARD_Y_OFFSCREEN, result);
}

test "getAnimatedCardY: appearing t=1 (fully visible)" {
    const result = getAnimatedCardY(1.0, true);
    try std.testing.expectEqual(CARD_Y_FINAL, result);
}

test "getAnimatedCardY: appearing t=0.5 (cubic eased midpoint)" {
    const result = getAnimatedCardY(0.5, true);
    try std.testing.expectEqual(@as(u32, 387), result);
}

test "getAnimatedCardY: dismissing t=0 (start from visible)" {
    const result = getAnimatedCardY(0.0, false);
    try std.testing.expectEqual(CARD_Y_FINAL, result);
}

test "getAnimatedCardY: dismissing t=1 (fully off-screen)" {
    const result = getAnimatedCardY(1.0, false);
    try std.testing.expectEqual(CARD_Y_OFFSCREEN, result);
}

test "getAnimatedCardY: dismissing t=0.5 (cubic eased midpoint)" {
    const result = getAnimatedCardY(0.5, false);
    try std.testing.expectEqual(@as(u32, 552), result);
}

test "resetAnimState: from visible" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .visible;
    anim_t = 0.8;
    anim_start_ns = 1000;
    hide_at_ns = 5000;
    osd_level_cache = 75;
    disc_num_cache = 2;

    resetAnimState();

    try std.testing.expectEqual(OsdType.none, active_osd);
    try std.testing.expectEqual(OsdAnimState.idle, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 0), anim_start_ns);
    try std.testing.expectEqual(@as(i64, 0), hide_at_ns);
    try std.testing.expectEqual(@as(u8, 0), osd_level_cache);
    try std.testing.expectEqual(@as(u8, 0), disc_num_cache);
}

test "resetAnimState: from appearing" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .appearing;
    anim_t = 0.5;
    anim_start_ns = 1000;
    hide_at_ns = 5000;
    osd_level_cache = 75;
    disc_num_cache = 2;

    resetAnimState();

    try std.testing.expectEqual(OsdType.none, active_osd);
    try std.testing.expectEqual(OsdAnimState.idle, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 0), anim_start_ns);
    try std.testing.expectEqual(@as(i64, 0), hide_at_ns);
    try std.testing.expectEqual(@as(u8, 0), osd_level_cache);
    try std.testing.expectEqual(@as(u8, 0), disc_num_cache);
}

test "resetAnimState: from dismissing" {
    resetAnimState();
    active_osd = .volume;
    anim_state = .dismissing;
    anim_t = 0.3;
    anim_start_ns = 1000;
    hide_at_ns = 5000;
    osd_level_cache = 75;
    disc_num_cache = 2;

    resetAnimState();

    try std.testing.expectEqual(OsdType.none, active_osd);
    try std.testing.expectEqual(OsdAnimState.idle, anim_state);
    try std.testing.expectEqual(@as(f32, 0.0), anim_t);
    try std.testing.expectEqual(@as(i64, 0), anim_start_ns);
    try std.testing.expectEqual(@as(i64, 0), hide_at_ns);
    try std.testing.expectEqual(@as(u8, 0), osd_level_cache);
    try std.testing.expectEqual(@as(u8, 0), disc_num_cache);
}

test "scaleModeFromString: canonical values" {
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString("fit"));
    try std.testing.expectEqual(ScaleMode.integer, scaleModeFromString("integer"));
    try std.testing.expectEqual(ScaleMode.stretch, scaleModeFromString("stretch"));
}

test "scaleModeFromString: unknown junk defaults to fit" {
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString("banana"));
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString(""));
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString("STRETCH"));
}

test "scaleModeToString: round-trips all three values" {
    try std.testing.expectEqualStrings("fit", scaleModeToString(.fit));
    try std.testing.expectEqualStrings("integer", scaleModeToString(.integer));
    try std.testing.expectEqualStrings("stretch", scaleModeToString(.stretch));
}

test "scaleModeLabel: UI labels" {
    try std.testing.expectEqualStrings("Fit", scaleModeLabel(.fit));
    try std.testing.expectEqualStrings("Integer", scaleModeLabel(.integer));
    try std.testing.expectEqualStrings("Stretch", scaleModeLabel(.stretch));
}

test "scaleModeNext: cycles forward with wrap" {
    try std.testing.expectEqual(ScaleMode.integer, scaleModeNext(.fit));
    try std.testing.expectEqual(ScaleMode.stretch, scaleModeNext(.integer));
    try std.testing.expectEqual(ScaleMode.fit, scaleModeNext(.stretch));
}

test "scaleModePrev: cycles backward with wrap" {
    try std.testing.expectEqual(ScaleMode.stretch, scaleModePrev(.fit));
    try std.testing.expectEqual(ScaleMode.fit, scaleModePrev(.integer));
    try std.testing.expectEqual(ScaleMode.integer, scaleModePrev(.stretch));
}

test "isKnownScaleModeString: canonical values only" {
    try std.testing.expect(isKnownScaleModeString("fit"));
    try std.testing.expect(isKnownScaleModeString("integer"));
    try std.testing.expect(isKnownScaleModeString("stretch"));
    try std.testing.expect(!isKnownScaleModeString("banana"));
    try std.testing.expect(!isKnownScaleModeString(""));
}

test "clampOverlayIndexForMode: stretch preserves, fit/integer reset out-of-range" {
    try std.testing.expectEqual(@as(usize, 3), clampOverlayIndexForMode(.stretch, 3, 2));
    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.stretch, 0, 0));

    try std.testing.expectEqual(@as(usize, 2), clampOverlayIndexForMode(.fit, 2, 2));
    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.integer, 0, 2));

    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.fit, 3, 2));
    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.integer, 5, 1));
}

test "stripFilledSegments: floor boundaries with u16 widening (Pitfall 6)" {
    try std.testing.expectEqual(@as(u8, 0), stripFilledSegments(0));
    try std.testing.expectEqual(@as(u8, 0), stripFilledSegments(4));
    try std.testing.expectEqual(@as(u8, 0), stripFilledSegments(9));
    try std.testing.expectEqual(@as(u8, 1), stripFilledSegments(10));
    try std.testing.expectEqual(@as(u8, 5), stripFilledSegments(50));
    try std.testing.expectEqual(@as(u8, 9), stripFilledSegments(99));
    try std.testing.expectEqual(@as(u8, 10), stripFilledSegments(100));

    try std.testing.expectEqual(@as(u8, 10), stripFilledSegments(255));
}

test "getAnimatedStripY: appearing t=0 (off-screen)" {
    try std.testing.expectEqual(STRIP_Y_OFFSCREEN, getAnimatedStripY(0.0, true));
}

test "getAnimatedStripY: appearing t=1 (fully visible)" {
    try std.testing.expectEqual(STRIP_Y_FINAL, getAnimatedStripY(1.0, true));
}

test "getAnimatedStripY: appearing t=0.5 (cubic eased midpoint)" {
    try std.testing.expectEqual(@as(u32, 513), getAnimatedStripY(0.5, true));
}

test "getAnimatedStripY: dismissing t=0 (start from visible)" {
    try std.testing.expectEqual(STRIP_Y_FINAL, getAnimatedStripY(0.0, false));
}

test "getAnimatedStripY: dismissing t=1 (fully off-screen)" {
    try std.testing.expectEqual(STRIP_Y_OFFSCREEN, getAnimatedStripY(1.0, false));
}

test "activeOsdIsStrip: strip types true, others false" {
    resetAnimState();
    active_osd = .volume;
    try std.testing.expect(activeOsdIsStrip());
    active_osd = .brightness;
    try std.testing.expect(activeOsdIsStrip());
    active_osd = .disc;
    try std.testing.expect(activeOsdIsStrip());
    active_osd = .warning;
    try std.testing.expect(activeOsdIsStrip());
    active_osd = .hints;
    try std.testing.expect(!activeOsdIsStrip());
    active_osd = .settings;
    try std.testing.expect(!activeOsdIsStrip());
    active_osd = .none;
    try std.testing.expect(!activeOsdIsStrip());
}

test "HINTS_CARD geometry: bottom edge within margin (D-16)" {
    try std.testing.expect(HINTS_CARD_Y_FINAL + HINTS_CARD_H <= 560 - CARD_MARGIN_BOTTOM);
}
