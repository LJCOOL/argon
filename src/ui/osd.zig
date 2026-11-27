//! Owns OSD state, transitions, and tiles.

const geometry_ops = @import("osd_geometry.zig");
const settings_ops = @import("osd_settings.zig");
const text_ops = @import("osd_settings_text.zig");
const retained_card = @import("retained_card.zig");
const std = @import("std");
const clock = @import("clock");
const easing = @import("easing");
const z2d = @import("z2d");
const atlas = @import("atlas");
const ui = @import("ui");
const widgets = @import("widgets");
const display_effect = @import("display_effect");
const input_map = @import("input_map");
/// Exposes integer UI geometry for OSD placement.
pub const Layout = @import("ui_layout");

/// Borrows rendered tile pixels and their dimensions.
pub const LayoutTile = struct {
    pixels: []const z2d.pixel.ARGB,
    width: u32,
    height: u32,
};

/// Identifies a tile position in physical pixels.
pub const TilePosition = geometry_ops.TilePosition;

const TileLayoutKey = struct { scale: u8, width: u32, height: u32 };

/// Holds public logical OSD values; pixel buffers stay module-level.
pub const OsdState = struct {
    /// Controller layout used for settings card hints.
    settings_button_layout: input_map.ButtonLayout = .nintendo,
    /// Stores the current DS layout selection.
    settings_ds_layout: DsLayout = .pip,
    /// Standard card tile readiness flag for compositor use.
    card_tile_ready: bool = false,
    /// Fast-forward badge tile readiness flag.
    ff_badge_tile_ready: bool = false,
    /// Last successfully rendered badge glyph.
    ff_badge_last_glyph: []const u8 = "",
    /// Hints card tile readiness flag.
    hints_card_tile_ready: bool = false,
    /// Settings card tile readiness flag.
    settings_card_tile_ready: bool = false,
    /// Volume and brightness strip tile readiness flag.
    strip_tile_ready: bool = false,
    /// Selected settings row.
    settings_focus: SettingsFocus = .scaling,
    /// Selected settings scaling mode.
    settings_scale_mode: ScaleMode = .fit,
    /// Selected display effect.
    settings_display_effect: DisplayEffect = .off,
    /// Identifies the system whose display effects are available.
    settings_system_tag: []const u8 = "",
    /// Names the effect the system offers besides Off.
    settings_native_effect: DisplayEffect = .off,
    /// Hides the settings card while the preview button remains held.
    settings_hidden: bool = false,
    /// Shows the overlay for the current mode when one exists.
    settings_overlay: bool = false,
    /// Reports whether the current mode has an overlay file.
    settings_overlay_available: bool = false,
    /// Stores the shared Fit and Stretch filter selection.
    /// Enables UI motion across the launcher and runner.
    animations_enabled: bool = true,
    /// Active OSD content type.
    active_osd: OsdType = .none,
    /// Current OSD animation phase.
    anim_state: OsdAnimState = .idle,
    /// Animation progress, from zero through one.
    anim_t: f32 = 0.0,
    /// Animation start timestamp (monotonic nanoseconds).
    anim_start_ns: i64 = 0,
    /// OSD hide deadline (monotonic nanoseconds).
    hide_at_ns: i64 = 0,
    /// Active OSD level or warning segment count.
    osd_level_cache: u8 = 0,
    /// Active disc number.
    disc_num_cache: u8 = 0,
    /// Shows the change-disc hotkey row on the hints card.
    hints_show_disc: bool = false,
    hints_show_cheats: bool = false,
    /// Names headphone output on the volume strip.
    headphone_volume: bool = false,
};

const Internal = struct {
    last_tile_layout: ?TileLayoutKey = null,
    background_alpha: u8 = CARD_ALPHA,
    settings_selection: SettingsSelection = .{},
    settings_frame_ns: i64 = 0,
};

var osd_state: OsdState = .{};
var internal: Internal = .{};

/// Discards a failed overlay primitive so one bad draw never drops the frame.
fn draw(result: anyerror!void) void {
    result catch {}; // best-effort: a failed overlay primitive must not drop the frame
}

/// Returns the single owner of logical OSD state; non-test code reads it and mutates through osd setters; tests may write directly.
pub fn get() *OsdState {
    return &osd_state;
}

/// Restores logical OSD state to defaults; pixel buffers keep stale contents until redrawn.
pub fn resetState() void {
    osd_state = .{};
    internal = .{};
    releaseSettingsRetained();
}

/// Applies layout changes and invalidates cached OSD tiles.
pub fn ensureLayout(layout: Layout) void {
    const next = TileLayoutKey{ .scale = layout.scale, .width = layout.viewport_width, .height = layout.viewport_height };
    if (internal.last_tile_layout) |previous| {
        if (previous.scale != next.scale or previous.width != next.width or previous.height != next.height) invalidateThemeTiles();
    }
    internal.last_tile_layout = next;
}

/// Reports whether the layout uses original Flip tile geometry.
pub const usesLegacyFlipTiles = geometry_ops.usesLegacyFlipTiles;

/// Computes the animated tile position for the selected card.
pub const layoutTilePosition = geometry_ops.layoutTilePosition;

var layout_strip_pixels: [1024 * 84]z2d.pixel.ARGB = undefined;
var layout_card_pixels: [840 * 468]z2d.pixel.ARGB = undefined;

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
    const width: u32 = if (kind == .settings) layout.px(280) else if (kind == .hints) layout.px(200) else layout.px(layout.viewport_width);
    const height: u32 = if (kind == .hints) layout.px(156) else if (kind == .settings) layout.px(156) else layout.px(28);
    const storage = if (kind == .hints or kind == .settings) layout_card_pixels[0 .. @as(usize, width) * height] else layout_strip_pixels[0 .. @as(usize, width) * height];
    if (kind == .settings) {
        // A steady frame leaves the tile untouched; hints share this storage, so repaint fully after them.
        if (!layout_card_holds_settings) if (settings_retained) |*retained| retained.forgetTile();
        layout_card_holds_settings = true;
        _ = renderSettingsInto(io, allocator, std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(storage)), width, height, scale / 2.0, layout.scale, bg, fg, accent);
        return .{ .pixels = storage, .width = width, .height = height };
    }
    if (kind == .hints) layout_card_holds_settings = false;
    @memset(storage, .{ .a = 0, .r = 0, .g = 0, .b = 0 });
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = storage, .width = @intCast(width), .height = @intCast(height) } };
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(storage));
    if (kind == .hints) {
        const top: f64 = hintsHiddenRows() * 20 * scale;
        draw(widgets.drawCard(&ctx, 0, top, @floatFromInt(width), @as(f64, @floatFromInt(height)) - top, 6 * scale, bg, internal.background_alpha));
        const header = atlas.getAtlas(.bold, @floatCast(15 * scale));
        atlas.drawTextUpright(header, pixels, width, "HOTKEYS", @floatCast(12 * scale), @floatCast(top + 6 * scale), fg);
        for (visibleHintEntries(), 0..) |entry, index| {
            const y = top + (41.0 + @as(f64, @floatFromInt(index)) * 20.0) * scale;
            draw(drawHotkeyRow(&ctx, pixels, width, 12 * scale, y, entry.key, entry.label, entry.face, fg, ui.accentTextColour(fg, bg, fg), fg, layout.scale));
        }
    } else {
        draw(widgets.drawCard(&ctx, 0, 0, @floatFromInt(width), @floatFromInt(height), 0, bg, internal.background_alpha));
        const header = atlas.getAtlas(.bold, @floatCast(15 * scale));
        var label: []const u8 = switch (kind) {
            .volume => volumeLabel(),
            .brightness => "BRIGHTNESS",
            .warning => "AUTO POWER OFF",
            .control_layout => controlLayoutLabel(level),
            else => "DISC",
        };
        var disc_buf: [16]u8 = undefined;
        if (kind == .disc) label = std.fmt.bufPrint(&disc_buf, "DISC {d}", .{level}) catch "DISC";
        atlas.drawTextUpright(header, pixels, width, label, @floatCast(12 * scale), @floatCast(4 * scale), fg);
        if (kind != .disc and kind != .control_layout) {
            const x = (12.0 + @as(f64, atlas.measureText(header, label)) / scale + 16.0) * scale;
            draw(widgets.drawSegmentedBar(&ctx, x, 7 * scale, 5 * scale, 14 * scale, scale, @as(f64, @floatFromInt(if (kind == .warning) osd_state.osd_level_cache else stripFilledSegments(level))) / 10.0, fg, accent, widgets.dim_slot_alpha));
        }
    }
    return .{ .pixels = storage, .width = width, .height = height };
}

/// Selects one supported display effect for launcher-facing settings.
pub const DisplayEffect = display_effect.DisplayEffect;

/// Selects the DS screen composition shown by the display card.
pub const DsLayout = settings_ops.DsLayout;

/// Standard OSD card width (pixels).
pub const CARD_W = geometry_ops.CARD_W;

/// Standard OSD card height (pixels).
pub const CARD_H = geometry_ops.CARD_H;

/// Standard card corner radius (pixels).
pub const CARD_R: f64 = ui.CARD_RADIUS;
/// Standard card alpha (0–255).
pub const CARD_ALPHA: u8 = 204;

/// Selects 90% tint for light runner backgrounds and 80% otherwise, invalidating tiles when opacity changes.
pub fn setRunnerBackgroundTint(bg: u32) void {
    const color = ui.argbFromU32(bg);
    const sum = @as(u32, color.r) + color.g + color.b;
    const next: u8 = if (sum >= 128 * 3) 230 else CARD_ALPHA;
    if (internal.background_alpha == next) return;
    internal.background_alpha = next;
    invalidateThemeTiles();
}
/// Card bottom margin (pixels).
pub const CARD_MARGIN_BOTTOM = geometry_ops.CARD_MARGIN_BOTTOM;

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
pub const CARD_TILE_W = geometry_ops.CARD_TILE_W;

/// Standard card tile height (pixels).
pub const CARD_TILE_H = geometry_ops.CARD_TILE_H;

/// Module-owned standard card pixels for compositing.
pub var card_tile: [CARD_TILE_W * CARD_TILE_H]z2d.pixel.ARGB = undefined;

/// Module-owned fast-forward badge pixels for compositing.
pub var ff_badge_tile: [FF_BADGE_W * BADGE_H]z2d.pixel.ARGB = undefined;

fn commitFfBadgeRender(glyph: []const u8, drew_ok: bool) void {
    // Preserve the old glyph when rendering fails.
    if (drew_ok) osd_state.ff_badge_last_glyph = glyph;
    osd_state.ff_badge_tile_ready = drew_ok;
}

/// Hints card width (pixels).
pub const HINTS_CARD_W = geometry_ops.HINTS_CARD_W;

/// Hints card height (pixels).
pub const HINTS_CARD_H = geometry_ops.HINTS_CARD_H;

/// Hints card tile width (pixels).
pub const HINTS_CARD_TILE_W = geometry_ops.HINTS_CARD_TILE_W;

/// Hints card tile height (pixels).
pub const HINTS_CARD_TILE_H = geometry_ops.HINTS_CARD_TILE_H;

/// Module-owned hints card pixels for compositing.
pub var hints_card_tile: [HINTS_CARD_TILE_W * HINTS_CARD_TILE_H]z2d.pixel.ARGB = undefined;
/// Final hints-card top coordinate (pixels).
pub const HINTS_CARD_Y_FINAL = geometry_ops.HINTS_CARD_Y_FINAL;

/// Off-screen hints-card top coordinate (pixels).
pub const HINTS_CARD_Y_OFFSCREEN = geometry_ops.HINTS_CARD_Y_OFFSCREEN;

/// Hints-card slide distance (pixels).
pub const HINTS_SLIDE_DISTANCE = geometry_ops.HINTS_SLIDE_DISTANCE;

/// Settings card width (pixels).
pub const SETTINGS_CARD_W = geometry_ops.SETTINGS_CARD_W;

/// Settings card height (pixels).
pub const SETTINGS_CARD_H = geometry_ops.SETTINGS_CARD_H;

/// Settings card tile width (pixels).
pub const SETTINGS_CARD_TILE_W = geometry_ops.SETTINGS_CARD_TILE_W;

/// Settings card tile height (pixels).
pub const SETTINGS_CARD_TILE_H = geometry_ops.SETTINGS_CARD_TILE_H;

/// Module-owned settings card pixels for compositing.
pub var settings_card_tile: [SETTINGS_CARD_TILE_W * SETTINGS_CARD_TILE_H]z2d.pixel.ARGB = undefined;
/// Final settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_FINAL = geometry_ops.SETTINGS_CARD_Y_FINAL;

/// Off-screen settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_OFFSCREEN = geometry_ops.SETTINGS_CARD_Y_OFFSCREEN;

/// Settings-card slide distance (pixels).
pub const SETTINGS_SLIDE_DISTANCE = geometry_ops.SETTINGS_SLIDE_DISTANCE;

/// Strip width (pixels).
pub const STRIP_W = geometry_ops.STRIP_W;

/// Strip height (pixels).
pub const STRIP_H = geometry_ops.STRIP_H;

/// Final strip top coordinate (pixels).
pub const STRIP_Y_FINAL = geometry_ops.STRIP_Y_FINAL;

/// Off-screen strip top coordinate (pixels).
pub const STRIP_Y_OFFSCREEN = geometry_ops.STRIP_Y_OFFSCREEN;

/// Strip slide distance (pixels).
pub const STRIP_SLIDE_DISTANCE = geometry_ops.STRIP_SLIDE_DISTANCE;

/// Strip backdrop alpha (0–255).
pub const STRIP_BACKDROP_ALPHA: u8 = CARD_ALPHA;

/// Module-owned strip pixels for compositing.
pub var strip_tile: [STRIP_W * STRIP_H]z2d.pixel.ARGB = undefined;

/// Clears every tile whose pixels depend on theme colours.
pub fn invalidateThemeTiles() void {
    osd_state.card_tile_ready = false;
    osd_state.ff_badge_tile_ready = false;
    osd_state.hints_card_tile_ready = false;
    osd_state.settings_card_tile_ready = false;
    osd_state.strip_tile_ready = false;
}

/// Marks the settings card tile stale so the next render redraws it.
pub fn invalidateSettingsCard() void {
    osd_state.settings_card_tile_ready = false;
}

/// Drops the fast-forward badge tile and its cached glyph.
pub fn resetFfBadge() void {
    osd_state.ff_badge_tile_ready = false;
    osd_state.ff_badge_last_glyph = "";
}

/// Enables or disables UI motion across the launcher and runner.
pub fn setAnimationsEnabled(enabled: bool) void {
    osd_state.animations_enabled = enabled;
}

/// Records the selected scale mode shown on the settings card.
pub fn setSettingsScaleMode(mode: ScaleMode) void {
    osd_state.settings_scale_mode = mode;
}

/// Records the selected DS layout shown on the settings card.
pub fn setSettingsDsLayout(layout: DsLayout) void {
    osd_state.settings_ds_layout = layout;
}

/// Records the selected display effect shown on the settings card.
pub fn setSettingsDisplayEffect(effect: DisplayEffect) void {
    osd_state.settings_display_effect = effect;
}

/// Records the settings system tag; assume the slice is not copied and outlives the card.
pub fn setSettingsSystemTag(tag: []const u8) void {
    osd_state.settings_system_tag = tag;
}

/// Records the effect the settings card offers besides Off.
pub fn setSettingsNativeEffect(effect: DisplayEffect) void {
    osd_state.settings_native_effect = effect;
}

/// Sets whether the settings card is hidden for preview.
pub fn setSettingsHidden(hidden: bool) void {
    osd_state.settings_hidden = hidden;
}

/// Stores the overlay choice and whether the current mode has an overlay file.
pub fn setSettingsOverlay(on: bool, available: bool) void {
    osd_state.settings_overlay = on;
    osd_state.settings_overlay_available = available;
}

/// Selects the face-button convention shown by OSD cards.
pub fn setSettingsButtonLayout(layout: input_map.ButtonLayout) void {
    if (osd_state.settings_button_layout == layout) return;
    osd_state.settings_button_layout = layout;
    osd_state.settings_card_tile_ready = false;
    osd_state.hints_card_tile_ready = false;
}

fn drawHotkeyRow(ctx: *z2d.Context, pixels: []u32, width: u32, x: f64, cy: f64, key: []const u8, description: []const u8, face_action: ?input_map.Action, badge_color: u32, label_color: u32, foreground: u32, ui_scale: u8) !void {
    const scale = @as(f64, @floatFromInt(ui_scale)) / 2.0;
    const badge_font = atlas.getAtlas(.regular, @floatCast(14.0 * @as(f64, @floatFromInt(ui_scale))));
    const menu_width = @as(f64, atlas.measureText(badge_font, "MENU")) + 10.0 * scale;
    try widgets.drawControllerHintWithDescriptionColorScaled(ctx, pixels, width, x, cy, "MENU", "+", .rounded_rect, .filled, 10.0, 5.0, badge_color, label_color, foreground, ui_scale);
    const plus_width = @as(f64, atlas.measureText(badge_font, "+"));
    const key_x = x + menu_width + 14.0 * scale + plus_width;
    if (face_action) |action| {
        if (osd_state.settings_button_layout == .playstation) {
            try widgets.drawPlayStationControllerHintScaled(ctx, pixels, width, key_x, cy, playStationGlyph(action), description, .circle, .filled, 10.0, 0.0, badge_color, label_color, foreground, ui_scale);
            return;
        }
    }
    try widgets.drawControllerHintWithDescriptionColorScaled(ctx, pixels, width, key_x, cy, key, description, if (face_action == null) .rounded_rect else .circle, .filled, 10.0, 5.0, badge_color, label_color, foreground, ui_scale);
}

fn playStationGlyph(action: input_map.Action) widgets.PlayStationGlyph {
    return switch (action) {
        .confirm => .cross,
        .back => .circle,
        .secondary => .triangle,
        .auxiliary => .square,
    };
}

/// Resets settings focus and invalidates its tile when the settings card opens.
pub fn beginSettingsCard() void {
    osd_state.settings_hidden = false;
    osd_state.settings_focus = .scaling;
    internal.settings_selection = .{};
    osd_state.settings_card_tile_ready = false;
    // Each open builds fresh pieces with the renderer's allocator.
    releaseSettingsRetained();
}

/// Selects the currently focused row in the settings card.
pub const SettingsFocus = settings_ops.SettingsFocus;

/// Selects vertical movement within the settings card.
pub const SettingsFocusDirection = settings_ops.SettingsFocusDirection;

/// Identifies a directional input for the settings card.
pub const SettingsInput = settings_ops.SettingsInput;

/// Holds settings-card values while directional input is reduced.
pub const SettingsNavigationState = settings_ops.SettingsNavigationState;

/// Moves settings focus vertically and clamps at the first or last row.
pub const moveSettingsFocus = settings_ops.moveSettingsFocus;
/// Returns visible settings rows for a system.
pub const settingsRowCount = settings_ops.settingsRowCount;

/// Applies one directional input without performing video or persistence side effects.
pub const applySettingsInput = settings_ops.applySettingsInput;

const SettingsSelection = struct {
    position: f64 = 0,
    start_position: f64 = 0,
    start_ns: i64 = 0,
    moving: bool = false,
};

const HintEntry = struct { key: []const u8, label: []const u8, face: ?input_map.Action = null, needs: Need = .always };
const Need = enum { always, disc, cheats };
const all_hint_entries = [_]HintEntry{
    .{ .key = "X", .label = "Save states", .face = .auxiliary },
    .{ .key = "B", .label = "Cheats", .face = .back, .needs = .cheats },
    .{ .key = "VOL", .label = "Brightness" },
    .{ .key = "SEL", .label = "Change disc", .needs = .disc },
    .{ .key = "START", .label = "Settings" },
    .{ .key = "R", .label = "Fast-forward" },
};

var visible_hint_buf: [all_hint_entries.len]HintEntry = undefined;

fn visibleHintEntries() []const HintEntry {
    var n: usize = 0;
    for (all_hint_entries) |entry| {
        const shown = switch (entry.needs) {
            .always => true,
            .disc => osd_state.hints_show_disc,
            .cheats => osd_state.hints_show_cheats,
        };
        if (!shown) continue;
        visible_hint_buf[n] = entry;
        n += 1;
    }
    return visible_hint_buf[0..n];
}

fn hintsHiddenRows() f64 {
    return @floatFromInt(all_hint_entries.len - visibleHintEntries().len);
}

/// Shows or hides the change-disc hint row; redraws the hints card only when visibility changes.
pub fn setDiscHintVisible(visible: bool) void {
    if (osd_state.hints_show_disc == visible) return;
    osd_state.hints_show_disc = visible;
    osd_state.hints_card_tile_ready = false;
}

/// Shows or hides the cheats hint row; redraws the hints card only when visibility changes.
pub fn setHintsShowCheats(show: bool) void {
    if (osd_state.hints_show_cheats == show) return;
    osd_state.hints_show_cheats = show;
    osd_state.hints_card_tile_ready = false;
}

/// Offsets the card so its last row sits above the footer; the tile fits four standard rows.
fn settingsCardTop(row_count: usize, row_step: f64, standard_step: f64) f64 {
    return @max(0, 4 * standard_step - @as(f64, @floatFromInt(row_count)) * row_step);
}

fn settingsSelectionPosition() f64 {
    return if (internal.settings_selection.moving) internal.settings_selection.position else @floatFromInt(@intFromEnum(osd_state.settings_focus));
}

fn advanceSettingsSelection(now_ns: i64) void {
    if (!osd_state.animations_enabled) {
        internal.settings_selection.moving = false;
        return;
    }
    if (!internal.settings_selection.moving) return;
    const progress = std.math.clamp(@as(f64, @floatFromInt(now_ns - internal.settings_selection.start_ns)) / 120_000_000.0, 0, 1);
    const target: f64 = @floatFromInt(@intFromEnum(osd_state.settings_focus));
    const eased = easing.easeOutCubic(progress);
    internal.settings_selection.position = internal.settings_selection.start_position + (target - internal.settings_selection.start_position) * eased;
    internal.settings_selection.moving = progress < 1;
    osd_state.settings_card_tile_ready = false;
}

fn setSettingsFocusAt(focus: SettingsFocus, now_ns: i64) bool {
    if (osd_state.settings_focus == focus) return false;
    advanceSettingsSelection(now_ns);
    const position = settingsSelectionPosition();
    internal.settings_selection = .{ .position = position, .start_position = position, .start_ns = now_ns, .moving = osd_state.animations_enabled };
    osd_state.settings_focus = focus;
    osd_state.settings_card_tile_ready = false;
    return true;
}

/// Animates focus changes from the current highlight position and invalidates the settings tile.
pub fn setSettingsFocus(focus: SettingsFocus) bool {
    return setSettingsFocusAt(focus, internal.settings_frame_ns);
}

/// Video scaling mode selection.
pub const ScaleMode = settings_ops.ScaleMode;

/// Reports whether display effects can draw for a mode and filter.
pub const effectsAvailable = settings_ops.effectsAvailable;

/// Selects pixel interpolation for Fit and Stretch.
pub const ScalingFilter = settings_ops.ScalingFilter;

/// Parses a mode string; unknown values return `.fit`.
pub const scaleModeFromString = settings_ops.scaleModeFromString;

/// Returns the persisted lowercase spelling for a mode.
pub const scaleModeToString = settings_ops.scaleModeToString;

/// Returns the display label for a mode.
pub const scaleModeLabel = settings_ops.scaleModeLabel;

/// Returns the next mode, wrapping from `.stretch` to `.fit`; skips `.overscale` unless allowed.
pub const scaleModeNext = settings_ops.scaleModeNext;

/// Returns the previous mode, wrapping from `.fit` to `.stretch`; skips `.overscale` unless allowed.
pub const scaleModePrev = settings_ops.scaleModePrev;

/// Reports whether a mode uses whole-pixel multiples: Integer or Overscale.
pub const isIntegerFamily = settings_ops.isIntegerFamily;
pub const overlayForMode = settings_ops.overlayForMode;

/// Replaces `.overscale` with `.integer` when the system has not opted in.
pub const resolveScaleMode = settings_ops.resolveScaleMode;

/// Reports whether the input exactly names a supported mode.
pub const isKnownScaleModeString = settings_ops.isKnownScaleModeString;

/// OSD card tile content selection.
pub const CardType = geometry_ops.CardType;

/// OSD animation phase selection.
pub const OsdAnimState = enum { idle, appearing, visible, dismissing, held_visible };

/// Active OSD content selection.
pub const OsdType = enum { none, volume, brightness, disc, warning, hints, settings, control_layout };

/// OSD animation duration (monotonic nanoseconds).
pub const ANIM_DURATION_NS: i64 = 120_000_000;

/// Card slide offset beyond screen height (pixels).
pub const SLIDE_OFFSET = geometry_ops.SLIDE_OFFSET;

/// Standard card off-screen top coordinate (pixels).
pub const CARD_Y_OFFSCREEN = geometry_ops.CARD_Y_OFFSCREEN;

/// Standard card final top coordinate (pixels).
pub const CARD_Y_FINAL = geometry_ops.CARD_Y_FINAL;

/// Standard card slide distance (pixels).
pub const SLIDE_DISTANCE = geometry_ops.SLIDE_DISTANCE;

/// Returns the current monotonic time in nanoseconds.
pub fn nowNs() i64 {
    return clock.monotonicNsSigned();
}

/// Changes the active OSD; leaving the Settings card frees its retained pieces.
fn setActiveOsd(next: OsdType) void {
    if (osd_state.active_osd == .settings and next != .settings) releaseSettingsRetained();
    osd_state.active_osd = next;
}

/// Starts or refreshes OSD state, updates caches, invalidates card and strip readiness, and re-anchors interrupted dismissal.
pub fn triggerOsd(osd_type: OsdType, level: u8, disc_num: u8, duration_ns: i64, now_ns: i64) void {
    const now = now_ns;
    if (osd_state.active_osd == osd_type) {
        osd_state.osd_level_cache = level;
        osd_state.disc_num_cache = disc_num;
        osd_state.hide_at_ns = now + duration_ns;

        if (osd_state.anim_state == .dismissing) {
            // Re-anchor interrupted dismissal at the current timestamp.
            osd_state.anim_state = if (osd_state.animations_enabled) .appearing else .visible;
            osd_state.anim_t = if (osd_state.animations_enabled) 0.0 else 1.0;
            osd_state.anim_start_ns = now;
        }
        osd_state.card_tile_ready = false;
        osd_state.strip_tile_ready = false;
        osd_state.hints_card_tile_ready = false;
        osd_state.settings_card_tile_ready = false;
        return;
    }

    setActiveOsd(osd_type);
    osd_state.osd_level_cache = level;
    osd_state.disc_num_cache = disc_num;
    osd_state.anim_state = if (osd_state.animations_enabled) .appearing else .visible;
    osd_state.anim_t = if (osd_state.animations_enabled) 0.0 else 1.0;
    osd_state.anim_start_ns = now;
    osd_state.hide_at_ns = now + duration_ns;
    osd_state.card_tile_ready = false;
    osd_state.strip_tile_ready = false;
    osd_state.hints_card_tile_ready = false;
    osd_state.settings_card_tile_ready = false;
}

/// Advances animation through visible states; warning segment changes invalidate strip readiness.
pub fn updateAnimState(now_ns: i64) void {
    internal.settings_frame_ns = now_ns;
    advanceSettingsSelection(now_ns);
    if (!osd_state.animations_enabled) {
        if (osd_state.anim_state == .appearing) {
            osd_state.anim_state = .visible;
            osd_state.anim_t = 1;
        }
        if (osd_state.anim_state == .dismissing) {
            osd_state.anim_state = .idle;
            setActiveOsd(.none);
            osd_state.hide_at_ns = 0;
        }
    }
    switch (osd_state.anim_state) {
        .appearing => {
            const elapsed = now_ns - osd_state.anim_start_ns;
            osd_state.anim_t = @min(1.0, @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(ANIM_DURATION_NS)));
            if (osd_state.anim_t >= 1.0) {
                osd_state.anim_state = .visible;
            }
        },
        .visible => {
            if (osd_state.active_osd == .warning) {
                const remaining_ns = osd_state.hide_at_ns - now_ns;
                const clamped_remaining = if (remaining_ns < 0) @as(i64, 0) else remaining_ns;
                const segments = @as(u8, @intCast(@min(@as(i64, 10), @max(0, @divFloor(clamped_remaining * 10, 10_000_000_000) + 1))));
                if (segments != osd_state.osd_level_cache) {
                    // Retile warning strip when its segment count changes.
                    osd_state.osd_level_cache = segments;
                    osd_state.strip_tile_ready = false;
                }
            }

            if (osd_state.active_osd == .hints) {
                osd_state.anim_state = .held_visible;
                osd_state.anim_t = 1.0;
                osd_state.hide_at_ns = 0;
                return;
            }

            if (osd_state.active_osd == .settings) {
                osd_state.anim_state = .held_visible;
                osd_state.anim_t = 1.0;
                osd_state.hide_at_ns = 0;
                return;
            }
            if (now_ns >= osd_state.hide_at_ns) {
                startDismissal(now_ns);
            }
        },
        .held_visible => {},
        .dismissing => {
            const elapsed = now_ns - osd_state.anim_start_ns;
            osd_state.anim_t = @min(1.0, @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(ANIM_DURATION_NS)));
            if (osd_state.anim_t >= 1.0) {
                osd_state.anim_state = .idle;
                setActiveOsd(.none);
                osd_state.hide_at_ns = 0;
            }
        },
        .idle => {},
    }
}

/// Returns a cubic-eased standard-card top coordinate for progress and direction.
pub const getAnimatedCardY = geometry_ops.getAnimatedCardY;

/// Returns a cubic-eased hints-card top coordinate for progress and direction.
pub const getAnimatedHintsCardY = geometry_ops.getAnimatedHintsCardY;

/// Returns a cubic-eased settings-card top coordinate for progress and direction.
pub const getAnimatedSettingsCardY = geometry_ops.getAnimatedSettingsCardY;

/// Returns a cubic-eased strip top coordinate for progress and direction.
pub const getAnimatedStripY = geometry_ops.getAnimatedStripY;

/// Reports whether active OSD content should be composited.
pub fn osdShouldRender() bool {
    return osd_state.active_osd != .none and !(osd_state.active_osd == .settings and osd_state.settings_hidden);
}

/// Maps active OSD type to tile content; `.none` falls back to volume.
pub fn getActiveCardType() CardType {
    return switch (osd_state.active_osd) {
        .volume => CardType.volume,
        .brightness => CardType.brightness,
        .disc => CardType.disc,
        .warning => CardType.warning,
        .hints => CardType.hints,
        .settings => CardType.settings,
        .control_layout => CardType.control_layout,
        .none => CardType.volume,
    };
}

/// Reports whether active OSD content uses a full-width strip.
pub fn activeOsdIsStrip() bool {
    return switch (osd_state.active_osd) {
        .volume, .brightness, .disc, .warning, .control_layout => true,
        else => false,
    };
}

/// Names the N64 control layout strip: level 0 is the D-pad, otherwise the stick.
pub fn controlLayoutLabel(level: u8) []const u8 {
    return if (level == 0) "DPAD" else "STICK";
}

/// Names the volume strip after the active audio output.
pub fn volumeLabel() []const u8 {
    return if (osd_state.headphone_volume) "HEADPHONE VOLUME" else "VOLUME";
}

/// Records whether volume applies to headphones and redraws the strip on change.
pub fn setHeadphoneVolume(headphones: bool) void {
    if (osd_state.headphone_volume == headphones) return;
    osd_state.headphone_volume = headphones;
    osd_state.strip_tile_ready = false;
}

/// Maps a percentage level to ten floor-rounded segments, capped at ten.
pub const stripFilledSegments = geometry_ops.stripFilledSegments;

const SETTINGS_ROW_X: f64 = 12.0;
const SETTINGS_ROW_W: f64 = @as(f64, @floatFromInt(SETTINGS_CARD_W)) - 24.0;
const SETTINGS_ROW_H: f64 = 44.0;
const SETTINGS_ROW_R: f64 = 6.0;
const SETTINGS_TOP_PADDING: f64 = 8.0;
const SETTINGS_HEADER_H: f64 = 30.0;
const SETTINGS_HEADER_ROW_GAP: f64 = 6.0;
const SETTINGS_ROW_GAP: f64 = 8.0;
const SETTINGS_ROW_1_Y: f64 = SETTINGS_TOP_PADDING + SETTINGS_HEADER_H + SETTINGS_HEADER_ROW_GAP;
const SETTINGS_ROW_2_Y: f64 = SETTINGS_ROW_1_Y + SETTINGS_ROW_H + SETTINGS_ROW_GAP;
const SETTINGS_ROW_3_Y: f64 = SETTINGS_ROW_2_Y + SETTINGS_ROW_H + SETTINGS_ROW_GAP;
const SETTINGS_ROW_4_Y: f64 = SETTINGS_ROW_3_Y + SETTINGS_ROW_H + SETTINGS_ROW_GAP;
const SETTINGS_HEADER_X: f64 = 20.0;
const SETTINGS_LABEL_X: f64 = 28.0;
const SETTINGS_VALUE_TEXT_X: f64 = 272.0;
const SETTINGS_VALUE_TEXT_W: f64 = 234.0;
const SETTINGS_LEFT_ARROW_CX: f64 = 256.0;
const SETTINGS_RIGHT_ARROW_CX: f64 = 516.0;
const SETTINGS_ARROW_W: f64 = 12.0;
const SETTINGS_ARROW_H: f64 = 12.0;
const SETTINGS_FOOTER_BASELINE: f64 = 264.0;

const HINTS_ROW_X: f64 = SETTINGS_ROW_X;
const HINTS_ROW_W: f64 = @as(f64, @floatFromInt(HINTS_CARD_W)) - 24.0;
const HINTS_ROW_H: f64 = 40.0;
const HINTS_TOP_PADDING: f64 = SETTINGS_TOP_PADDING;
const HINTS_HEADER_H: f64 = SETTINGS_HEADER_H;
const HINTS_HEADER_ROW_GAP: f64 = SETTINGS_HEADER_ROW_GAP;
const HINTS_ROW_GAP: f64 = 4.0;
const HINTS_HEADER_X: f64 = SETTINGS_HEADER_X;
const HINTS_ROW_1_Y: f64 = HINTS_TOP_PADDING + HINTS_HEADER_H + HINTS_HEADER_ROW_GAP;

const mutedSettingsTextColour = text_ops.mutedSettingsTextColour;

const fitSettingsValueText = text_ops.fitSettingsValueText;

const settingsOverlayValue = text_ops.settingsOverlayValue;
const settingsEffectValue = text_ops.settingsEffectValue;
const settingsOverlayRowDisabled = text_ops.settingsOverlayRowDisabled;

const centeredSettingsTextY = text_ops.centeredSettingsTextY;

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
    osd_state.ff_badge_tile_ready = false;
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
        .b = @intCast(@as(u32, bg_argb.b) * internal.background_alpha / 255),
        .g = @intCast(@as(u32, bg_argb.g) * internal.background_alpha / 255),
        .r = @intCast(@as(u32, bg_argb.r) * internal.background_alpha / 255),
        .a = internal.background_alpha,
    } });
    ui.fillPath(&ctx) catch {
        drew_ok = false;
    };

    const atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE);
    var label_text: []const u8 = "VOLUME";
    switch (card_type) {
        .volume => label_text = volumeLabel(),
        .brightness => label_text = "BRIGHTNESS",
        .disc => {
            var text_buf: [8]u8 = undefined;
            label_text = std.fmt.bufPrint(&text_buf, "DISC {d}", .{level}) catch "DISC ?";
        },
        .warning => label_text = "AUTO POWER OFF",
        .control_layout => label_text = controlLayoutLabel(level),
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
    const filled = if (card_type == .volume or card_type == .brightness) stripFilledSegments(level) else if (card_type == .warning) osd_state.osd_level_cache else 0;
    if (card_type == .volume or card_type == .brightness or card_type == .warning) {
        widgets.drawSegmentedBar(&ctx, cluster_x, 14.0, 10.0, 28.0, BAR_SEG_R, @as(f64, @floatFromInt(filled)) / 10.0, fg, accent, widgets.dim_slot_alpha) catch {
            drew_ok = false;
        };
    }

    // Publish readiness only after drawing completes.
    osd_state.strip_tile_ready = drew_ok;
}

/// Starts dismissal at `now_ns` unless idle, resetting progress and re-anchoring animation.
pub fn startDismissal(now_ns: i64) void {
    if (osd_state.anim_state == .idle) return;
    if (!osd_state.animations_enabled) {
        osd_state.anim_state = .idle;
        setActiveOsd(.none);
        osd_state.hide_at_ns = 0;
        osd_state.anim_t = 1;
        return;
    }
    osd_state.anim_state = .dismissing;
    osd_state.anim_t = 0.0;
    osd_state.anim_start_ns = now_ns;
}

/// Resets active OSD, animation, caches, glyph state, and tile readiness.
pub fn resetAnimState() void {
    internal.settings_selection = .{};
    internal.settings_frame_ns = 0;
    setActiveOsd(.none);
    osd_state.anim_state = .idle;
    osd_state.anim_t = 0.0;
    osd_state.anim_start_ns = 0;
    osd_state.hide_at_ns = 0;
    osd_state.osd_level_cache = 0;
    osd_state.disc_num_cache = 0;
    osd_state.hints_card_tile_ready = false;
    osd_state.strip_tile_ready = false;
    osd_state.settings_card_tile_ready = false;
    osd_state.ff_badge_tile_ready = false;
    osd_state.ff_badge_last_glyph = "";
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
        // Bottom-anchored card drops the space of hidden rows from its top.
        const top = hintsHiddenRows() * (HINTS_ROW_H + HINTS_ROW_GAP);
        widgets.drawCard(&hints_ctx, 0.0, top, @floatFromInt(HINTS_CARD_TILE_W), hints_card_h - top, CARD_R, bg, internal.background_alpha) catch {
            drew_ok = false;
        };

        const header_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE);
        const badge_label_color = ui.accentTextColour(fg, bg, fg);
        const header_y = centeredSettingsTextY(header_atl, "HOTKEYS", HINTS_TOP_PADDING + top, HINTS_HEADER_H);
        atlas.drawTextUpright(header_atl, hints_pixels, hints_card_pixels_width, "HOTKEYS", @floatCast(HINTS_HEADER_X), @floatCast(header_y), fg);

        for (visibleHintEntries(), 0..) |entry, i| {
            const row_y = HINTS_ROW_1_Y + top + @as(f64, @floatFromInt(i)) * (HINTS_ROW_H + HINTS_ROW_GAP);
            const y_center = row_y + HINTS_ROW_H / 2.0;
            const badge_x = HINTS_ROW_X;
            if (row_y + HINTS_ROW_H > hints_card_h) drew_ok = false;
            if (HINTS_ROW_W <= 0.0) drew_ok = false;
            drawHotkeyRow(&hints_ctx, hints_pixels, hints_card_pixels_width, badge_x, y_center, entry.key, entry.label, entry.face, fg, badge_label_color, fg, 2) catch {
                drew_ok = false;
            };
        }

        // Publish readiness only after drawing completes.
        osd_state.hints_card_tile_ready = drew_ok;
    } else if (card_type == .settings) {
        const settings_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&settings_card_tile));
        _ = renderSettingsInto(io, allocator, settings_pixels, SETTINGS_CARD_TILE_W, SETTINGS_CARD_TILE_H, 1.0, 2, bg, fg, accent);

        osd_state.settings_card_tile_ready = true;
    }
}

/// Draws the settings card at `k` times the Flip geometry (k = ui_scale / 2); k = 1 is the Flip card.
fn drawSettingsCard(settings_ctx: *z2d.Context, settings_pixels: []u32, settings_card_pixels_width: u32, card_height: u32, k: f64, ui_scale: u8, bg: u32, fg: u32, accent: u32) void {
    const is_ds = std.mem.eql(u8, osd_state.settings_system_tag, "DS");
    const row_count = settingsRowCount(osd_state.settings_system_tag, osd_state.settings_native_effect);
    const row_step_base: f64 = if (is_ds) 42 else SETTINGS_ROW_H + SETTINGS_ROW_GAP;
    const row_step = row_step_base * k;
    const row_height: f64 = (if (is_ds) 36 else SETTINGS_ROW_H) * k;
    // Bottom-anchored card drops the space of hidden rows from its top.
    const top = settingsCardTop(row_count, row_step_base, SETTINGS_ROW_H + SETTINGS_ROW_GAP) * k;
    const settings_card_h: f64 = @floatFromInt(card_height);
    const settings_card_w: f64 = @floatFromInt(settings_card_pixels_width);
    draw(widgets.drawCard(settings_ctx, 0.0, top, settings_card_w, settings_card_h - top, CARD_R * k, bg, internal.background_alpha));

    const row_atl = atlas.getAtlas(.regular, 28.0 * k);
    const header_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE * k);
    const selected_text = ui.accentTextColour(accent, bg, fg);
    const overlay_disabled = settingsOverlayRowDisabled(osd_state.settings_scale_mode, osd_state.settings_overlay_available);

    const row_labels = [_][]const u8{ "Screen size", "Overlay", "Effect", "DS layout" };
    const row_selected = [_]bool{ osd_state.settings_focus == .scaling, osd_state.settings_focus == .overlay, osd_state.settings_focus == .effect, osd_state.settings_focus == .ds_layout };
    const row_disabled = [_]bool{ false, overlay_disabled, !effectsAvailable(osd_state.settings_scale_mode), false };
    const mode_value = scaleModeLabel(osd_state.settings_scale_mode);
    const overlay_value = settingsOverlayValue(osd_state.settings_scale_mode, osd_state.settings_overlay_available, osd_state.settings_overlay);
    const effect_value = settingsEffectValue(osd_state.settings_scale_mode, osd_state.settings_display_effect);
    const row_values = [_][]const u8{ mode_value, overlay_value, effect_value, osd_state.settings_ds_layout.label() };

    const selection_y = top + SETTINGS_ROW_1_Y * k + settingsSelectionPosition() * row_step;
    draw(widgets.drawSelectedRow(settings_ctx, SETTINGS_ROW_X * k, selection_y, SETTINGS_ROW_W * k, row_height, SETTINGS_ROW_R * k, accent));

    const header_y = centeredSettingsTextY(header_atl, "DISPLAY", top + SETTINGS_TOP_PADDING * k, SETTINGS_HEADER_H * k);
    atlas.drawTextUpright(header_atl, settings_pixels, settings_card_pixels_width, "DISPLAY", @floatCast(SETTINGS_HEADER_X * k), @floatCast(header_y), fg);

    for (row_labels[0..row_count], row_selected[0..row_count], row_disabled[0..row_count], row_values[0..row_count], 0..) |label, selected, disabled, value, index| {
        const y = top + SETTINGS_ROW_1_Y * k + @as(f64, @floatFromInt(index)) * row_step;
        const text_color = if (disabled)
            mutedSettingsTextColour(if (selected) selected_text else fg, if (selected) accent else bg)
        else if (selected)
            selected_text
        else
            fg;
        const arrow_color = if (selected) selected_text else accent;
        const text_y = centeredSettingsTextY(row_atl, label, y, row_height);
        atlas.drawTextUpright(row_atl, settings_pixels, settings_card_pixels_width, label, @floatCast(SETTINGS_LABEL_X * k), @floatCast(text_y), text_color);

        var value_buf: [96]u8 = undefined;
        const display_value = fitSettingsValueText(row_atl, value, SETTINGS_VALUE_TEXT_W * k, &value_buf);
        const value_width = @as(f64, atlas.measureText(row_atl, display_value));
        const value_x = SETTINGS_VALUE_TEXT_X * k + (SETTINGS_VALUE_TEXT_W * k - value_width) / 2.0;
        const value_y = centeredSettingsTextY(row_atl, display_value, y, row_height);
        atlas.drawTextUpright(row_atl, settings_pixels, settings_card_pixels_width, display_value, @floatCast(value_x), @floatCast(value_y), text_color);

        const arrow_cy = y + row_height / 2.0;
        if (!disabled) {
            draw(widgets.drawTriangle(settings_ctx, SETTINGS_LEFT_ARROW_CX * k, arrow_cy, SETTINGS_ARROW_W * k, SETTINGS_ARROW_H * k, .left, .filled, arrow_color, 0.0));
            draw(widgets.drawTriangle(settings_ctx, SETTINGS_RIGHT_ARROW_CX * k, arrow_cy, SETTINGS_ARROW_W * k, SETTINGS_ARROW_H * k, .right, .filled, arrow_color, 0.0));
        }
    }

    drawSettingsFooter(settings_ctx, settings_pixels, settings_card_pixels_width, k, ui_scale, bg, fg, accent, osd_state.settings_button_layout);
}

/// Draws the Hide, Cancel and Apply hints along the bottom of the settings card.
fn drawSettingsFooter(ctx: *z2d.Context, pixels: []u32, width: u32, k: f64, ui_scale: u8, bg: u32, fg: u32, accent: u32, button_layout: input_map.ButtonLayout) void {
    const hint_cy = (SETTINGS_FOOTER_BASELINE + 18.0) * k;
    if (button_layout == .playstation) {
        draw(widgets.drawPlayStationControllerHintScaled(ctx, pixels, width, SETTINGS_LABEL_X * k, hint_cy, playStationGlyph(.auxiliary), "Hide", .circle, .filled, 14.0, 0.0, fg, bg, fg, ui_scale));
    } else {
        draw(widgets.drawControllerHintWithDescriptionColorScaled(ctx, pixels, width, SETTINGS_LABEL_X * k, hint_cy, input_map.label(button_layout, .auxiliary), "Hide", .circle, .filled, 14.0, 0.0, fg, bg, fg, ui_scale));
    }
    const circle_r: f64 = 16.0 * k;
    const circle_d: f64 = 32.0 * k;
    const circle_gap: f64 = 6.0 * k;
    const desc_gap: f64 = 18.0 * k;
    const margin_r: f64 = 12.0 * k;
    // Nudges each right-hand hint one Flip pixel right of its circle's left edge.
    const nudge: f64 = -1.0 * k;
    const atl = atlas.getAtlas(.regular, 28.0 * k);
    const selected_text = ui.accentTextColour(accent, bg, fg);
    const settings_card_w: f64 = @floatFromInt(width);
    const cancel_w = atlas.measureText(atl, "Cancel");
    const apply_w = atlas.measureText(atl, "Apply");
    const group_b_w = circle_d + circle_gap + cancel_w;
    const group_a_w = circle_d + circle_gap + apply_w;
    const hints_total_w = group_a_w + desc_gap + group_b_w;
    const hints_x_start = settings_card_w - margin_r - hints_total_w;

    const b_cx = hints_x_start + circle_r;
    if (button_layout == .playstation) {
        draw(widgets.drawPlayStationControllerHintScaled(ctx, pixels, width, b_cx - circle_r - nudge, hint_cy, playStationGlyph(.back), "Cancel", .circle, .filled, 14.0, 0.0, fg, bg, fg, ui_scale));
    } else {
        draw(widgets.drawControllerHintWithDescriptionColorScaled(ctx, pixels, width, b_cx - circle_r - nudge, hint_cy, input_map.label(button_layout, .back), "Cancel", .circle, .filled, 14.0, 0.0, fg, bg, fg, ui_scale));
    }

    const a_cx = hints_x_start + group_b_w + desc_gap + circle_r;
    if (button_layout == .playstation) {
        draw(widgets.drawPlayStationControllerHintScaled(ctx, pixels, width, a_cx - circle_r - nudge, hint_cy, playStationGlyph(.confirm), "Apply", .circle, .filled, 14.0, 0.0, accent, selected_text, accent, ui_scale));
    } else {
        draw(widgets.drawControllerHintWithDescriptionColorScaled(ctx, pixels, width, a_cx - circle_r - nudge, hint_cy, input_map.label(button_layout, .confirm), "Apply", .circle, .filled, 14.0, 0.0, accent, selected_text, accent, ui_scale));
    }
}

const SETTINGS_MAX_ROWS: u8 = 4;
/// Row slots hold text as ink; arrow slots, offset by this, hold the antialiased triangles.
const SETTINGS_ARROW_SLOT: u8 = SETTINGS_MAX_ROWS;

/// Per-frame geometry and state the Settings card draws; mirrors `drawSettingsCard`.
const SettingsLayout = struct {
    is_ds: bool,
    row_count: usize,
    row_step: f64,
    row_height: f64,
    top: f64,
    labels: [4][]const u8,
    selected: [4]bool,
    disabled: [4]bool,
    values: [4][]const u8,

    fn current(k: f64) SettingsLayout {
        const is_ds = std.mem.eql(u8, osd_state.settings_system_tag, "DS");
        const row_count = settingsRowCount(osd_state.settings_system_tag, osd_state.settings_native_effect);
        const row_step_base: f64 = if (is_ds) 42 else SETTINGS_ROW_H + SETTINGS_ROW_GAP;
        return .{
            .is_ds = is_ds,
            .row_count = row_count,
            .row_step = row_step_base * k,
            .row_height = (if (is_ds) 36 else SETTINGS_ROW_H) * k,
            .top = settingsCardTop(row_count, row_step_base, SETTINGS_ROW_H + SETTINGS_ROW_GAP) * k,
            .labels = .{ "Screen size", "Overlay", "Effect", "DS layout" },
            .selected = .{ osd_state.settings_focus == .scaling, osd_state.settings_focus == .overlay, osd_state.settings_focus == .effect, osd_state.settings_focus == .ds_layout },
            .disabled = .{ false, settingsOverlayRowDisabled(osd_state.settings_scale_mode, osd_state.settings_overlay_available), !effectsAvailable(osd_state.settings_scale_mode), false },
            .values = .{
                scaleModeLabel(osd_state.settings_scale_mode),
                settingsOverlayValue(osd_state.settings_scale_mode, osd_state.settings_overlay_available, osd_state.settings_overlay),
                settingsEffectValue(osd_state.settings_scale_mode, osd_state.settings_display_effect),
                osd_state.settings_ds_layout.label(),
            },
        };
    }

    fn rowY(self: SettingsLayout, k: f64, index: usize) f64 {
        return self.top + SETTINGS_ROW_1_Y * k + @as(f64, @floatFromInt(index)) * self.row_step;
    }
};

fn settingsRowColours(selected: bool, disabled: bool, bg: u32, fg: u32, accent: u32) struct { text: u32, arrow: u32 } {
    const selected_text = ui.accentTextColour(accent, bg, fg);
    const text = if (disabled)
        mutedSettingsTextColour(if (selected) selected_text else fg, if (selected) accent else bg)
    else if (selected)
        selected_text
    else
        fg;
    return .{ .text = text, .arrow = if (selected) selected_text else accent };
}

/// Settings card drawn from retained chrome, row, arrow and bar pieces; only pieces whose content changed are redrawn.
pub const SettingsRetained = struct {
    card: retained_card.RetainedCard(2 * SETTINGS_MAX_ROWS),
    /// Address of the tile last assembled into; any other buffer gets a full assemble.
    last_tile: usize = 0,

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) !SettingsRetained {
        var self: SettingsRetained = .{ .card = try retained_card.RetainedCard(2 * SETTINGS_MAX_ROWS).init(allocator, width, height) };
        for (0..SETTINGS_MAX_ROWS) |slot| self.card.setInk(retained_card.rowId(@intCast(slot)), true);
        return self;
    }

    /// Frees with the allocator given to `init`.
    pub fn deinit(self: *SettingsRetained, allocator: std.mem.Allocator) void {
        self.card.deinit(allocator);
    }

    /// Forces the next `render` to rewrite the whole tile, for when something else drew into it.
    pub fn forgetTile(self: *SettingsRetained) void {
        self.last_tile = 0;
    }

    /// Updates changed pieces and assembles them into `tile`. Returns true when `tile` changed.
    /// Reads the same state as `drawSettingsCard` and matches its output.
    pub fn render(self: *SettingsRetained, io: std.Io, allocator: std.mem.Allocator, tile: []u32, width: u32, height: u32, k: f64, ui_scale: u8, bg: u32, fg: u32, accent: u32) bool {
        std.debug.assert(tile.len >= @as(usize, width) * height);
        if (width != self.card.width or height != self.card.height) {
            const piece_allocator = self.card.allocator;
            const fresh = SettingsRetained.init(piece_allocator, width, height) catch {
                std.log.err("osd: settings card rebuild for {d}x{d} failed", .{ width, height });
                return false;
            };
            self.deinit(piece_allocator);
            self.* = fresh;
        }
        if (self.last_tile != @intFromPtr(tile.ptr)) {
            self.last_tile = @intFromPtr(tile.ptr);
            self.card.dirty = true;
        }

        const layout = SettingsLayout.current(k);
        const alpha = internal.background_alpha;
        const button_layout = osd_state.settings_button_layout;
        const chrome_key = retained_card.keyOf(.{ ui_scale, k, width, height, bg, fg, accent, alpha, button_layout, layout.row_count, layout.is_ds });
        if (self.card.piece(.chrome, .{ .x = 0, .y = 0, .w = width, .h = height }, chrome_key)) |buf| {
            drawSettingsChrome(io, allocator, buf, width, height, k, ui_scale, layout.top, bg, fg, accent, button_layout);
        }

        // Keyed on the exact sub-pixel offset, as for the Cheats bar: quantising breaks parity.
        const bar_y = @max(0, layout.top + SETTINGS_ROW_1_Y * k + settingsSelectionPosition() * layout.row_step);
        const bar_top = @floor(bar_y);
        const bar_frac = bar_y - bar_top;
        const bar_h: u32 = @as(u32, @intFromFloat(@ceil(layout.row_height))) + 1;
        if (self.card.piece(.bar, .{ .x = 0, .y = @intFromFloat(bar_top), .w = width, .h = bar_h }, retained_card.keyOf(.{ k, width, accent, layout.row_height, bar_frac }))) |buf| {
            drawSettingsBar(io, allocator, buf, width, bar_h, k, layout.row_height, accent, bar_frac);
        }

        const piece_h: u32 = @intFromFloat(@ceil(layout.row_step));
        for (0..SETTINGS_MAX_ROWS) |index| {
            const text_id = retained_card.rowId(@intCast(index));
            const arrow_id = retained_card.rowId(@intCast(SETTINGS_ARROW_SLOT + index));
            if (index >= layout.row_count) {
                self.card.hide(text_id);
                self.card.hide(arrow_id);
                continue;
            }
            const y = layout.rowY(k, index);
            const piece_y: u32 = @intFromFloat(@floor(@max(0, y)));
            const dy = y - @as(f64, @floatFromInt(piece_y));
            const selected = layout.selected[index];
            const disabled = layout.disabled[index];
            const rect: retained_card.Rect = .{ .x = 0, .y = piece_y, .w = width, .h = piece_h };
            const label = layout.labels[index];
            const value = layout.values[index];
            const text_key = retained_card.keyOf(.{ ui_scale, k, width, bg, fg, accent, label, value, selected, disabled, layout.is_ds, layout.row_height, dy });
            if (self.card.piece(text_id, rect, text_key)) |buf| {
                drawSettingsRow(buf, width, k, dy, layout.row_height, label, value, selected, disabled, bg, fg, accent);
            }
            if (disabled) {
                self.card.hide(arrow_id);
            } else {
                const arrow_key = retained_card.keyOf(.{ k, width, bg, fg, accent, selected, layout.is_ds, layout.row_height, dy });
                if (self.card.piece(arrow_id, rect, arrow_key)) |buf| {
                    drawSettingsArrows(io, allocator, buf, width, piece_h, k, dy, layout.row_height, selected, bg, fg, accent);
                }
            }
        }
        return self.card.assemble(tile);
    }
};

fn settingsSurface(buf: []u32, width: u32, height: u32) z2d.Surface {
    return .{ .image_surface_argb = .{
        .buf = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(buf)),
        .width = @intCast(width),
        .height = @intCast(height),
    } };
}

/// Draws the card background, DISPLAY header and footer hints: everything but the rows and the selection bar.
fn drawSettingsChrome(io: std.Io, allocator: std.mem.Allocator, buf: []u32, width: u32, height: u32, k: f64, ui_scale: u8, top: f64, bg: u32, fg: u32, accent: u32, button_layout: input_map.ButtonLayout) void {
    var surface = settingsSurface(buf, width, height);
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    const card_w: f64 = @floatFromInt(width);
    draw(widgets.drawCard(&ctx, 0.0, top, card_w, @as(f64, @floatFromInt(height)) - top, CARD_R * k, bg, internal.background_alpha));
    const header_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE * k);
    const header_y = centeredSettingsTextY(header_atl, "DISPLAY", top + SETTINGS_TOP_PADDING * k, SETTINGS_HEADER_H * k);
    atlas.drawTextUpright(header_atl, buf, width, "DISPLAY", @floatCast(SETTINGS_HEADER_X * k), @floatCast(header_y), fg);
    drawSettingsFooter(&ctx, buf, width, k, ui_scale, bg, fg, accent, button_layout);
}

/// Draws the selection bar `y` pixels below the top of a `width` x `h` piece.
fn drawSettingsBar(io: std.Io, allocator: std.mem.Allocator, buf: []u32, width: u32, h: u32, k: f64, row_height: f64, accent: u32, y: f64) void {
    var surface = settingsSurface(buf, width, h);
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    draw(widgets.drawSelectedRow(&ctx, SETTINGS_ROW_X * k, y, SETTINGS_ROW_W * k, row_height, SETTINGS_ROW_R * k, accent));
}

/// Draws one row's label and value as premultiplied ink; `y` is the row top within the piece.
fn drawSettingsRow(buf: []u32, width: u32, k: f64, y: f64, row_height: f64, label: []const u8, value: []const u8, selected: bool, disabled: bool, bg: u32, fg: u32, accent: u32) void {
    const row_atl = atlas.getAtlas(.regular, 28.0 * k);
    const colours = settingsRowColours(selected, disabled, bg, fg, accent);
    const text_y = centeredSettingsTextY(row_atl, label, y, row_height);
    atlas.drawTextUprightPremultiplied(row_atl, buf, width, label, @floatCast(SETTINGS_LABEL_X * k), @floatCast(text_y), colours.text);

    var value_buf: [96]u8 = undefined;
    const display_value = fitSettingsValueText(row_atl, value, SETTINGS_VALUE_TEXT_W * k, &value_buf);
    const value_width = @as(f64, atlas.measureText(row_atl, display_value));
    const value_x = SETTINGS_VALUE_TEXT_X * k + (SETTINGS_VALUE_TEXT_W * k - value_width) / 2.0;
    const value_y = centeredSettingsTextY(row_atl, display_value, y, row_height);
    atlas.drawTextUprightPremultiplied(row_atl, buf, width, display_value, @floatCast(value_x), @floatCast(value_y), colours.text);
}

/// Draws a row's value-picker arrows; `y` is the row top within the piece.
fn drawSettingsArrows(io: std.Io, allocator: std.mem.Allocator, buf: []u32, width: u32, h: u32, k: f64, y: f64, row_height: f64, selected: bool, bg: u32, fg: u32, accent: u32) void {
    var surface = settingsSurface(buf, width, h);
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    const arrow_color = settingsRowColours(selected, false, bg, fg, accent).arrow;
    const arrow_cy = y + row_height / 2.0;
    draw(widgets.drawTriangle(&ctx, SETTINGS_LEFT_ARROW_CX * k, arrow_cy, SETTINGS_ARROW_W * k, SETTINGS_ARROW_H * k, .left, .filled, arrow_color, 0.0));
    draw(widgets.drawTriangle(&ctx, SETTINGS_RIGHT_ARROW_CX * k, arrow_cy, SETTINGS_ARROW_W * k, SETTINGS_ARROW_H * k, .right, .filled, arrow_color, 0.0));
}

/// Retained Settings pieces for the open card, built on its first render with the caller's
/// allocator (kept in the card) and freed when `active_osd` leaves `.settings`.
var settings_retained: ?SettingsRetained = null;
/// Whether `layout_card_pixels` last held the Settings card; hints share that storage.
var layout_card_holds_settings = false;

/// Draws the Settings card into `tile` from retained pieces, falling back to a full redraw when pieces cannot be allocated.
/// Returns true when `tile` changed.
fn renderSettingsInto(io: std.Io, allocator: std.mem.Allocator, tile: []u32, width: u32, height: u32, k: f64, ui_scale: u8, bg: u32, fg: u32, accent: u32) bool {
    if (settings_retained == null) {
        settings_retained = SettingsRetained.init(allocator, width, height) catch null;
    }
    if (settings_retained) |*retained| {
        if (retained.render(io, allocator, tile, width, height, k, ui_scale, bg, fg, accent)) return true;
        // An unchanged card leaves the tile alone; a failed rebuild falls through to a full redraw.
        if (retained.card.width == width and retained.card.height == height) return false;
    }
    drawSettingsFull(io, allocator, tile, width, height, k, ui_scale, bg, fg, accent);
    if (settings_retained) |*retained| retained.forgetTile();
    return true;
}

fn drawSettingsFull(io: std.Io, allocator: std.mem.Allocator, tile: []u32, width: u32, height: u32, k: f64, ui_scale: u8, bg: u32, fg: u32, accent: u32) void {
    const pixels = tile[0 .. @as(usize, width) * height];
    @memset(pixels, 0);
    var surface = settingsSurface(pixels, width, height);
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    drawSettingsCard(&ctx, pixels, width, height, k, ui_scale, bg, fg, accent);
}

/// Frees the retained Settings pieces; call when the settings OSD closes.
pub fn releaseSettingsRetained() void {
    if (settings_retained) |*retained| retained.deinit(retained.card.allocator);
    settings_retained = null;
}

/// Rows the Cheats card shows at once.
pub const CHEATS_VISIBLE_ROWS: usize = 6;
const CHEATS_CARD_W: f64 = 680.0;
const CHEATS_PAD_TOP: f64 = 12.0;
const CHEATS_TITLE_H: f64 = 48.0;
const CHEATS_ROW_STEP: f64 = SETTINGS_ROW_H + 4.0;
const CHEATS_NOTE_H: f64 = 36.0;
const CHEATS_HINTS_H: f64 = 60.0;
const CHEATS_VALUE_W: f64 = 72.0;
const CHEATS_TEXT_GAP: f64 = 16.0;
const CHEATS_FONT: f64 = 28.0;
const CHEATS_NOTE_FONT: f64 = 28.0;

/// Selection and transient state the Cheats card draws.
pub const CheatsCardView = struct {
    selected: usize,
    scroll_top: usize,
    /// Marquee clock: nanoseconds since the selection last moved.
    marquee_elapsed_ns: i64 = 0,
    /// Shown under the list when set (for example `Reset failed`).
    message: ?[]const u8 = null,
    /// Visible row of the selection bar, fractional while it slides; null draws it on `selected`.
    bar_row: ?f64 = null,
    /// Showing only the snapshot of cheats that were on.
    filtered: bool = false,
    /// Whether X does anything; false hides its hint.
    show_filter_hint: bool = true,
};

/// Card title while the list is filtered to the cheats that were on.
pub const cheats_filtered_title = "CHEATS \u{00B7} ON";

/// Whether the card title atlas at `scale` draws U+00B7, which `cheats_filtered_title` uses.
pub fn cheatsTitleHasDot(scale: u8) bool {
    return atlas.getGlyph(atlas.getAtlas(.bold, BADGE_FONT_SIZE * cheatsK(scale)), 0x00B7) != null;
}

/// Reports whether UI motion is enabled.
pub fn animationsEnabled() bool {
    return osd_state.animations_enabled;
}

/// Selection bar row `now_ns` into a slide from `from` to `to` that began at `start_ns`; jumps to `to` when motion is off.
pub fn cheatsBarRow(from: f64, to: f64, start_ns: i64, now_ns: i64) f64 {
    if (!osd_state.animations_enabled) return to;
    const progress = std.math.clamp(@as(f64, @floatFromInt(now_ns - start_ns)) / 120_000_000.0, 0, 1);
    return from + (to - from) * easing.easeOutCubic(progress);
}

/// Cheats card tile width in pixels for a UI scale.
pub fn cheatsCardWidth(ui_scale: u8) u32 {
    return @intFromFloat(@round(CHEATS_CARD_W * cheatsK(ui_scale)));
}

/// Cheats card tile height in pixels for a UI scale.
pub fn cheatsCardHeight(ui_scale: u8) u32 {
    const base = CHEATS_PAD_TOP + CHEATS_TITLE_H + @as(f64, @floatFromInt(CHEATS_VISIBLE_ROWS)) * CHEATS_ROW_STEP + CHEATS_NOTE_H + CHEATS_HINTS_H;
    return @intFromFloat(@round(base * cheatsK(ui_scale)));
}

fn cheatsK(ui_scale: u8) f64 {
    return @as(f64, @floatFromInt(ui_scale)) / 2.0;
}

/// Horizontal marquee offset: holds one second, scrolls at 60 design units per second, then holds at the end.
pub fn cheatsMarqueeOffset(text_width: f64, viewport_width: f64, start_ns: i64, now_ns: i64, ui_scale: u8) f64 {
    if (text_width <= viewport_width) return 0.0;
    const pause_ns: i64 = 1_000_000_000;
    const speed = 60.0 * @as(f64, @floatFromInt(ui_scale));
    const distance = text_width - viewport_width;
    const scroll_ns: i64 = @intFromFloat(distance / speed * 1_000_000_000.0);
    const elapsed = @mod(now_ns - start_ns, scroll_ns + 2 * pause_ns);
    if (elapsed < pause_ns) return 0.0;
    if (elapsed < pause_ns + scroll_ns) return @as(f64, @floatFromInt(elapsed - pause_ns)) / 1_000_000_000.0 * speed;
    return distance;
}

/// Draws the Cheats card upright into a `cheatsCardWidth` x `cheatsCardHeight` tile.
/// `source` provides `count()`, `desc(i)` and `isOn(i)`.
pub fn renderCheatsCard(
    io: std.Io,
    allocator: std.mem.Allocator,
    pixels: []u32,
    ui_scale: u8,
    source: anytype,
    view: CheatsCardView,
    bg: u32,
    fg: u32,
    accent: u32,
    button_layout: input_map.ButtonLayout,
) void {
    const k = cheatsK(ui_scale);
    const width = cheatsCardWidth(ui_scale);
    const height = cheatsCardHeight(ui_scale);
    if (pixels.len < @as(usize, width) * height) return;
    const tile = pixels[0 .. @as(usize, width) * height];
    @memset(tile, 0);

    var surface = z2d.Surface{ .image_surface_argb = .{
        .buf = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(tile)),
        .width = @intCast(width),
        .height = @intCast(height),
    } };
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();

    const card_w: f64 = @floatFromInt(width);
    draw(widgets.drawCard(&ctx, 0.0, 0.0, card_w, @floatFromInt(height), CARD_R * k, bg, internal.background_alpha));

    const row_atl = atlas.getAtlas(.regular, CHEATS_FONT * k);
    const title_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE * k);
    const note_atl = atlas.getAtlas(.regular, CHEATS_NOTE_FONT * k);
    const selected_text = ui.accentTextColour(accent, bg, fg);

    const title: []const u8 = if (view.filtered) cheats_filtered_title else "CHEATS";
    const title_y = text_ops.centeredSettingsTextY(title_atl, title, CHEATS_PAD_TOP * k, CHEATS_TITLE_H * k);
    atlas.drawTextUpright(title_atl, tile, width, title, @floatCast(SETTINGS_LABEL_X * k), @floatCast(title_y), fg);

    const rows_top = (CHEATS_PAD_TOP + CHEATS_TITLE_H) * k;
    const row_h = SETTINGS_ROW_H * k;
    const label_x = SETTINGS_LABEL_X * k;
    const value_right = card_w - SETTINGS_LABEL_X * k;
    const value_left = value_right - CHEATS_VALUE_W * k;
    const text_max_x = value_left - CHEATS_TEXT_GAP * k;
    const n = source.count();
    if (view.selected < n) {
        const bar_row = view.bar_row orelse @as(f64, @floatFromInt(view.selected -| view.scroll_top));
        const bar_y = rows_top + bar_row * CHEATS_ROW_STEP * k;
        draw(widgets.drawSelectedRow(&ctx, SETTINGS_ROW_X * k, bar_y, card_w - 2 * SETTINGS_ROW_X * k, row_h, SETTINGS_ROW_R * k, accent));
    }
    var row: usize = 0;
    while (row < CHEATS_VISIBLE_ROWS and view.scroll_top + row < n) : (row += 1) {
        const index = view.scroll_top + row;
        const y = rows_top + @as(f64, @floatFromInt(row)) * CHEATS_ROW_STEP * k;
        const selected = index == view.selected;
        const text_color = if (selected) selected_text else fg;
        const row_bg = if (selected) accent else bg;

        const desc = source.desc(index);
        const desc_y = text_ops.centeredSettingsTextY(row_atl, desc, y, row_h);
        const viewport = text_max_x - label_x;
        const desc_w: f64 = atlas.measureText(row_atl, desc);
        if (selected and desc_w > viewport) {
            const offset = cheatsMarqueeOffset(desc_w, viewport, 0, view.marquee_elapsed_ns, ui_scale);
            drawCheatsClipped(false, allocator, row_atl, tile, width, desc, label_x - offset, desc_y, y, row_h, text_color, label_x, text_max_x);
        } else {
            var fit_buf: [256]u8 = undefined;
            const shown = text_ops.fitSettingsValueText(row_atl, desc, viewport, &fit_buf);
            atlas.drawTextUpright(row_atl, tile, width, shown, @floatCast(label_x), @floatCast(desc_y), text_color);
        }

        const on = source.isOn(index);
        const value = if (on) "ON" else "OFF";
        const value_color = if (on)
            (if (selected) selected_text else accent)
        else
            text_ops.mutedSettingsTextColour(text_color, row_bg);
        const value_w: f64 = atlas.measureText(row_atl, value);
        const value_y = text_ops.centeredSettingsTextY(row_atl, value, y, row_h);
        atlas.drawTextUpright(row_atl, tile, width, value, @floatCast(value_right - value_w), @floatCast(value_y), value_color);
    }

    const note_top = rows_top + @as(f64, @floatFromInt(CHEATS_VISIBLE_ROWS)) * CHEATS_ROW_STEP * k;
    if (view.message) |note| {
        const note_y = text_ops.centeredSettingsTextY(note_atl, note, note_top, CHEATS_NOTE_H * k);
        atlas.drawTextUpright(note_atl, tile, width, note, @floatCast(label_x), @floatCast(note_y), accent);
    }

    drawCheatsHints(&ctx, tile, width, ui_scale, row_atl, note_top, view, bg, fg, accent, button_layout);
}

/// Cheats card drawn from retained chrome, row and bar pieces; only pieces whose content changed are redrawn.
/// SPIKE: per-part timing of one `CheatsRetained.render`.
pub const CheatsPerf = struct { chrome_ns: u64 = 0, bar_ns: u64 = 0, rows_ns: u64 = 0, rows_drawn: u32 = 0, assemble_ns: u64 = 0 };

fn lap(mark: *u64) u64 {
    const now = clock.monotonicNs();
    defer mark.* = now;
    return now -| mark.*;
}

pub const CheatsRetained = struct {
    /// SPIKE: per-part timing of the last render, read by the runner's menuperf log.
    perf: CheatsPerf = .{},
    card: retained_card.RetainedCard(CHEATS_VISIBLE_ROWS),
    scale: u8,

    pub fn init(allocator: std.mem.Allocator, ui_scale: u8) !CheatsRetained {
        var self: CheatsRetained = .{
            .card = try retained_card.RetainedCard(CHEATS_VISIBLE_ROWS).init(allocator, cheatsCardWidth(ui_scale), cheatsCardHeight(ui_scale)),
            .scale = ui_scale,
        };
        for (0..CHEATS_VISIBLE_ROWS) |slot| self.card.setInk(retained_card.rowId(@intCast(slot)), true);
        return self;
    }

    /// Frees with the allocator given to `init`.
    pub fn deinit(self: *CheatsRetained, allocator: std.mem.Allocator) void {
        self.card.deinit(allocator);
    }

    /// Updates changed pieces and assembles them into `tile`, which must be the same buffer every frame.
    /// Returns true when `tile` changed. Output matches `renderCheatsCard`.
    pub fn render(
        self: *CheatsRetained,
        io: std.Io,
        allocator: std.mem.Allocator,
        tile: []u32,
        ui_scale: u8,
        source: anytype,
        view: CheatsCardView,
        bg: u32,
        fg: u32,
        accent: u32,
        button_layout: input_map.ButtonLayout,
    ) bool {
        if (ui_scale != self.scale) {
            const card = retained_card.RetainedCard(CHEATS_VISIBLE_ROWS).init(allocator, cheatsCardWidth(ui_scale), cheatsCardHeight(ui_scale)) catch {
                std.log.err("osd: cheats card rebuild for scale {d} failed", .{ui_scale});
                return false;
            };
            self.card.deinit(allocator);
            self.* = .{ .card = card, .scale = ui_scale };
            for (0..CHEATS_VISIBLE_ROWS) |slot| self.card.setInk(retained_card.rowId(@intCast(slot)), true);
        }
        const k = cheatsK(ui_scale);
        const width = cheatsCardWidth(ui_scale);
        const height = cheatsCardHeight(ui_scale);
        if (tile.len < @as(usize, width) * height) return false;
        const alpha = internal.background_alpha;

        const has_message = view.message != null;
        const message: []const u8 = view.message orelse "";
        self.perf = .{};
        var mark = clock.monotonicNs();
        const chrome_key = retained_card.keyOf(.{ ui_scale, bg, fg, accent, alpha, button_layout, view.filtered, view.show_filter_hint, has_message, message });
        if (self.card.piece(.chrome, .{ .x = 0, .y = 0, .w = width, .h = height }, chrome_key)) |buf| {
            drawCheatsChrome(io, allocator, buf, ui_scale, view, bg, fg, accent, button_layout);
        }
        self.perf.chrome_ns = lap(&mark);

        const rows_top = (CHEATS_PAD_TOP + CHEATS_TITLE_H) * k;
        const step = CHEATS_ROW_STEP * k;
        const row_h = SETTINGS_ROW_H * k;
        const n = source.count();
        if (view.selected < n) {
            const bar_row = view.bar_row orelse @as(f64, @floatFromInt(view.selected -| view.scroll_top));
            const bar_y = @max(0, rows_top + bar_row * step);
            const bar_top = @floor(bar_y);
            // Keyed on the exact sub-pixel offset: z2d coverage shifts by several levels for
            // offsets well under 1/64 px, so quantising would break parity with the reference.
            const frac = bar_y - bar_top;
            const bar_h: u32 = @as(u32, @intFromFloat(@ceil(row_h))) + 1;
            if (self.card.piece(.bar, .{ .x = 0, .y = @intFromFloat(bar_top), .w = width, .h = bar_h }, retained_card.keyOf(.{ ui_scale, accent, frac }))) |buf| {
                drawCheatsBar(io, allocator, buf, width, bar_h, ui_scale, accent, frac);
            }
        } else self.card.hide(.bar);
        self.perf.bar_ns = lap(&mark);

        const row_atl = atlas.getAtlas(.regular, CHEATS_FONT * k);
        const viewport = cheatsTextMaxX(width, k) - SETTINGS_LABEL_X * k;
        const piece_h: u32 = @intFromFloat(@ceil(step));
        // Each list index keeps the slot `index % CHEATS_VISIBLE_ROWS`, so scrolling moves
        // retained bitmaps instead of redrawing rows whose content did not change.
        var slot: usize = 0;
        while (slot < CHEATS_VISIBLE_ROWS) : (slot += 1) {
            const index = view.scroll_top + (slot + CHEATS_VISIBLE_ROWS - view.scroll_top % CHEATS_VISIBLE_ROWS) % CHEATS_VISIBLE_ROWS;
            const id = retained_card.rowId(@intCast(slot));
            if (index >= n) {
                self.card.hide(id);
                continue;
            }
            const row = index - view.scroll_top;
            const y = rows_top + @as(f64, @floatFromInt(row)) * step;
            const piece_y: u32 = @intFromFloat(@floor(y));
            const desc = source.desc(index);
            const on = source.isOn(index);
            const selected = index == view.selected;
            var scrolling = false;
            var offset: f64 = 0;
            if (selected) {
                const desc_w: f64 = atlas.measureText(row_atl, desc);
                if (desc_w > viewport) {
                    offset = cheatsMarqueeOffset(desc_w, viewport, 0, view.marquee_elapsed_ns, ui_scale);
                    scrolling = true;
                }
            }
            const key = retained_card.keyOf(.{ ui_scale, bg, fg, accent, desc, on, selected, scrolling, offset });
            if (self.card.piece(id, .{ .x = 0, .y = piece_y, .w = width, .h = piece_h }, key)) |buf| {
                drawCheatsRow(allocator, buf, width, ui_scale, y - @as(f64, @floatFromInt(piece_y)), desc, on, selected, if (scrolling) offset else null, bg, fg, accent);
                self.perf.rows_drawn += 1;
            }
        }
        self.perf.rows_ns = lap(&mark);
        const changed = self.card.assemble(tile);
        self.perf.assemble_ns = lap(&mark);
        return changed;
    }
};

fn cheatsTextMaxX(width: u32, k: f64) f64 {
    const value_right = @as(f64, @floatFromInt(width)) - SETTINGS_LABEL_X * k;
    return value_right - CHEATS_VALUE_W * k - CHEATS_TEXT_GAP * k;
}

/// Draws the card background, title, note and hints: everything but the rows and the selection bar.
fn drawCheatsChrome(io: std.Io, allocator: std.mem.Allocator, buf: []u32, ui_scale: u8, view: CheatsCardView, bg: u32, fg: u32, accent: u32, button_layout: input_map.ButtonLayout) void {
    const k = cheatsK(ui_scale);
    const width = cheatsCardWidth(ui_scale);
    const height = cheatsCardHeight(ui_scale);
    var surface = z2d.Surface{ .image_surface_argb = .{
        .buf = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(buf)),
        .width = @intCast(width),
        .height = @intCast(height),
    } };
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    draw(widgets.drawCard(&ctx, 0.0, 0.0, @floatFromInt(width), @floatFromInt(height), CARD_R * k, bg, internal.background_alpha));

    const row_atl = atlas.getAtlas(.regular, CHEATS_FONT * k);
    const title_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE * k);
    const note_atl = atlas.getAtlas(.regular, CHEATS_NOTE_FONT * k);
    const title: []const u8 = if (view.filtered) cheats_filtered_title else "CHEATS";
    const title_y = text_ops.centeredSettingsTextY(title_atl, title, CHEATS_PAD_TOP * k, CHEATS_TITLE_H * k);
    atlas.drawTextUpright(title_atl, buf, width, title, @floatCast(SETTINGS_LABEL_X * k), @floatCast(title_y), fg);

    const rows_top = (CHEATS_PAD_TOP + CHEATS_TITLE_H) * k;
    const note_top = rows_top + @as(f64, @floatFromInt(CHEATS_VISIBLE_ROWS)) * CHEATS_ROW_STEP * k;
    if (view.message) |note| {
        const note_y = text_ops.centeredSettingsTextY(note_atl, note, note_top, CHEATS_NOTE_H * k);
        atlas.drawTextUpright(note_atl, buf, width, note, @floatCast(SETTINGS_LABEL_X * k), @floatCast(note_y), accent);
    }
    drawCheatsHints(&ctx, buf, width, ui_scale, row_atl, note_top, view, bg, fg, accent, button_layout);
}

/// Draws the selection bar `y` pixels below the top of a `width` x `h` piece.
fn drawCheatsBar(io: std.Io, allocator: std.mem.Allocator, buf: []u32, width: u32, h: u32, ui_scale: u8, accent: u32, y: f64) void {
    const k = cheatsK(ui_scale);
    var surface = z2d.Surface{ .image_surface_argb = .{
        .buf = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(buf)),
        .width = @intCast(width),
        .height = @intCast(h),
    } };
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    const card_w: f64 = @floatFromInt(width);
    draw(widgets.drawSelectedRow(&ctx, SETTINGS_ROW_X * k, y, card_w - 2 * SETTINGS_ROW_X * k, SETTINGS_ROW_H * k, SETTINGS_ROW_R * k, accent));
}

/// Draws one row's description and ON/OFF value as premultiplied ink; `y` is the row top within the piece.
/// `marquee` is the scroll offset for a selected row whose description overflows.
fn drawCheatsRow(allocator: std.mem.Allocator, buf: []u32, width: u32, ui_scale: u8, y: f64, desc: []const u8, on: bool, selected: bool, marquee: ?f64, bg: u32, fg: u32, accent: u32) void {
    const k = cheatsK(ui_scale);
    const row_atl = atlas.getAtlas(.regular, CHEATS_FONT * k);
    const selected_text = ui.accentTextColour(accent, bg, fg);
    const row_h = SETTINGS_ROW_H * k;
    const label_x = SETTINGS_LABEL_X * k;
    const value_right = @as(f64, @floatFromInt(width)) - SETTINGS_LABEL_X * k;
    const text_max_x = cheatsTextMaxX(width, k);
    const text_color = if (selected) selected_text else fg;
    const row_bg = if (selected) accent else bg;

    const desc_y = text_ops.centeredSettingsTextY(row_atl, desc, y, row_h);
    if (marquee) |offset| {
        drawCheatsClipped(true, allocator, row_atl, buf, width, desc, label_x - offset, desc_y, y, row_h, text_color, label_x, text_max_x);
    } else {
        var fit_buf: [256]u8 = undefined;
        const shown = text_ops.fitSettingsValueText(row_atl, desc, text_max_x - label_x, &fit_buf);
        atlas.drawTextUprightPremultiplied(row_atl, buf, width, shown, @floatCast(label_x), @floatCast(desc_y), text_color);
    }

    const value = if (on) "ON" else "OFF";
    const value_color = if (on)
        (if (selected) selected_text else accent)
    else
        text_ops.mutedSettingsTextColour(text_color, row_bg);
    const value_w: f64 = atlas.measureText(row_atl, value);
    const value_y = text_ops.centeredSettingsTextY(row_atl, value, y, row_h);
    atlas.drawTextUprightPremultiplied(row_atl, buf, width, value, @floatCast(value_right - value_w), @floatCast(value_y), value_color);
}

/// Draws the Cheats hint row under the note band.
fn drawCheatsHints(ctx: *z2d.Context, tile: []u32, width: u32, ui_scale: u8, row_atl: *const atlas.Atlas, note_top: f64, view: CheatsCardView, bg: u32, fg: u32, accent: u32, button_layout: input_map.ButtonLayout) void {
    const k = cheatsK(ui_scale);
    const card_w: f64 = @floatFromInt(width);
    const selected_text = ui.accentTextColour(accent, bg, fg);
    const hint_cy = note_top + (CHEATS_NOTE_H + CHEATS_HINTS_H / 2.0) * k;
    const Hint = struct { action: input_map.Action, text: []const u8 };
    const all_hints = [_]Hint{
        .{ .action = .secondary, .text = "Reset game" },
        .{ .action = .auxiliary, .text = if (view.filtered) "Show all" else "Show on" },
        .{ .action = .back, .text = "Back" },
        .{ .action = .confirm, .text = "Toggle" },
    };
    const no_filter_hints = [_]Hint{ all_hints[0], all_hints[2], all_hints[3] };
    const hints: []const Hint = if (view.show_filter_hint) &all_hints else &no_filter_hints;
    const circle_d: f64 = 32.0 * k;
    const circle_gap: f64 = 6.0 * k;
    const desc_gap: f64 = 18.0 * k;
    const nudge: f64 = -1.0 * k;
    var total: f64 = 0;
    for (hints, 0..) |hint, i| {
        total += circle_d + circle_gap + atlas.measureText(row_atl, hint.text);
        if (i > 0) total += desc_gap;
    }
    var x = card_w - 12.0 * k - total;
    for (hints) |hint| {
        const primary = hint.action == .confirm;
        const badge = if (primary) accent else fg;
        const label_color = if (primary) selected_text else bg;
        const desc_color = if (primary) accent else fg;
        if (button_layout == .playstation) {
            draw(widgets.drawPlayStationControllerHintScaled(ctx, tile, width, x - nudge, hint_cy, playStationGlyph(hint.action), hint.text, .circle, .filled, 14.0, 0.0, badge, label_color, desc_color, ui_scale));
        } else {
            draw(widgets.drawControllerHintWithDescriptionColorScaled(ctx, tile, width, x - nudge, hint_cy, input_map.label(button_layout, hint.action), hint.text, .circle, .filled, 14.0, 0.0, badge, label_color, desc_color, ui_scale));
        }
        x += circle_d + circle_gap + atlas.measureText(row_atl, hint.text) + desc_gap;
    }
}

/// Draws upright text into the band [band_y, band_y + band_h), keeping only glyph pixels inside [min_x, max_x).
fn drawCheatsClipped(comptime premultiplied: bool, allocator: std.mem.Allocator, atl: *const atlas.Atlas, tile: []u32, width: u32, text: []const u8, x: f64, y: f64, band_y: f64, band_h: f64, color: u32, min_x: f64, max_x: f64) void {
    const height: usize = tile.len / width;
    const by: usize = @intFromFloat(@max(0, @floor(band_y)));
    const bh: usize = @min(height -| by, @as(usize, @intFromFloat(@ceil(band_h))));
    const bx: i64 = @intFromFloat(@floor(x));
    const bw: usize = @as(usize, @intFromFloat(@ceil(atlas.measureText(atl, text)))) + 8;
    if (bh == 0) return;
    const scratch = allocator.alloc(u32, bw * bh) catch return;
    defer allocator.free(scratch);
    const x0: i64 = @intFromFloat(@max(0, @floor(min_x)));
    const x1: i64 = @min(@as(i64, width), @as(i64, @intFromFloat(@ceil(max_x))));
    // Seed the band with the tile's own pixels so glyph blending matches unclipped text.
    for (0..bh) |row| for (0..bw) |col| {
        const tx = bx + @as(i64, @intCast(col));
        scratch[row * bw + col] = if (tx >= 0 and tx < width) tile[(by + row) * width + @as(usize, @intCast(tx))] else 0;
    };
    const draw_text = if (premultiplied) atlas.drawTextUprightPremultiplied else atlas.drawTextUpright;
    draw_text(atl, scratch, @intCast(bw), text, @floatCast(x - @as(f64, @floatFromInt(bx))), @floatCast(y - @as(f64, @floatFromInt(by))), color);
    for (0..bh) |row| for (0..bw) |col| {
        const tx = bx + @as(i64, @intCast(col));
        if (tx >= x0 and tx < x1) tile[(by + row) * width + @as(usize, @intCast(tx))] = scratch[row * bw + col];
    };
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

    widgets.drawBadge(&ctx, 0.0, 0.0, @floatFromInt(FF_BADGE_W), @floatFromInt(BADGE_H), accent, 255, .filled, 0.0) catch {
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides deterministic focus timing for regression tests.
    pub const setSettingsFocusAt = ModuleTestOwner.setSettingsFocusAt;
    /// Returns the rendered highlight position for regression tests.
    pub const settingsSelectionPosition = ModuleTestOwner.settingsSelectionPosition;
    /// Holds the highlight mid-slide at `position`, or rests it on the focus when null.
    pub fn setSettingsSelectionSlide(position: ?f64) void {
        internal.settings_selection = if (position) |p| .{ .position = p, .start_position = p, .moving = true } else .{};
    }
    /// Draws the full-redraw Settings card the retained pieces must match.
    pub const renderSettingsReference = ModuleTestOwner.drawSettingsFull;
    /// The retained Settings pieces for the open card, if any have been built.
    pub fn settingsRetained() ?*SettingsRetained {
        return if (ModuleTestOwner.settings_retained) |*retained| retained else null;
    }
    /// Provides the original declaration for regression tests.
    pub const HINTS_ROW_H = ModuleTestOwner.HINTS_ROW_H;
    /// Lists the hint rows currently shown, for regression tests.
    pub const visibleHintEntries = ModuleTestOwner.visibleHintEntries;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_FOOTER_BASELINE = ModuleTestOwner.SETTINGS_FOOTER_BASELINE;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_HEADER_X = ModuleTestOwner.SETTINGS_HEADER_X;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_ROW_1_Y = ModuleTestOwner.SETTINGS_ROW_1_Y;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_ROW_2_Y = ModuleTestOwner.SETTINGS_ROW_2_Y;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_ROW_3_Y = ModuleTestOwner.SETTINGS_ROW_3_Y;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_ROW_GAP = ModuleTestOwner.SETTINGS_ROW_GAP;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_ROW_H = ModuleTestOwner.SETTINGS_ROW_H;
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const commitFfBadgeRender = ModuleTestOwner.commitFfBadgeRender;
    /// Provides the original declaration for regression tests.
    pub const input_map = ModuleTestOwner.input_map;
    /// Provides the original declaration for regression tests.
    pub const ui = ModuleTestOwner.ui;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
