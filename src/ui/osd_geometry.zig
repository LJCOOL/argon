//! Calculates OSD tile dimensions and animated placement.

const std = @import("std");
const Layout = @import("ui_layout");

/// Identifies a tile position in physical pixels.
pub const TilePosition = struct { x: u32, y: u32 };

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
pub const HINTS_CARD_Y_FINAL: u32 = 560 - CARD_MARGIN_BOTTOM - HINTS_CARD_H;
/// Off-screen hints-card top coordinate (pixels).
pub const HINTS_CARD_Y_OFFSCREEN: u32 = 560 + SLIDE_OFFSET;
/// Settings card width (pixels).
pub const SETTINGS_CARD_W: u32 = 400;
/// Settings card height (pixels).
pub const SETTINGS_CARD_H: u32 = 224;
/// Settings card tile width (pixels).
pub const SETTINGS_CARD_TILE_W: u32 = SETTINGS_CARD_W;
/// Settings card tile height (pixels).
pub const SETTINGS_CARD_TILE_H: u32 = SETTINGS_CARD_H;
/// Final settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_FINAL: u32 = 560 - CARD_MARGIN_BOTTOM - SETTINGS_CARD_H;
/// Off-screen settings-card top coordinate (pixels).
pub const SETTINGS_CARD_Y_OFFSCREEN: u32 = 560 + SLIDE_OFFSET;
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
/// OSD card tile content selection.
pub const CardType = enum { volume, brightness, disc, warning, hints, settings };

/// Card slide offset beyond screen height (pixels).
pub const SLIDE_OFFSET: u32 = 20;

/// Standard card off-screen top coordinate (pixels).
pub const CARD_Y_OFFSCREEN: u32 = 560 + SLIDE_OFFSET;

/// Standard card final top coordinate (pixels).
pub const CARD_Y_FINAL: u32 = 560 - CARD_MARGIN_BOTTOM - CARD_H;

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

test "HINTS_CARD geometry: bottom edge within margin (D-16)" {
    try std.testing.expect(HINTS_CARD_Y_FINAL + HINTS_CARD_H <= 560 - CARD_MARGIN_BOTTOM);
}

test "adaptive OSD positions clamp progress in both directions" {
    const cases = [_]struct { layout: Layout, strip_x: u32, card_x: u32, strip_y: u32, hints_y: u32, settings_y: u32, offscreen_y: u32 }{
        .{ .layout = Layout.init(752, 560, null, 2), .strip_x = 0, .card_x = 176, .strip_y = 504, .hints_y = 208, .settings_y = 256, .offscreen_y = 580 },
        .{ .layout = Layout.init(1025, 769, null, 3), .strip_x = 1, .card_x = 212, .strip_y = 684, .hints_y = 240, .settings_y = 312, .offscreen_y = 798 },
    };
    for (cases) |case| {
        for ([_]CardType{ .volume, .brightness, .disc, .warning, .hints, .settings }) |kind| {
            const x = if (kind == .hints or kind == .settings) case.card_x else case.strip_x;
            const y = if (kind == .hints) case.hints_y else if (kind == .settings) case.settings_y else case.strip_y;
            for ([_]bool{ true, false }) |appearing| {
                try std.testing.expectEqualDeep(TilePosition{ .x = x, .y = if (appearing) case.offscreen_y else y }, layoutTilePosition(case.layout, kind, -1, appearing));
                try std.testing.expectEqualDeep(TilePosition{ .x = x, .y = if (appearing) y else case.offscreen_y }, layoutTilePosition(case.layout, kind, 2, appearing));
            }
        }
    }
}

/// Hints-card slide distance (pixels).
pub const HINTS_SLIDE_DISTANCE: u32 = HINTS_CARD_Y_OFFSCREEN - HINTS_CARD_Y_FINAL;

/// Settings-card slide distance (pixels).
pub const SETTINGS_SLIDE_DISTANCE: u32 = SETTINGS_CARD_Y_OFFSCREEN - SETTINGS_CARD_Y_FINAL;
