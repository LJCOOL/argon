//! Owns OSD state, transitions, and tiles.

const geometry_ops = @import("osd_geometry.zig");
const settings_ops = @import("osd_settings.zig");
const text_ops = @import("osd_settings_text.zig");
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

/// Holds public logical OSD values; pixel buffers and the overlay label buffer stay module-level.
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
    /// Current overlay display label, backed by `settings_overlay_label_buf` when truncated.
    settings_overlay_label: []const u8 = "None",
    /// Stores the shared Fit and Stretch filter selection.
    settings_scaling_filter: ScalingFilter = .nearest,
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
    const height: u32 = if (kind == .hints) layout.px(136) else if (kind == .settings) layout.px(156) else layout.px(28);
    const storage = if (kind == .hints or kind == .settings) layout_card_pixels[0 .. @as(usize, width) * height] else layout_strip_pixels[0 .. @as(usize, width) * height];
    @memset(storage, .{ .a = 0, .r = 0, .g = 0, .b = 0 });
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = storage, .width = @intCast(width), .height = @intCast(height) } };
    var ctx = z2d.Context.init(io, allocator, &surface);
    defer ctx.deinit();
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(storage));
    if (kind == .hints or kind == .settings) {
        const is_ds = std.mem.eql(u8, osd_state.settings_system_tag, "DS");
        const row_count = settingsRowCount(osd_state.settings_system_tag, osd_state.settings_native_effect);
        const row_step: f64 = if (is_ds) 21 else 26;
        const row_height: f64 = if (is_ds) 18 else 22;
        // Bottom-anchored card drops the space of hidden rows from its top.
        const top: f64 = if (kind == .settings) settingsHiddenRows(row_count) * row_step * scale else hintsHiddenRows() * 20 * scale;
        draw(widgets.drawCard(&ctx, 0, top, @floatFromInt(width), @as(f64, @floatFromInt(height)) - top, 6 * scale, bg, internal.background_alpha));
        const header = atlas.getAtlas(.bold, @floatCast(15 * scale));
        atlas.drawTextUpright(header, pixels, width, if (kind == .hints) "HOTKEYS" else "DISPLAY", @floatCast(12 * scale), @floatCast(top + 6 * scale), fg);
        const body = atlas.getAtlas(.regular, @floatCast(14 * scale));
        if (kind == .hints) {
            for (visibleHintEntries(), 0..) |entry, index| {
                const y = top + (41.0 + @as(f64, @floatFromInt(index)) * 20.0) * scale;
                draw(drawHotkeyRow(&ctx, pixels, width, 12 * scale, y, entry.key, entry.label, if (index == 0) .auxiliary else null, fg, ui.accentTextColour(fg, bg, fg), fg, layout.scale));
            }
        } else {
            const labels = [_][]const u8{ "Screen size", "Scaling filter", "Overlay", "Effect", "DS layout" };
            const values = [_][]const u8{ scaleModeLabel(osd_state.settings_scale_mode), osd_state.settings_scaling_filter.label(), settingsOverlayValue(osd_state.settings_scale_mode, osd_state.settings_overlay_label), display_effect.label(osd_state.settings_display_effect), osd_state.settings_ds_layout.label() };
            draw(widgets.drawSelectedRow(&ctx, 12 * scale, top + (22.0 + settingsSelectionPosition() * row_step) * scale, 256 * scale, row_height * scale, 3 * scale, accent));
            for (labels[0..row_count], values[0..row_count], 0..) |label, value, index| {
                const y = top + (27.0 + @as(f64, @floatFromInt(index)) * row_step) * scale;
                const selected = switch (osd_state.settings_focus) {
                    .scaling => index == 0,
                    .filter => index == 1,
                    .overlay => index == 2,
                    .effect => index == 3,
                    .ds_layout => index == 4,
                };
                const disabled = (index == 1 and settings_ops.isIntegerFamily(osd_state.settings_scale_mode)) or (index == 2 and osd_state.settings_scale_mode == .stretch) or (index == 3 and (!effectsAvailable(osd_state.settings_scale_mode, osd_state.settings_scaling_filter)));
                const text_color = if (disabled) mutedSettingsTextColour(if (selected) ui.accentTextColour(accent, bg, fg) else fg, if (selected) accent else bg) else if (selected) ui.accentTextColour(accent, bg, fg) else fg;
                atlas.drawTextUpright(body, pixels, width, label, @floatCast(14 * scale), @floatCast(y), text_color);
                var buf: [96]u8 = undefined;
                const fitted = fitSettingsValueText(body, value, 117 * scale, &buf);
                atlas.drawTextUpright(body, pixels, width, fitted, @floatCast(136 * scale), @floatCast(y), text_color);
                if (!disabled) {
                    const arrow_y = top + (32.0 + @as(f64, @floatFromInt(index)) * row_step) * scale;
                    draw(widgets.drawTriangle(&ctx, 128 * scale, arrow_y, 4 * scale, 6 * scale, .left, .filled, if (selected) text_color else accent, 0));
                    draw(widgets.drawTriangle(&ctx, 258 * scale, arrow_y, 4 * scale, 6 * scale, .right, .filled, if (selected) text_color else accent, 0));
                }
            }
            if (osd_state.settings_button_layout == .playstation) {
                draw(widgets.drawPlayStationControllerHintScaled(&ctx, pixels, width, 14 * scale, 142 * scale, playStationGlyph(.auxiliary), "Hide", .circle, .filled, 10, 0, fg, bg, fg, layout.scale));
            } else {
                draw(widgets.drawControllerHintWithDescriptionColorScaled(&ctx, pixels, width, 14 * scale, 142 * scale, input_map.label(osd_state.settings_button_layout, .auxiliary), "Hide", .circle, .filled, 10, 0, fg, bg, fg, layout.scale));
            }
            draw(widgets.drawControllerHintWithDescriptionColorScaled(&ctx, pixels, width, 140 * scale, 142 * scale, "B", "Cancel", .circle, .filled, 10, 0, fg, bg, fg, layout.scale));
            draw(widgets.drawControllerHintWithDescriptionColorScaled(&ctx, pixels, width, 222 * scale, 142 * scale, "A", "Apply", .circle, .filled, 10, 0, accent, ui.accentTextColour(accent, bg, fg), fg, layout.scale));
        }
    } else {
        draw(widgets.drawCard(&ctx, 0, 0, @floatFromInt(width), @floatFromInt(height), 0, bg, internal.background_alpha));
        const header = atlas.getAtlas(.bold, @floatCast(15 * scale));
        var label: []const u8 = switch (kind) {
            .volume => "VOLUME",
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

/// Records the selected scaling filter shown on the settings card.
pub fn setSettingsScalingFilter(filter: ScalingFilter) void {
    osd_state.settings_scaling_filter = filter;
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

/// Resets the overlay label to "None".
pub fn clearSettingsOverlayLabel() void {
    osd_state.settings_overlay_label = "None";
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

/// Selects the next one-based overlay index, wrapping through zero.
pub const nextOverlayIndex = settings_ops.nextOverlayIndex;

/// Selects the previous one-based overlay index, wrapping through zero.
pub const previousOverlayIndex = settings_ops.previousOverlayIndex;

const SettingsSelection = struct {
    position: f64 = 0,
    start_position: f64 = 0,
    start_ns: i64 = 0,
    moving: bool = false,
};

const HintEntry = struct { key: []const u8, label: []const u8 };
const all_hint_entries = [_]HintEntry{
    .{ .key = "X", .label = "Save states" },
    .{ .key = "VOL", .label = "Brightness" },
    .{ .key = "SEL", .label = "Change disc" },
    .{ .key = "START", .label = "Settings" },
    .{ .key = "R", .label = "Fast-forward" },
};
const no_disc_hint_entries = [_]HintEntry{ all_hint_entries[0], all_hint_entries[1], all_hint_entries[3], all_hint_entries[4] };

fn visibleHintEntries() []const HintEntry {
    return if (osd_state.hints_show_disc) &all_hint_entries else &no_disc_hint_entries;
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

fn settingsHiddenRows(row_count: usize) f64 {
    return @floatFromInt(4 -| row_count);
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

/// Stores an overlay stem, truncating long labels with an ellipsis.
pub fn setSettingsOverlayLabel(stem: []const u8) void {
    if (stem.len <= settings_overlay_label_buf.len) {
        @memcpy(settings_overlay_label_buf[0..stem.len], stem);
        osd_state.settings_overlay_label = settings_overlay_label_buf[0..stem.len];
        return;
    }

    const suffix = "...";
    const prefix_end = previousUtf8Boundary(stem, settings_overlay_label_buf.len - suffix.len);
    @memcpy(settings_overlay_label_buf[0..prefix_end], stem[0..prefix_end]);
    @memcpy(settings_overlay_label_buf[prefix_end .. prefix_end + suffix.len], suffix);
    osd_state.settings_overlay_label = settings_overlay_label_buf[0 .. prefix_end + suffix.len];
}

/// Module-owned overlay label formatting buffer.
pub var settings_overlay_label_buf: [64]u8 = undefined;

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

/// Returns zero for out-of-range fit/integer indices; stretch preserves every index.
pub const clampOverlayIndexForMode = settings_ops.clampOverlayIndexForMode;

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

    osd_state.active_osd = osd_type;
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
            osd_state.active_osd = .none;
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
                osd_state.active_osd = .none;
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

const previousUtf8Boundary = text_ops.previousUtf8Boundary;

const mutedSettingsTextColour = text_ops.mutedSettingsTextColour;

const fitSettingsValueText = text_ops.fitSettingsValueText;

const settingsOverlayValue = text_ops.settingsOverlayValue;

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
        .volume => label_text = "VOLUME",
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
        osd_state.active_osd = .none;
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
    osd_state.active_osd = .none;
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
            drawHotkeyRow(&hints_ctx, hints_pixels, hints_card_pixels_width, badge_x, y_center, entry.key, entry.label, if (i == 0) .auxiliary else null, fg, badge_label_color, fg, 2) catch {
                drew_ok = false;
            };
        }

        // Publish readiness only after drawing completes.
        osd_state.hints_card_tile_ready = drew_ok;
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

        const is_ds = std.mem.eql(u8, osd_state.settings_system_tag, "DS");
        const row_count = settingsRowCount(osd_state.settings_system_tag, osd_state.settings_native_effect);
        const row_step: f64 = if (is_ds) 42 else SETTINGS_ROW_H + SETTINGS_ROW_GAP;
        const row_height: f64 = if (is_ds) 36 else SETTINGS_ROW_H;
        // Bottom-anchored card drops the space of hidden rows from its top.
        const top = settingsHiddenRows(row_count) * row_step;
        const settings_card_h: f64 = @floatFromInt(SETTINGS_CARD_TILE_H);
        const settings_card_w: f64 = @floatFromInt(SETTINGS_CARD_TILE_W);
        draw(widgets.drawCard(&settings_ctx, 0.0, top, settings_card_w, settings_card_h - top, CARD_R, bg, internal.background_alpha));

        const atl = atlas.getAtlas(.regular, 28.0);
        const row_atl = atlas.getAtlas(.regular, 28.0);
        const header_atl = atlas.getAtlas(.bold, BADGE_FONT_SIZE);
        const selected_text = ui.accentTextColour(accent, bg, fg);
        const overlay_disabled = osd_state.settings_scale_mode == .stretch;

        const row_labels = [_][]const u8{ "Screen size", "Scaling filter", "Overlay", "Effect", "DS layout" };
        const row_selected = [_]bool{ osd_state.settings_focus == .scaling, osd_state.settings_focus == .filter, osd_state.settings_focus == .overlay, osd_state.settings_focus == .effect, osd_state.settings_focus == .ds_layout };
        const row_disabled = [_]bool{ false, settings_ops.isIntegerFamily(osd_state.settings_scale_mode), overlay_disabled, !effectsAvailable(osd_state.settings_scale_mode, osd_state.settings_scaling_filter), false };
        const mode_value = scaleModeLabel(osd_state.settings_scale_mode);
        const overlay_value = settingsOverlayValue(osd_state.settings_scale_mode, osd_state.settings_overlay_label);
        const effect_value = display_effect.label(osd_state.settings_display_effect);
        const row_values = [_][]const u8{ mode_value, osd_state.settings_scaling_filter.label(), overlay_value, effect_value, osd_state.settings_ds_layout.label() };

        const selection_y = top + SETTINGS_ROW_1_Y + settingsSelectionPosition() * row_step;
        draw(widgets.drawSelectedRow(&settings_ctx, SETTINGS_ROW_X, selection_y, SETTINGS_ROW_W, row_height, SETTINGS_ROW_R, accent));

        const header_y = centeredSettingsTextY(header_atl, "DISPLAY", top + SETTINGS_TOP_PADDING, SETTINGS_HEADER_H);
        atlas.drawTextUpright(header_atl, settings_pixels, settings_card_pixels_width, "DISPLAY", @floatCast(SETTINGS_HEADER_X), @floatCast(header_y), fg);

        for (row_labels[0..row_count], row_selected[0..row_count], row_disabled[0..row_count], row_values[0..row_count], 0..) |label, selected, disabled, value, index| {
            const y = top + SETTINGS_ROW_1_Y + @as(f64, @floatFromInt(index)) * row_step;
            const text_color = if (disabled)
                mutedSettingsTextColour(if (selected) selected_text else fg, if (selected) accent else bg)
            else if (selected)
                selected_text
            else
                fg;
            const arrow_color = if (selected) selected_text else accent;
            const text_y = centeredSettingsTextY(row_atl, label, y, row_height);
            atlas.drawTextUpright(row_atl, settings_pixels, settings_card_pixels_width, label, @floatCast(SETTINGS_LABEL_X), @floatCast(text_y), text_color);

            var value_buf: [96]u8 = undefined;
            const display_value = fitSettingsValueText(row_atl, value, SETTINGS_VALUE_TEXT_W, &value_buf);
            const value_width = @as(f64, atlas.measureText(row_atl, display_value));
            const value_x = SETTINGS_VALUE_TEXT_X + (SETTINGS_VALUE_TEXT_W - value_width) / 2.0;
            const value_y = centeredSettingsTextY(row_atl, display_value, y, row_height);
            atlas.drawTextUpright(row_atl, settings_pixels, settings_card_pixels_width, display_value, @floatCast(value_x), @floatCast(value_y), text_color);

            const arrow_cy = y + row_height / 2.0;
            if (!disabled) {
                draw(widgets.drawTriangle(&settings_ctx, SETTINGS_LEFT_ARROW_CX, arrow_cy, SETTINGS_ARROW_W, SETTINGS_ARROW_H, .left, .filled, arrow_color, 0.0));
                draw(widgets.drawTriangle(&settings_ctx, SETTINGS_RIGHT_ARROW_CX, arrow_cy, SETTINGS_ARROW_W, SETTINGS_ARROW_H, .right, .filled, arrow_color, 0.0));
            }
        }

        {
            if (osd_state.settings_button_layout == .playstation) {
                draw(widgets.drawPlayStationControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, SETTINGS_LABEL_X, SETTINGS_FOOTER_BASELINE + 18.0, playStationGlyph(.auxiliary), "Hide", .circle, .filled, .tile, 14.0, 0.0, fg, bg, fg));
            } else {
                draw(widgets.drawControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, SETTINGS_LABEL_X, SETTINGS_FOOTER_BASELINE + 18.0, input_map.label(osd_state.settings_button_layout, .auxiliary), "Hide", .circle, .filled, .tile, 14.0, 0.0, fg, bg));
            }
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
            if (osd_state.settings_button_layout == .playstation) {
                draw(widgets.drawPlayStationControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, b_cx - circle_r - (-1.0), b_cy, playStationGlyph(.back), "Cancel", .circle, .filled, .tile, 14.0, 0.0, fg, bg, fg));
            } else {
                draw(widgets.drawControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, b_cx - circle_r - (-1.0), b_cy, input_map.label(osd_state.settings_button_layout, .back), "Cancel", .circle, .filled, .tile, 14.0, 0.0, fg, bg));
            }

            const a_cx = hints_x_start + group_b_w + desc_gap + circle_r;
            const a_cy = SETTINGS_FOOTER_BASELINE + 18.0;
            if (osd_state.settings_button_layout == .playstation) {
                draw(widgets.drawPlayStationControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, a_cx - circle_r - (-1.0), a_cy, playStationGlyph(.confirm), "Apply", .circle, .filled, .tile, 14.0, 0.0, accent, selected_text, accent));
            } else {
                draw(widgets.drawControllerHint(&settings_ctx, settings_pixels, settings_card_pixels_width, a_cx - circle_r - (-1.0), a_cy, input_map.label(osd_state.settings_button_layout, .confirm), "Apply", .circle, .filled, .tile, 14.0, 0.0, accent, selected_text));
            }
        }

        osd_state.settings_card_tile_ready = true;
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
    /// Provides the original declaration for regression tests.
    pub const HINTS_ROW_H = ModuleTestOwner.HINTS_ROW_H;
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
