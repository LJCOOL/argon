//! Calculates OSD tile dimensions and animated placement.

const std = @import("std");
const Layout = @import("ui_layout");
const device = @import("device");

const SCREEN_W: u32 = device.config.screen_width;
const SCREEN_H: u32 = device.config.screen_height;

/// Identifies a tile position in physical pixels.
pub const TilePosition = struct { x: u32, y: u32 };

/// Reports whether the layout uses original Flip tile geometry.
pub fn usesLegacyFlipTiles(layout: Layout) bool {
    return layout.scale == 2 and layout.viewport_width == 376 and layout.viewport_height == 280;
}

/// Computes the animated tile position for the selected card.
pub fn layoutTilePosition(layout: Layout, kind: CardType, progress: f32, appearing: bool) TilePosition {
    const tile_width = if (kind == .settings) layout.px(280) else if (kind == .hints) layout.px(200) else layout.px(layout.viewport_width);
    const tile_height = if (kind == .hints) layout.px(136) else if (kind == .settings) layout.px(156) else layout.px(28);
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

/// Standard OSD card width (pixels).
pub const CARD_W: u32 = 360;
/// Standard OSD card height (pixels).
pub const CARD_H: u32 = 120;
/// Card bottom margin (pixels).
pub const CARD_MARGIN_BOTTOM: u32 = 80;

/// Standard card tile width (pixels).
pub const CARD_TILE_W: u32 = CARD_W;
/// Standard card tile height (pixels).
pub const CARD_TILE_H: u32 = CARD_H;
/// Hints card width (pixels).
pub const HINTS_CARD_W: u32 = 400;
/// Hints card height (pixels).
pub const HINTS_CARD_H: u32 = 272;
/// Hints card tile width (pixels).
pub const HINTS_CARD_TILE_W: u32 = HINTS_CARD_W;
/// Hints card tile height (pixels).
pub const HINTS_CARD_TILE_H: u32 = HINTS_CARD_H;
/// Final hints-card top coordinate (pixels).
pub const HINTS_CARD_Y_FINAL: u32 = SCREEN_H - CARD_MARGIN_BOTTOM - HINTS_CARD_H;
/// Off-screen hints-card top coordinate (pixels).
pub const HINTS_CARD_Y_OFFSCREEN: u32 = SCREEN_H + SLIDE_OFFSET;
/// Settings card width (pixels).
pub const SETTINGS_CARD_W: u32 = 560;
/// Settings card height (pixels).
pub const SETTINGS_CARD_H: u32 = 312;
/// Settings card tile width (pixels).
pub const SETTINGS_CARD_TILE_W: u32 = SETTINGS_CARD_W;
/// Settings card tile height (pixels).
pub const SETTINGS_CARD_TILE_H: u32 = SETTINGS_CARD_H;
/// Final settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_FINAL: u32 = SCREEN_H - CARD_MARGIN_BOTTOM - SETTINGS_CARD_H;
/// Off-screen settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_OFFSCREEN: u32 = SCREEN_H + SLIDE_OFFSET;
/// Strip width (pixels).
pub const STRIP_W: u32 = SCREEN_W;
/// Strip height (pixels).
pub const STRIP_H: u32 = 56;
/// Final strip top coordinate (pixels).
pub const STRIP_Y_FINAL: u32 = SCREEN_H - STRIP_H;
/// Off-screen strip top coordinate (pixels).
pub const STRIP_Y_OFFSCREEN: u32 = SCREEN_H + SLIDE_OFFSET;
/// Strip slide distance (pixels).
pub const STRIP_SLIDE_DISTANCE: u32 = STRIP_Y_OFFSCREEN - STRIP_Y_FINAL;
/// OSD card tile content selection.
pub const CardType = enum { volume, brightness, disc, warning, hints, settings };

/// Card slide offset beyond screen height (pixels).
pub const SLIDE_OFFSET: u32 = 20;

/// Standard card off-screen top coordinate (pixels).
pub const CARD_Y_OFFSCREEN: u32 = SCREEN_H + SLIDE_OFFSET;

/// Standard card final top coordinate (pixels).
pub const CARD_Y_FINAL: u32 = SCREEN_H - CARD_MARGIN_BOTTOM - CARD_H;

/// Standard card slide distance (pixels).
pub const SLIDE_DISTANCE: u32 = CARD_Y_OFFSCREEN - CARD_Y_FINAL;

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

/// Maps a percentage level to ten floor-rounded segments, capped at ten.
pub fn stripFilledSegments(level: u8) u8 {
    // Floor division keeps partial segments unfilled.
    const raw = @as(u16, level) * 10 / 100;
    return @intCast(@min(raw, 10));
}

/// Hints-card slide distance (pixels).
pub const HINTS_SLIDE_DISTANCE: u32 = HINTS_CARD_Y_OFFSCREEN - HINTS_CARD_Y_FINAL;

/// Settings-card slide distance (pixels).
pub const SETTINGS_SLIDE_DISTANCE: u32 = SETTINGS_CARD_Y_OFFSCREEN - SETTINGS_CARD_Y_FINAL;

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
} else struct {};
