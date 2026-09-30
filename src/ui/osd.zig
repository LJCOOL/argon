//! Owns OSD state, transitions, and tiles.

const std = @import("std");
const z2d = @import("z2d");
const atlas = @import("atlas");
const ui = @import("ui");
const widgets = @import("widgets");
const display_effect = @import("display_effect");
const input_map = @import("input_map");
/// Exposes integer UI geometry for OSD placement.
pub const Layout = @import("ui_layout");

test "layout tiles render each overlay class at native Flip and Brick sizes" {
    const cases = [_]struct { kind: CardType, flip_w: u32, flip_h: u32, brick_w: u32, brick_h: u32 }{
        .{ .kind = .volume, .flip_w = 752, .flip_h = 56, .brick_w = 1023, .brick_h = 84 },
        .{ .kind = .brightness, .flip_w = 752, .flip_h = 56, .brick_w = 1023, .brick_h = 84 },
        .{ .kind = .disc, .flip_w = 752, .flip_h = 56, .brick_w = 1023, .brick_h = 84 },
        .{ .kind = .warning, .flip_w = 752, .flip_h = 56, .brick_w = 1023, .brick_h = 84 },
        .{ .kind = .hints, .flip_w = 400, .flip_h = 272, .brick_w = 600, .brick_h = 408 },
        .{ .kind = .settings, .flip_w = 400, .flip_h = 224, .brick_w = 600, .brick_h = 336 },
    };
    for (cases) |case| {
        for ([_]Layout{ Layout.init(752, 560, null, 2), Layout.init(1024, 768, null, 3) }) |layout| {
            const tile = renderLayoutTile(std.testing.io, std.testing.allocator, layout, case.kind, 5, 0xff101010, 0xfff0f0f0, 0xffe94560);
            try std.testing.expectEqual(if (layout.scale == 2) case.flip_w else case.brick_w, tile.width);
            try std.testing.expectEqual(if (layout.scale == 2) case.flip_h else case.brick_h, tile.height);
            try std.testing.expect(tile.pixels.len >= @as(usize, tile.width) * tile.height);
            try std.testing.expect(std.mem.indexOfScalar(u8, std.mem.sliceAsBytes(tile.pixels[0 .. @as(usize, tile.width) * tile.height]), 0xff) != null);
        }
    }
}

test "Brick at two times uses viewport-width strip and returning to Flip redraws legacy tile" {
    const brick = Layout.init(1024, 768, 2, 3);
    const flip = Layout.init(752, 560, null, 2);
    try std.testing.expect(!usesLegacyFlipTiles(brick));
    const brick_tile = renderLayoutTile(std.testing.io, std.testing.allocator, brick, .volume, 80, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expectEqual(@as(u32, 1024), brick_tile.width);
    strip_tile_ready = false;
    const flip_tile = renderLayoutTile(std.testing.io, std.testing.allocator, flip, .volume, 80, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expectEqual(@as(u32, 752), flip_tile.width);
    try std.testing.expect(strip_tile_ready);
}

test "switching selected UI scale invalidates legacy OSD caches" {
    const flip = Layout.init(752, 560, null, 2);
    const smaller = Layout.init(752, 560, 1, 2);
    ensureLayout(flip);
    strip_tile_ready = true;
    hints_card_tile_ready = true;
    settings_card_tile_ready = true;
    ensureLayout(smaller);
    try std.testing.expect(!strip_tile_ready);
    try std.testing.expect(!hints_card_tile_ready);
    try std.testing.expect(!settings_card_tile_ready);
    ensureLayout(flip);
}

test "missing and invalid OSD preferences use device default scale" {
    for ([_]?u8{ null, 0, 4 }) |requested| {
        const brick = Layout.init(1024, 768, requested, 3);
        const tile = renderLayoutTile(std.testing.io, std.testing.allocator, brick, .volume, 50, 0xff101010, 0xfff0f0f0, 0xffe94560);
        try std.testing.expectEqual(@as(u8, 3), brick.scale);
        try std.testing.expectEqual(@as(u32, 1023), tile.width);
        try std.testing.expectEqual(@as(u32, 84), tile.height);
    }
}

test "layout overlay positions preserve Flip and fit centered Brick viewport" {
    const flip = Layout.init(752, 560, null, 2);
    const brick = Layout.init(1025, 769, null, 3);
    const flip_strip = layoutTilePosition(flip, .volume, 1, true);
    try std.testing.expectEqual(@as(u32, 0), flip_strip.x);
    try std.testing.expectEqual(@as(u32, 504), flip_strip.y);
    for ([_]CardType{ .volume, .brightness, .disc, .warning, .hints, .settings }) |kind| {
        const tile = renderLayoutTile(std.testing.io, std.testing.allocator, brick, kind, 5, 0xff101010, 0xfff0f0f0, 0xffe94560);
        const pos = layoutTilePosition(brick, kind, 1, true);
        try std.testing.expect(pos.x >= brick.origin_x);
        try std.testing.expect(pos.y >= brick.origin_y);
        try std.testing.expect(pos.x + tile.width <= brick.origin_x + brick.px(brick.viewport_width));
        try std.testing.expect(pos.y + tile.height <= brick.origin_y + brick.px(brick.viewport_height));
    }
}

test "Brick hotkey tile draws scaled vector key badges" {
    const brick = Layout.init(1024, 768, null, 3);
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, brick, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const pixel = tile.pixels[123 * tile.width + 39];
    try std.testing.expectEqual(ui.argbFromU32(0xffe94560), pixel);
}

test "Brick settings tile draws the selected row at native scale" {
    const previous = settings_focus;
    defer settings_focus = previous;
    settings_focus = .scaling;
    const brick = Layout.init(1024, 768, null, 3);
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, brick, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expectEqual(ui.argbFromU32(0xffe94560), tile.pixels[105 * tile.width + 45]);
}

/// Borrows rendered tile pixels and their dimensions.
pub const LayoutTile = struct {
    pixels: []const z2d.pixel.ARGB,
    width: u32,
    height: u32,
};

/// Identifies a tile position in physical pixels.
pub const TilePosition = struct { x: u32, y: u32 };

const TileLayoutKey = struct { scale: u8, width: u32, height: u32 };
var last_tile_layout: ?TileLayoutKey = null;

/// Applies layout changes and invalidates cached OSD tiles.
pub fn ensureLayout(layout: Layout) void {
    const next = TileLayoutKey{ .scale = layout.scale, .width = layout.viewport_width, .height = layout.viewport_height };
    if (last_tile_layout) |previous| {
        if (previous.scale != next.scale or previous.width != next.width or previous.height != next.height) invalidateThemeTiles();
    }
    last_tile_layout = next;
}

/// Reports whether the layout uses original Flip tile geometry.
pub fn usesLegacyFlipTiles(layout: Layout) bool {
    return layout.scale == 2 and layout.viewport_width == 376 and layout.viewport_height == 280;
}

/// Computes the animated tile position for the selected card.
pub fn layoutTilePosition(layout: Layout, kind: CardType, progress: f32, appearing: bool) TilePosition {
    const tile_width = if (kind == .hints or kind == .settings) layout.px(200) else layout.px(layout.viewport_width);
    const tile_height = if (kind == .hints) layout.px(136) else if (kind == .settings) layout.px(112) else layout.px(28);
    const bottom_margin = if (kind == .hints or kind == .settings) layout.px(40) else 0;
    const final_y = layout.origin_y + layout.px(layout.viewport_height) - bottom_margin - tile_height;
    const offscreen_y = layout.origin_y + layout.px(layout.viewport_height + 10);
    const eased = 1.0 - std.math.pow(f32, 1.0 - std.math.clamp(progress, 0.0, 1.0), 3.0);
    const fraction = if (appearing) 1.0 - eased else eased;
    return .{
        .x = layout.origin_x + (layout.px(layout.viewport_width) - tile_width) / 2,
        .y = final_y + @as(u32, @intFromFloat(@as(f32, @floatFromInt(offscreen_y - final_y)) * fraction)),
    };
}

var layout_strip_pixels: [1024 * 84]z2d.pixel.ARGB = undefined;
var layout_card_pixels: [600 * 408]z2d.pixel.ARGB = undefined;

/// Renders an OSD tile at the selected UI scale. Legacy Flip tiles stay byte-for-byte unchanged.
pub fn renderLayoutTile(io: std.Io, allocator: std.mem.Allocator, layout: Layout, kind: CardType, level: u8, bg: u32, fg: u32, accent: u32) LayoutTile {
    ensureLayout(layout);
    if (usesLegacyFlipTiles(layout)) {
        if (kind == .hints or kind == .settings) {
            renderCardTile(io, allocator, kind, level, bg, fg, accent);
            return if (kind == .hints)
                .{ .pixels = &hints_card_tile, .width = HINTS_CARD_TILE_W, .height = HINTS_CARD_TILE_H }
            else
                .{ .pixels = &settings_card_tile, .width = SETTINGS_CARD_TILE_W, .height = SETTINGS_CARD_TILE_H };
        }
        renderStripTile(io, allocator, kind, level, bg, fg, accent);
        return .{ .pixels = &strip_tile, .width = STRIP_W, .height = STRIP_H };
    }

    const scale: f64 = @floatFromInt(layout.scale);
    const width: u32 = if (kind == .hints or kind == .settings) layout.px(200) else layout.px(layout.viewport_width);
    const height: u32 = if (kind == .hints) layout.px(136) else if (kind == .settings) layout.px(112) else layout.px(28);
    const storage = if (kind == .hints or kind == .settings) layout_card_pixels[0 .. @as(usize, width) * height] else layout_strip_pixels[0 .. @as(usize, width) * height];
    @memset(storage, .{ .a = 0, .r = 0, .g = 0, .b = 0 });
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = storage, .width = @intCast(width), .height = @intCast(height) } };
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(storage));
    if (kind == .hints or kind == .settings) {
        widgets.drawCard(&ctx, 0, 0, @floatFromInt(width), @floatFromInt(height), 6 * scale, bg, CARD_ALPHA) catch {};
        const header = atlas.getAtlas(.bold, @floatCast(15 * scale));
        atlas.drawTextUpright(header, pixels, width, if (kind == .hints) "HOTKEYS" else "DISPLAY", @floatCast(12 * scale), @floatCast(6 * scale), fg);
        const body = atlas.getAtlas(.regular, @floatCast(14 * scale));
        if (kind == .hints) {
            const labels = [_][]const u8{ "Save states", "Brightness", "Change disc", "Settings", "Fast-forward" };
            const keys = [_][]const u8{ "X", "VOL", "SEL", "START", "R" };
            for (labels, keys, 0..) |label, key, index| {
                const y = (41.0 + @as(f64, @floatFromInt(index)) * 20.0) * scale;
                drawHotkeyRow(&ctx, pixels, width, 12 * scale, y, key, label, if (index == 0) .auxiliary else null, accent, ui.accentTextColour(accent, bg, fg), fg, layout.scale) catch {};
            }
        } else {
            const labels = [_][]const u8{ "Scaling", "Overlay", "Effect" };
            const values = [_][]const u8{ scaleModeLabel(settings_scale_mode), settingsOverlayValue(settings_scale_mode, settings_overlay_label), display_effect.label(settings_display_effect) };
            for (labels, values, 0..) |label, value, index| {
                const y = (32.0 + @as(f64, @floatFromInt(index)) * 24.0) * scale;
                const selected = switch (settings_focus) {
                    .scaling => index == 0,
                    .overlay => index == 1,
                    .effect => index == 2,
                };
                const disabled = index == 1 and settings_scale_mode == .stretch;
                if (selected) widgets.drawSelectedRow(&ctx, 12 * scale, (26.0 + @as(f64, @floatFromInt(index)) * 24.0) * scale, 176 * scale, 20 * scale, 3 * scale, accent) catch {};
                const text_color = if (selected) ui.accentTextColour(accent, bg, fg) else fg;
                atlas.drawTextUpright(body, pixels, width, label, @floatCast(16 * scale), @floatCast(y), text_color);
                var buf: [96]u8 = undefined;
                const fitted = fitSettingsValueText(body, value, 76 * scale, &buf);
                atlas.drawTextUpright(body, pixels, width, fitted, @floatCast(105 * scale), @floatCast(y), text_color);
                if (!disabled) {
                    const arrow_y = (36.0 + @as(f64, @floatFromInt(index)) * 24.0) * scale;
                    widgets.drawTriangle(&ctx, 100 * scale, arrow_y, 4 * scale, 6 * scale, .left, .filled, accent, 0) catch {};
                    widgets.drawTriangle(&ctx, 184 * scale, arrow_y, 4 * scale, 6 * scale, .right, .filled, accent, 0) catch {};
                }
            }
            widgets.drawControllerHintWithDescriptionColorScaled(&ctx, pixels, width, 83 * scale, 100 * scale, "B", "Cancel", .circle, .filled, 10, 0, fg, bg, fg, layout.scale) catch {};
            widgets.drawControllerHintWithDescriptionColorScaled(&ctx, pixels, width, 142 * scale, 100 * scale, "A", "Apply", .circle, .filled, 10, 0, accent, ui.accentTextColour(accent, bg, fg), fg, layout.scale) catch {};
        }
    } else {
        widgets.drawCard(&ctx, 0, 0, @floatFromInt(width), @floatFromInt(height), 0, bg, STRIP_BACKDROP_ALPHA) catch {};
        const header = atlas.getAtlas(.bold, @floatCast(15 * scale));
        var label: []const u8 = switch (kind) {
            .volume => "VOLUME",
            .brightness => "BRIGHTNESS",
            .warning => "AUTO POWER OFF",
            else => "DISC",
        };
        var disc_buf: [16]u8 = undefined;
        if (kind == .disc) label = std.fmt.bufPrint(&disc_buf, "DISC {d}", .{level}) catch "DISC";
        atlas.drawTextUpright(header, pixels, width, label, @floatCast(12 * scale), @floatCast(4 * scale), fg);
        if (kind != .disc) {
            const x = (12.0 + @as(f64, atlas.measureText(header, label)) / scale + 16.0) * scale;
            widgets.drawSegmentedBar(&ctx, x, 7 * scale, 5 * scale, 14 * scale, scale, @as(f64, @floatFromInt(if (kind == .warning) osd_level_cache else stripFilledSegments(level))) / 10.0, bg, accent, STRIP_BACKDROP_ALPHA) catch {};
        }
    }
    return .{ .pixels = storage, .width = width, .height = height };
}

/// Selects one supported display effect for launcher-facing settings.
pub const DisplayEffect = display_effect.DisplayEffect;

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

/// Hints card width (pixels).
pub const HINTS_CARD_W: u32 = 400;
/// Hints card height (pixels).
pub const HINTS_CARD_H: u32 = 272;
/// Hints card tile width (pixels).
pub const HINTS_CARD_TILE_W: u32 = HINTS_CARD_W;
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

/// Settings card width (pixels).
pub const SETTINGS_CARD_W: u32 = 400;
/// Settings card height (pixels).
pub const SETTINGS_CARD_H: u32 = 224;
/// Settings card tile width (pixels).
pub const SETTINGS_CARD_TILE_W: u32 = SETTINGS_CARD_W;
/// Settings card tile height (pixels).
pub const SETTINGS_CARD_TILE_H: u32 = SETTINGS_CARD_H;
/// Module-owned settings card pixels for compositing.
pub var settings_card_tile: [SETTINGS_CARD_TILE_W * SETTINGS_CARD_TILE_H]z2d.pixel.ARGB = undefined;
/// Settings card tile readiness flag for compositor use.
pub var settings_card_tile_ready: bool = false;
var settings_button_layout: input_map.ButtonLayout = .nintendo;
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

/// Selects the face-button convention shown by OSD cards.
pub fn setSettingsButtonLayout(layout: input_map.ButtonLayout) void {
    if (settings_button_layout == layout) return;
    settings_button_layout = layout;
    settings_card_tile_ready = false;
    hints_card_tile_ready = false;
}

fn drawHotkeyRow(ctx: *z2d.Context, pixels: []u32, width: u32, x: f64, cy: f64, key: []const u8, description: []const u8, face_action: ?input_map.Action, accent: u32, label_color: u32, foreground: u32, ui_scale: u8) !void {
    const scale = @as(f64, @floatFromInt(ui_scale)) / 2.0;
    const badge_font = atlas.getAtlas(.regular, @floatCast(14.0 * @as(f64, @floatFromInt(ui_scale))));
    const menu_width = @as(f64, atlas.measureText(badge_font, "MENU")) + 10.0 * scale;
    try widgets.drawControllerHintWithDescriptionColorScaled(ctx, pixels, width, x, cy, "MENU", "+", .rounded_rect, .filled, 10.0, 5.0, accent, label_color, foreground, ui_scale);
    const plus_width = @as(f64, atlas.measureText(badge_font, "+"));
    const key_x = x + menu_width + 14.0 * scale + plus_width;
    if (face_action) |action| {
        if (settings_button_layout == .playstation) {
            try widgets.drawPlayStationControllerHintScaled(ctx, pixels, width, key_x, cy, playStationGlyph(action), description, .circle, .filled, 10.0, 0.0, accent, label_color, foreground, ui_scale);
            return;
        }
    }
    try widgets.drawControllerHintWithDescriptionColorScaled(ctx, pixels, width, key_x, cy, key, description, if (face_action == null) .rounded_rect else .circle, .filled, 10.0, 5.0, accent, label_color, foreground, ui_scale);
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

test "settings card uses the approved expanded geometry" {
    try std.testing.expectEqual(@as(u32, 400), SETTINGS_CARD_TILE_W);
    try std.testing.expectEqual(@as(u32, 224), SETTINGS_CARD_TILE_H);
    try std.testing.expectEqual(@as(f64, 40.0), SETTINGS_ROW_H);
    try std.testing.expectEqual(@as(f64, 4.0), SETTINGS_ROW_GAP);
    try std.testing.expectEqual(@as(f64, 184.0), SETTINGS_FOOTER_BASELINE);
    try std.testing.expectEqual(CARD_W, @as(u32, 360));
    try std.testing.expectEqual(CARD_H, @as(u32, 120));
}

fn expectTilePixel(tile: []const z2d.pixel.ARGB, expected: z2d.pixel.ARGB) !void {
    for (tile) |pixel| {
        if (std.meta.eql(pixel, expected)) return;
    }
    return error.ExpectedTilePixelNotFound;
}

fn playStationGlyph(action: input_map.Action) widgets.PlayStationGlyph {
    return switch (action) {
        .confirm => .cross,
        .back => .circle,
        .secondary => .triangle,
        .auxiliary => .square,
    };
}

fn hasOpaqueHintsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) bool {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if (hints_card_tile[@as(usize, y) * HINTS_CARD_TILE_W + x].a == 0xff) return true;
        }
    }
    return false;
}

fn expectNoOpaqueHintsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) !void {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            try std.testing.expect(hints_card_tile[@as(usize, y) * HINTS_CARD_TILE_W + x].a != 0xff);
        }
    }
}

fn hasHintsPixelColor(color: z2d.pixel.ARGB, x_start: u32, x_end: u32, y_start: u32, y_end: u32) bool {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if (std.meta.eql(hints_card_tile[@as(usize, y) * HINTS_CARD_TILE_W + x], color)) return true;
        }
    }
    return false;
}

test "hints card uses the approved tile dimensions" {
    try std.testing.expectEqual(@as(u32, 400), HINTS_CARD_TILE_W);
    try std.testing.expectEqual(@as(u32, 272), HINTS_CARD_TILE_H);
}

test "hints card renders heading and five separated static rows" {
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    const row_y: u32 = 44;
    const row_h: u32 = 40;
    const row_gap: u32 = 4;
    try std.testing.expectEqual(@as(f64, 40.0), HINTS_ROW_H);
    try std.testing.expect(hasOpaqueHintsPixel(20, 220, 8, 38));
    var row: u32 = 0;
    while (row < 5) : (row += 1) {
        const y = row_y + row * (row_h + row_gap);
        try std.testing.expect(hasOpaqueHintsPixel(0, HINTS_CARD_TILE_W, y, y + row_h));
        if (row > 0) {
            const gap_start = y - row_gap;
            try expectNoOpaqueHintsPixel(0, HINTS_CARD_TILE_W, gap_start, y);
        }
    }
    try expectNoOpaqueHintsPixel(0, HINTS_CARD_TILE_W, 38, row_y);

    const last_row_bottom = row_y + 4 * (row_h + row_gap) + row_h;
    try std.testing.expectEqual(@as(u32, 12), HINTS_CARD_TILE_H - last_row_bottom);
}

test "hints card fills controller badges with the accent colour" {
    const accent = 0xffe94560;
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, accent);

    try std.testing.expectEqual(ui.argbFromU32(accent), hints_card_tile[60 * HINTS_CARD_TILE_W + 16]);
}

test "save state hotkey renders two separate badges" {
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const accent_pixel = ui.argbFromU32(0xffe94560);
    try std.testing.expect(std.meta.eql(hints_card_tile[60 * HINTS_CARD_TILE_W + 16], accent_pixel));
    try std.testing.expect(!std.meta.eql(hints_card_tile[60 * HINTS_CARD_TILE_W + 115], accent_pixel));
    try std.testing.expect(std.meta.eql(hints_card_tile[60 * HINTS_CARD_TILE_W + 145], accent_pixel));
}

test "hotkey face hint follows button layout" {
    const old_layout = settings_button_layout;
    defer setSettingsButtonLayout(old_layout);
    setSettingsButtonLayout(.nintendo);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    var nintendo: [HINTS_CARD_TILE_W * 40]z2d.pixel.ARGB = undefined;
    @memcpy(&nintendo, hints_card_tile[44 * HINTS_CARD_TILE_W .. 84 * HINTS_CARD_TILE_W]);
    hints_card_tile_ready = true;
    setSettingsButtonLayout(.playstation);
    try std.testing.expect(!hints_card_tile_ready);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(&nintendo), std.mem.sliceAsBytes(hints_card_tile[44 * HINTS_CARD_TILE_W .. 84 * HINTS_CARD_TILE_W])));
}

test "PlayStation save state hotkey draws square" {
    const old_layout = settings_button_layout;
    defer setSettingsButtonLayout(old_layout);
    setSettingsButtonLayout(.playstation);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const glyph_color = ui.argbFromU32(ui.accentTextColour(0xffe94560, 0xff101010, 0xfff0f0f0));
    var top_stroke_pixels: usize = 0;
    for (130..170) |x| top_stroke_pixels += @intFromBool(std.meta.eql(hints_card_tile[57 * HINTS_CARD_TILE_W + x], glyph_color));
    try std.testing.expect(top_stroke_pixels > 10);
}

test "hints card renders descriptions with the supplied foreground colour" {
    const foreground = 0xfff0f0f0;
    const accent = 0xffe94560;
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, foreground, accent);

    try std.testing.expect(hasHintsPixelColor(ui.argbFromU32(foreground), 70, 300, 44, 84));
    try std.testing.expectEqual(ui.argbFromU32(accent), hints_card_tile[60 * HINTS_CARD_TILE_W + 16]);
}

fn hasOpaqueSettingsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) bool {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if (settings_card_tile[@as(usize, y) * SETTINGS_CARD_TILE_W + x].a == 0xff) return true;
        }
    }
    return false;
}

fn expectNoOpaqueSettingsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) !void {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            try std.testing.expect(settings_card_tile[@as(usize, y) * SETTINGS_CARD_TILE_W + x].a != 0xff);
        }
    }
}

const SettingsOpaqueBounds = struct {
    left: u32,
    top: u32,
    right: u32,
    bottom: u32,
};

fn findOpaqueSettingsBounds(x_start: u32, x_end: u32, y_start: u32, y_end: u32) ?SettingsOpaqueBounds {
    var bounds: ?SettingsOpaqueBounds = null;
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if (settings_card_tile[@as(usize, y) * SETTINGS_CARD_TILE_W + x].a != 0xff) continue;
            if (bounds) |*value| {
                value.left = @min(value.left, x);
                value.top = @min(value.top, y);
                value.right = @max(value.right, x);
                value.bottom = @max(value.bottom, y);
            } else {
                bounds = .{ .left = x, .top = y, .right = x, .bottom = y };
            }
        }
    }
    return bounds;
}

fn hasSettingsPixelColor(color: z2d.pixel.ARGB, x_start: u32, x_end: u32, y_start: u32, y_end: u32) bool {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if (std.meta.eql(settings_card_tile[@as(usize, y) * SETTINGS_CARD_TILE_W + x], color)) return true;
        }
    }
    return false;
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

test "settings card exposes a three-row focus model" {
    try std.testing.expect(@hasDecl(@This(), "SettingsFocus"));
}

test "changing settings button layout invalidates its cached tile" {
    const old_layout = settings_button_layout;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_button_layout = old_layout;
        settings_card_tile_ready = old_ready;
    }

    settings_button_layout = .nintendo;
    settings_card_tile_ready = true;
    setSettingsButtonLayout(.playstation);

    try std.testing.expectEqual(input_map.ButtonLayout.playstation, settings_button_layout);
    try std.testing.expect(!settings_card_tile_ready);
}

test "settings focus moves vertically without wrapping" {
    try std.testing.expectEqual(SettingsFocus.scaling, moveSettingsFocus(.scaling, .up));
    try std.testing.expectEqual(SettingsFocus.overlay, moveSettingsFocus(.scaling, .down));
    try std.testing.expectEqual(SettingsFocus.scaling, moveSettingsFocus(.overlay, .up));
    try std.testing.expectEqual(SettingsFocus.effect, moveSettingsFocus(.overlay, .down));
}

test "settings input changes only the focused value" {
    const initial = SettingsNavigationState{
        .focus = .scaling,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 3,
        .effect = .off,
    };
    const scaling = applySettingsInput(initial, .right);
    try std.testing.expectEqual(SettingsFocus.scaling, scaling.focus);
    try std.testing.expectEqual(ScaleMode.integer, scaling.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), scaling.overlay_index);

    const overlay = applySettingsInput(.{
        .focus = .overlay,
        .scale_mode = .integer,
        .overlay_index = 0,
        .overlay_count = 3,
        .effect = .off,
    }, .right);
    try std.testing.expectEqual(SettingsFocus.overlay, overlay.focus);
    try std.testing.expectEqual(ScaleMode.integer, overlay.scale_mode);
    try std.testing.expectEqual(@as(usize, 1), overlay.overlay_index);

    const disabled = applySettingsInput(.{
        .focus = .overlay,
        .scale_mode = .stretch,
        .overlay_index = 2,
        .overlay_count = 3,
        .effect = .off,
    }, .left);
    try std.testing.expectEqual(ScaleMode.stretch, disabled.scale_mode);
    try std.testing.expectEqual(@as(usize, 2), disabled.overlay_index);
}

test "settings focus includes effect and clamps at both ends" {
    try std.testing.expectEqual(SettingsFocus.effect, moveSettingsFocus(.overlay, .down));
    try std.testing.expectEqual(SettingsFocus.effect, moveSettingsFocus(.effect, .down));
    try std.testing.expectEqual(SettingsFocus.overlay, moveSettingsFocus(.effect, .up));
    try std.testing.expectEqual(SettingsFocus.scaling, moveSettingsFocus(.scaling, .up));
}

test "settings input cycles only supported effect values" {
    const result = applySettingsInput(.{
        .focus = .effect,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 2,
        .effect = .off,
    }, .right);
    try std.testing.expectEqual(ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
    try std.testing.expectEqual(DisplayEffect.scanlines, result.effect);

    const lcd = applySettingsInput(.{
        .focus = .effect,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 2,
        .effect = .scanlines,
    }, .right);
    try std.testing.expectEqual(DisplayEffect.lcd, lcd.effect);

    const wrapped = applySettingsInput(.{
        .focus = .effect,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 2,
        .effect = .lcd,
    }, .right);
    try std.testing.expectEqual(DisplayEffect.off, wrapped.effect);
}

test "overlay index cycling wraps and handles empty choices" {
    try std.testing.expectEqual(@as(usize, 1), nextOverlayIndex(0, 3));
    try std.testing.expectEqual(@as(usize, 0), nextOverlayIndex(2, 3));
    try std.testing.expectEqual(@as(usize, 2), previousOverlayIndex(0, 3));
    try std.testing.expectEqual(@as(usize, 0), previousOverlayIndex(1, 3));
    try std.testing.expectEqual(@as(usize, 2), nextOverlayIndex(4, 3));
    try std.testing.expectEqual(@as(usize, 0), previousOverlayIndex(4, 3));
    try std.testing.expectEqual(@as(usize, 0), nextOverlayIndex(4, 0));
    try std.testing.expectEqual(@as(usize, 0), previousOverlayIndex(4, 0));
}

test "changing settings focus invalidates only the settings tile" {
    const old_focus = settings_focus;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .scaling;
    settings_card_tile_ready = true;
    try std.testing.expect(setSettingsFocus(.overlay));
    try std.testing.expectEqual(SettingsFocus.overlay, settings_focus);
    try std.testing.expect(!settings_card_tile_ready);

    settings_card_tile_ready = true;
    try std.testing.expect(!setSettingsFocus(.overlay));
    try std.testing.expect(settings_card_tile_ready);
}

test "settings card highlights exactly the focused row" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";

    settings_focus = .scaling;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);
    const row_1_center: usize = @intFromFloat(SETTINGS_ROW_1_Y + SETTINGS_ROW_H / 2.0);
    const row_2_center: usize = @intFromFloat(SETTINGS_ROW_2_Y + SETTINGS_ROW_H / 2.0);
    const row_3_center: usize = @intFromFloat(SETTINGS_ROW_3_Y + SETTINGS_ROW_H / 2.0);
    try std.testing.expectEqual(ui.argbFromU32(accent), settings_card_tile[row_1_center * SETTINGS_CARD_TILE_W + 180]);
    try std.testing.expect(!std.meta.eql(ui.argbFromU32(accent), settings_card_tile[row_2_center * SETTINGS_CARD_TILE_W + 180]));
    try std.testing.expect(!std.meta.eql(ui.argbFromU32(accent), settings_card_tile[row_3_center * SETTINGS_CARD_TILE_W + 180]));

    settings_focus = .overlay;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);
    try std.testing.expect(!std.meta.eql(ui.argbFromU32(accent), settings_card_tile[row_1_center * SETTINGS_CARD_TILE_W + 180]));
    try std.testing.expectEqual(ui.argbFromU32(accent), settings_card_tile[row_2_center * SETTINGS_CARD_TILE_W + 180]);
    try std.testing.expect(!std.meta.eql(ui.argbFromU32(accent), settings_card_tile[row_3_center * SETTINGS_CARD_TILE_W + 180]));

    settings_focus = .effect;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);
    try std.testing.expect(!std.meta.eql(ui.argbFromU32(accent), settings_card_tile[row_1_center * SETTINGS_CARD_TILE_W + 180]));
    try std.testing.expect(!std.meta.eql(ui.argbFromU32(accent), settings_card_tile[row_2_center * SETTINGS_CARD_TILE_W + 180]));
    try std.testing.expectEqual(ui.argbFromU32(accent), settings_card_tile[row_3_center * SETTINGS_CARD_TILE_W + 180]);
}

test "settings card truncates long values within the value region" {
    const atl = atlas.getAtlas(.regular, 28.0);
    var buffer: [96]u8 = undefined;
    const value = fitSettingsValueText(atl, "an-overlay-name-that-does-not-fit", SETTINGS_VALUE_TEXT_W, &buffer);

    try std.testing.expect(std.mem.endsWith(u8, value, "..."));
    try std.testing.expect(@as(f64, atlas.measureText(atl, value)) <= SETTINGS_VALUE_TEXT_W);
    try std.testing.expectEqualStrings("Fit", fitSettingsValueText(atl, "Fit", 114.0, &buffer));
}

test "settings card keeps overlay visible but unavailable during stretch" {
    try std.testing.expectEqualStrings("Unavailable", settingsOverlayValue(.stretch, "bezel"));
    try std.testing.expectEqualStrings("None", settingsOverlayValue(.fit, "none"));
    try std.testing.expectEqualStrings("bezel", settingsOverlayValue(.integer, "bezel"));
}

test "settings overlay labels retain a truncated stem" {
    const old_label = settings_overlay_label;
    defer settings_overlay_label = old_label;

    setSettingsOverlayLabel("overlay-name-that-is-much-longer-than-the-settings-label-buffer-and-needs-truncation");

    try std.testing.expect(std.mem.endsWith(u8, settings_overlay_label, "..."));
    try std.testing.expect(settings_overlay_label.len <= settings_overlay_label_buf.len);
}

test "disabled settings text uses opaque readable colors" {
    const background = 0xff101010;
    const foreground = 0xfff0f0f0;
    const muted = mutedSettingsTextColour(foreground, background);

    try std.testing.expectEqual(@as(u8, 0xff), @as(u8, @truncate(muted >> 24)));
    try std.testing.expect(ui.contrastRatio(muted, background) >= 3.0);
}

test "settings card layout leaves room for footer controls" {
    try std.testing.expect(SETTINGS_ROW_3_Y + SETTINGS_ROW_H < SETTINGS_FOOTER_BASELINE);
    try std.testing.expect(SETTINGS_FOOTER_BASELINE + 34.0 <= @as(f64, @floatFromInt(SETTINGS_CARD_H)));
}

test "settings card keeps unselected row content inside each row" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .effect;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expect(hasOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_1_Y), @intFromFloat(SETTINGS_ROW_1_Y + SETTINGS_ROW_H)));
    try std.testing.expect(hasOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_2_Y), @intFromFloat(SETTINGS_ROW_2_Y + SETTINGS_ROW_H)));
    try expectNoOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_1_Y + SETTINGS_ROW_H), @intFromFloat(SETTINGS_ROW_2_Y));
    try expectNoOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_2_Y + SETTINGS_ROW_H), @intFromFloat(SETTINGS_ROW_3_Y));
}

test "settings card keeps display heading in the header band" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .scaling;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expect(hasOpaqueSettingsPixel(SETTINGS_HEADER_X, 180, 0, @intFromFloat(SETTINGS_ROW_1_Y)));
}

test "settings card reserves top padding above the display heading" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .effect;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    try expectNoOpaqueSettingsPixel(SETTINGS_HEADER_X, 180, 0, 8);
    try std.testing.expect(findOpaqueSettingsBounds(SETTINGS_HEADER_X, 180, 8, 38) != null);
}

test "settings card leaves breathing room below the display heading" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .effect;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    const heading = findOpaqueSettingsBounds(SETTINGS_HEADER_X, 180, 8, @intFromFloat(SETTINGS_ROW_1_Y)) orelse return error.ExpectedDisplayHeading;
    const row_top: u32 = @intFromFloat(SETTINGS_ROW_1_Y);
    try std.testing.expect(row_top > heading.bottom + 8);
}

test "settings display heading matches the volume typography scale" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .effect;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    const bounds = findOpaqueSettingsBounds(SETTINGS_HEADER_X, 180, 8, 38) orelse return error.ExpectedDisplayHeading;
    try std.testing.expect(bounds.right - bounds.left + 1 >= 118);
}

test "settings card places cancel left of apply" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .effect;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    const accent = 0xffe94560;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, accent);

    const footer_y: u32 = @intFromFloat(SETTINGS_FOOTER_BASELINE);
    try std.testing.expect(hasSettingsPixelColor(ui.argbFromU32(accent), 180, SETTINGS_CARD_TILE_W, footer_y, SETTINGS_CARD_TILE_H));
    try std.testing.expect(!hasSettingsPixelColor(ui.argbFromU32(accent), 0, 180, footer_y, SETTINGS_CARD_TILE_H));
}

test "settings card renders cancel hint filled" {
    const old_focus = settings_focus;
    const old_scale = settings_scale_mode;
    const old_effect = settings_display_effect;
    const old_label = settings_overlay_label;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_scale_mode = old_scale;
        settings_display_effect = old_effect;
        settings_overlay_label = old_label;
        settings_card_tile_ready = old_ready;
    }

    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;
    settings_focus = .effect;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);

    const atl = atlas.getAtlas(.regular, 28.0);
    const circle_r: f64 = 16.0;
    const circle_d: f64 = 32.0;
    const circle_gap: f64 = 6.0;
    const desc_gap: f64 = 18.0;
    const margin_r: f64 = 12.0;
    const cancel_w = atlas.measureText(atl, "Cancel");
    const apply_w = atlas.measureText(atl, "Apply");
    const group_b_w = circle_d + circle_gap + cancel_w;
    const group_a_w = circle_d + circle_gap + apply_w;
    const hints_total_w = group_a_w + desc_gap + group_b_w;
    const hints_x_start = @as(f64, @floatFromInt(SETTINGS_CARD_TILE_W)) - margin_r - hints_total_w;
    const cancel_center_x: usize = @intFromFloat(hints_x_start + circle_r);
    const cancel_center_y: usize = @intFromFloat(SETTINGS_FOOTER_BASELINE + 18.0);

    var foreground_pixels: usize = 0;
    for (0..33) |y_offset| {
        for (0..33) |x_offset| {
            const dx = @as(i32, @intCast(x_offset)) - 16;
            const dy = @as(i32, @intCast(y_offset)) - 16;
            if (dx * dx + dy * dy > 16 * 16) continue;
            const x = cancel_center_x + x_offset - 16;
            const y = cancel_center_y + y_offset - 16;
            if (std.meta.eql(settings_card_tile[y * SETTINGS_CARD_TILE_W + x], ui.argbFromU32(fg))) foreground_pixels += 1;
        }
    }
    try std.testing.expect(foreground_pixels > 500);
}

test "settings card renders PlayStation glyphs for apply and cancel" {
    const old_layout = settings_button_layout;
    defer setSettingsButtonLayout(old_layout);

    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;
    setSettingsButtonLayout(.playstation);
    settings_focus = .effect;
    settings_scale_mode = .fit;
    settings_display_effect = .off;
    settings_overlay_label = "None";
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);

    const atl = atlas.getAtlas(.regular, 28.0);
    const circle_r: f64 = 16.0;
    const circle_d: f64 = 32.0;
    const circle_gap: f64 = 6.0;
    const desc_gap: f64 = 18.0;
    const margin_r: f64 = 12.0;
    const cancel_w = atlas.measureText(atl, "Cancel");
    const apply_w = atlas.measureText(atl, "Apply");
    const group_b_w = circle_d + circle_gap + cancel_w;
    const group_a_w = circle_d + circle_gap + apply_w;
    const hints_total_w = group_a_w + desc_gap + group_b_w;
    const hints_x_start = @as(f64, @floatFromInt(SETTINGS_CARD_TILE_W)) - margin_r - hints_total_w;
    const cancel_center_x: usize = @intFromFloat(hints_x_start + circle_r);
    const apply_center_x: usize = @intFromFloat(hints_x_start + group_b_w + desc_gap + circle_r);
    const center_y: usize = @intFromFloat(SETTINGS_FOOTER_BASELINE + 18.0);

    try std.testing.expectEqual(ui.argbFromU32(fg), settings_card_tile[center_y * SETTINGS_CARD_TILE_W + cancel_center_x]);
    try std.testing.expectEqual(
        ui.argbFromU32(ui.accentTextColour(accent, bg, fg)),
        settings_card_tile[center_y * SETTINGS_CARD_TILE_W + apply_center_x],
    );
}

test "settings card opens focused on scaling" {
    const old_focus = settings_focus;
    const old_ready = settings_card_tile_ready;
    defer {
        settings_focus = old_focus;
        settings_card_tile_ready = old_ready;
    }

    settings_focus = .effect;
    settings_card_tile_ready = true;
    beginSettingsCard();
    const settings_focus_at_open = settings_focus;
    try std.testing.expectEqual(SettingsFocus.scaling, settings_focus_at_open);
    try std.testing.expect(!settings_card_tile_ready);
}

/// Resets settings focus and invalidates its tile when the settings card opens.
pub fn beginSettingsCard() void {
    settings_focus = .scaling;
    settings_card_tile_ready = false;
}

/// Selects the currently focused row in the settings card.
pub const SettingsFocus = enum { scaling, overlay, effect };

/// Selects vertical movement within the settings card.
pub const SettingsFocusDirection = enum { up, down };

/// Selected settings row.
pub var settings_focus: SettingsFocus = .scaling;

/// Identifies a directional input for the settings card.
pub const SettingsInput = enum { up, down, left, right };

/// Holds settings-card values while directional input is reduced.
pub const SettingsNavigationState = struct {
    /// Identifies the row receiving input.
    focus: SettingsFocus,
    /// Stores the current scaling choice.
    scale_mode: ScaleMode,
    /// Stores the selected one-based overlay index.
    overlay_index: usize,
    /// Stores the number of overlay choices including zero.
    overlay_count: usize,
    /// Stores the selected display effect.
    effect: DisplayEffect = .off,
};

/// Moves settings focus vertically and clamps at the first or last row.
pub fn moveSettingsFocus(focus: SettingsFocus, direction: SettingsFocusDirection) SettingsFocus {
    return switch (direction) {
        .up => switch (focus) {
            .scaling => .scaling,
            .overlay => .scaling,
            .effect => .overlay,
        },
        .down => switch (focus) {
            .scaling => .overlay,
            .overlay => .effect,
            .effect => .effect,
        },
    };
}

/// Applies one directional input without performing video or persistence side effects.
pub fn applySettingsInput(state: SettingsNavigationState, input: SettingsInput) SettingsNavigationState {
    var result = state;
    switch (input) {
        .up => result.focus = moveSettingsFocus(state.focus, .up),
        .down => result.focus = moveSettingsFocus(state.focus, .down),
        .left => switch (state.focus) {
            .scaling => result.scale_mode = scaleModePrev(state.scale_mode),
            .overlay => {
                if (state.scale_mode != .stretch) result.overlay_index = previousOverlayIndex(state.overlay_index, state.overlay_count);
            },
            .effect => result.effect = display_effect.previous(state.effect),
        },
        .right => switch (state.focus) {
            .scaling => result.scale_mode = scaleModeNext(state.scale_mode),
            .overlay => {
                if (state.scale_mode != .stretch) result.overlay_index = nextOverlayIndex(state.overlay_index, state.overlay_count);
            },
            .effect => result.effect = display_effect.next(state.effect),
        },
    }
    return result;
}

/// Selects the next one-based overlay index, wrapping through zero.
pub fn nextOverlayIndex(index: usize, count: usize) usize {
    if (count == 0) return 0;
    return (index + 1) % count;
}

/// Selects the previous one-based overlay index, wrapping through zero.
pub fn previousOverlayIndex(index: usize, count: usize) usize {
    if (count == 0) return 0;
    const normalized = index % count;
    return if (normalized == 0) count - 1 else normalized - 1;
}

/// Changes focus and invalidates the settings tile when the row changes.
pub fn setSettingsFocus(focus: SettingsFocus) bool {
    if (settings_focus == focus) return false;
    settings_focus = focus;
    settings_card_tile_ready = false;
    return true;
}

/// Stores an overlay stem, truncating long labels with an ellipsis.
pub fn setSettingsOverlayLabel(stem: []const u8) void {
    if (stem.len <= settings_overlay_label_buf.len) {
        @memcpy(settings_overlay_label_buf[0..stem.len], stem);
        settings_overlay_label = settings_overlay_label_buf[0..stem.len];
        return;
    }

    const suffix = "...";
    const prefix_end = previousUtf8Boundary(stem, settings_overlay_label_buf.len - suffix.len);
    @memcpy(settings_overlay_label_buf[0..prefix_end], stem[0..prefix_end]);
    @memcpy(settings_overlay_label_buf[prefix_end .. prefix_end + suffix.len], suffix);
    settings_overlay_label = settings_overlay_label_buf[0 .. prefix_end + suffix.len];
}

/// Selected settings scaling mode.
pub var settings_scale_mode: ScaleMode = .fit;
/// Selected display effect.
pub var settings_display_effect: DisplayEffect = .off;
/// Module-owned overlay label formatting buffer.
pub var settings_overlay_label_buf: [64]u8 = undefined;
/// Current overlay display label.
pub var settings_overlay_label: []const u8 = "None";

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

const SETTINGS_ROW_X: f64 = 12.0;
const SETTINGS_ROW_W: f64 = @as(f64, @floatFromInt(SETTINGS_CARD_W)) - 24.0;
const SETTINGS_ROW_H: f64 = 40.0;
const SETTINGS_ROW_R: f64 = 6.0;
const SETTINGS_TOP_PADDING: f64 = 8.0;
const SETTINGS_HEADER_H: f64 = 30.0;
const SETTINGS_HEADER_ROW_GAP: f64 = 6.0;
const SETTINGS_ROW_GAP: f64 = 4.0;
const SETTINGS_ROW_1_Y: f64 = SETTINGS_TOP_PADDING + SETTINGS_HEADER_H + SETTINGS_HEADER_ROW_GAP;
const SETTINGS_ROW_2_Y: f64 = SETTINGS_ROW_1_Y + SETTINGS_ROW_H + SETTINGS_ROW_GAP;
const SETTINGS_ROW_3_Y: f64 = SETTINGS_ROW_2_Y + SETTINGS_ROW_H + SETTINGS_ROW_GAP;
const SETTINGS_HEADER_X: f64 = 20.0;
const SETTINGS_LABEL_X: f64 = 28.0;
const SETTINGS_VALUE_TEXT_X: f64 = 198.0;
const SETTINGS_VALUE_TEXT_W: f64 = 154.0;
const SETTINGS_LEFT_ARROW_CX: f64 = 188.0;
const SETTINGS_RIGHT_ARROW_CX: f64 = 362.0;
const SETTINGS_ARROW_W: f64 = 12.0;
const SETTINGS_ARROW_H: f64 = 12.0;
const SETTINGS_FOOTER_BASELINE: f64 = 184.0;

const HINTS_ROW_X: f64 = SETTINGS_ROW_X;
const HINTS_ROW_W: f64 = @as(f64, @floatFromInt(HINTS_CARD_W)) - 24.0;
const HINTS_ROW_H: f64 = 40.0;
const HINTS_TOP_PADDING: f64 = SETTINGS_TOP_PADDING;
const HINTS_HEADER_H: f64 = SETTINGS_HEADER_H;
const HINTS_HEADER_ROW_GAP: f64 = SETTINGS_HEADER_ROW_GAP;
const HINTS_ROW_GAP: f64 = SETTINGS_ROW_GAP;
const HINTS_HEADER_X: f64 = SETTINGS_HEADER_X;
const HINTS_ROW_1_Y: f64 = HINTS_TOP_PADDING + HINTS_HEADER_H + HINTS_HEADER_ROW_GAP;

fn mutedSettingsTextColour(color: u32, background: u32) u32 {
    const red = (((color >> 16) & 0xff) * 3 + ((background >> 16) & 0xff) * 2) / 5;
    const green = (((color >> 8) & 0xff) * 3 + ((background >> 8) & 0xff) * 2) / 5;
    const blue = ((color & 0xff) * 3 + (background & 0xff) * 2) / 5;
    const muted = 0xff000000 | (red << 16) | (green << 8) | blue;
    return if (ui.contrastRatio(muted, background) >= 3.0) muted else (color | 0xff000000);
}

fn previousUtf8Boundary(text: []const u8, end: usize) usize {
    if (end == 0) return 0;
    var boundary = end - 1;
    while (boundary > 0 and (text[boundary] & 0xc0) == 0x80) : (boundary -= 1) {}
    return boundary;
}

fn fitSettingsValueText(atl: *const atlas.Atlas, text: []const u8, max_width: f64, buffer: []u8) []const u8 {
    if (max_width <= 0.0 or buffer.len < 3) return "";
    if (@as(f64, atlas.measureText(atl, text)) <= max_width) return text;

    const ellipsis = "...";
    if (@as(f64, atlas.measureText(atl, ellipsis)) > max_width) return "";

    var prefix_end = text.len;
    while (true) {
        const candidate_len = prefix_end + ellipsis.len;
        if (candidate_len <= buffer.len) {
            @memcpy(buffer[0..prefix_end], text[0..prefix_end]);
            @memcpy(buffer[prefix_end..candidate_len], ellipsis);
            const candidate = buffer[0..candidate_len];
            if (@as(f64, atlas.measureText(atl, candidate)) <= max_width) return candidate;
        }
        if (prefix_end == 0) break;
        prefix_end = previousUtf8Boundary(text, prefix_end);
    }
    return ellipsis;
}

fn settingsOverlayValue(mode: ScaleMode, label: []const u8) []const u8 {
    if (mode == .stretch) return "Unavailable";
    if (std.ascii.eqlIgnoreCase(label, "none")) return "None";
    return label;
}

fn centeredSettingsTextY(atl: *const atlas.Atlas, text: []const u8, box_y: f64, box_h: f64) f64 {
    var min_top: f64 = 0.0;
    var max_bottom: f64 = 0.0;
    var found_glyph = false;
    var i: usize = 0;
    while (i < text.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(text[i]) catch break;
        if (i + seq_len > text.len) break;
        const codepoint = std.unicode.utf8Decode(text[i .. i + seq_len]) catch break;
        i += seq_len;

        const glyph = atlas.getGlyph(atl, codepoint) orelse continue;
        if (glyph.bitmap_w == 0 or glyph.bitmap_h == 0) continue;
        const glyph_top: f64 = -@as(f64, @floatCast(glyph.bearing_y));
        const glyph_bottom = glyph_top + @as(f64, @floatFromInt(glyph.bitmap_h));
        if (!found_glyph) {
            min_top = glyph_top;
            max_bottom = glyph_bottom;
            found_glyph = true;
        } else {
            min_top = @min(min_top, glyph_top);
            max_bottom = @max(max_bottom, glyph_bottom);
        }
    }
    if (!found_glyph) return box_y;
    return box_y + (box_h - (max_bottom - min_top)) / 2.0 - min_top;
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
        var drew_ok = true;

        var hints_sfc = z2d.Surface{ .image_surface_argb = .{
            .buf = &hints_card_tile,
            .width = @intCast(HINTS_CARD_TILE_W),
            .height = @intCast(HINTS_CARD_TILE_H),
        } };
        var hints_ctx = z2d.Context.init(io, allocator, &hints_sfc);
        defer hints_ctx.deinit();

        const hints_card_h: f64 = @floatFromInt(HINTS_CARD_TILE_H);
        widgets.drawCard(&hints_ctx, 0.0, 0.0, @floatFromInt(HINTS_CARD_TILE_W), hints_card_h, CARD_R, bg, CARD_ALPHA) catch {
            drew_ok = false;
        };

        const entries = [_]struct { key: []const u8, label: []const u8 }{
            .{ .key = "X", .label = "Save states" },
            .{ .key = "VOL", .label = "Brightness" },
            .{ .key = "SEL", .label = "Change disc" },
            .{ .key = "START", .label = "Settings" },
            .{ .key = "R", .label = "Fast-forward" },
        };

        const header_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE);
        const badge_label_color = ui.accentTextColour(accent, bg, fg);
        const header_y = centeredSettingsTextY(header_atl, "HOTKEYS", HINTS_TOP_PADDING, HINTS_HEADER_H);
        atlas.drawTextUpright(header_atl, hints_pixels, hints_card_pixels_width, "HOTKEYS", @floatCast(HINTS_HEADER_X), @floatCast(header_y), fg);

        for (entries, 0..) |entry, i| {
            const row_y = HINTS_ROW_1_Y + @as(f64, @floatFromInt(i)) * (HINTS_ROW_H + HINTS_ROW_GAP);
            const y_center = row_y + HINTS_ROW_H / 2.0;
            const badge_x = HINTS_ROW_X;
            if (row_y + HINTS_ROW_H > hints_card_h) drew_ok = false;
            if (HINTS_ROW_W <= 0.0) drew_ok = false;
            drawHotkeyRow(&hints_ctx, hints_pixels, hints_card_pixels_width, badge_x, y_center, entry.key, entry.label, if (i == 0) .auxiliary else null, accent, badge_label_color, fg, 2) catch {
                drew_ok = false;
            };
        }

        // Publish readiness only after drawing completes.
        hints_card_tile_ready = drew_ok;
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
        const header_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE);
        const selected_text = ui.accentTextColour(accent, bg, fg);
        const overlay_disabled = settings_scale_mode == .stretch;

        const row_y = [_]f64{ SETTINGS_ROW_1_Y, SETTINGS_ROW_2_Y, SETTINGS_ROW_3_Y };
        const row_labels = [_][]const u8{ "Scaling", "Overlay", "Effect" };
        const row_selected = [_]bool{ settings_focus == .scaling, settings_focus == .overlay, settings_focus == .effect };
        const row_disabled = [_]bool{ false, overlay_disabled, false };
        const mode_value = scaleModeLabel(settings_scale_mode);
        const overlay_value = settingsOverlayValue(settings_scale_mode, settings_overlay_label);
        const effect_value = display_effect.label(settings_display_effect);
        const row_values = [_][]const u8{ mode_value, overlay_value, effect_value };

        for (row_y, row_selected) |y, selected| {
            if (selected) widgets.drawSelectedRow(&settings_ctx, SETTINGS_ROW_X, y, SETTINGS_ROW_W, SETTINGS_ROW_H, SETTINGS_ROW_R, accent) catch {};
        }

        const header_y = centeredSettingsTextY(header_atl, "DISPLAY", SETTINGS_TOP_PADDING, SETTINGS_HEADER_H);
        atlas.drawTextUpright(header_atl, settings_pixels, settings_card_pixels_width, "DISPLAY", @floatCast(SETTINGS_HEADER_X), @floatCast(header_y), fg);

        for (row_y, row_labels, row_selected, row_disabled, row_values) |y, label, selected, disabled, value| {
            const text_color = if (disabled)
                mutedSettingsTextColour(if (selected) selected_text else fg, if (selected) accent else bg)
            else if (selected)
                selected_text
            else
                fg;
            const arrow_color = if (selected) selected_text else accent;
            const text_y = centeredSettingsTextY(atl, label, y, SETTINGS_ROW_H);
            atlas.drawTextUpright(atl, settings_pixels, settings_card_pixels_width, label, @floatCast(SETTINGS_LABEL_X), @floatCast(text_y), text_color);

            var value_buf: [96]u8 = undefined;
            const display_value = fitSettingsValueText(atl, value, SETTINGS_VALUE_TEXT_W, &value_buf);
            const value_width = @as(f64, atlas.measureText(atl, display_value));
            const value_x = SETTINGS_VALUE_TEXT_X + (SETTINGS_VALUE_TEXT_W - value_width) / 2.0;
            const value_y = centeredSettingsTextY(atl, display_value, y, SETTINGS_ROW_H);
            atlas.drawTextUpright(atl, settings_pixels, settings_card_pixels_width, display_value, @floatCast(value_x), @floatCast(value_y), text_color);

            const arrow_cy = y + SETTINGS_ROW_H / 2.0;
            if (!disabled) {
                widgets.drawTriangle(&settings_ctx, SETTINGS_LEFT_ARROW_CX, arrow_cy, SETTINGS_ARROW_W, SETTINGS_ARROW_H, .left, .filled, arrow_color, 0.0) catch {};
                widgets.drawTriangle(&settings_ctx, SETTINGS_RIGHT_ARROW_CX, arrow_cy, SETTINGS_ARROW_W, SETTINGS_ARROW_H, .right, .filled, arrow_color, 0.0) catch {};
            }
        }

        {
            const circle_r: f64 = 16.0;
            const circle_d: f64 = 32.0;
            const circle_gap: f64 = 6.0;
            const desc_gap: f64 = 18.0;
            const margin_r: f64 = 12.0;
            const cancel_w = atlas.measureText(atl, "Cancel");
            const apply_w = atlas.measureText(atl, "Apply");
            const group_b_w = circle_d + circle_gap + cancel_w;
            const group_a_w = circle_d + circle_gap + apply_w;
            const hints_total_w = group_a_w + desc_gap + group_b_w;
            const hints_x_start = settings_card_w - margin_r - hints_total_w;

            const b_cx = hints_x_start + circle_r;
            const b_cy = SETTINGS_FOOTER_BASELINE + 18.0;
            if (settings_button_layout == .playstation) {
                widgets.drawPlayStationControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, b_cx - circle_r - (-1.0), b_cy, playStationGlyph(.back), "Cancel", .circle, .filled, .tile, 14.0, 0.0, fg, bg, fg) catch {};
            } else {
                widgets.drawControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, b_cx - circle_r - (-1.0), b_cy, input_map.label(settings_button_layout, .back), "Cancel", .circle, .filled, .tile, 14.0, 0.0, fg, bg) catch {};
            }

            const a_cx = hints_x_start + group_b_w + desc_gap + circle_r;
            const a_cy = SETTINGS_FOOTER_BASELINE + 18.0;
            if (settings_button_layout == .playstation) {
                widgets.drawPlayStationControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, a_cx - circle_r - (-1.0), a_cy, playStationGlyph(.confirm), "Apply", .circle, .filled, .tile, 14.0, 0.0, accent, selected_text, accent) catch {};
            } else {
                widgets.drawControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, a_cx - circle_r - (-1.0), a_cy, input_map.label(settings_button_layout, .confirm), "Apply", .circle, .filled, .tile, 14.0, 0.0, accent, selected_text) catch {};
            }
        }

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
