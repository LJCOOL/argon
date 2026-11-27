//! Exercises osd geometry behavior and regression cases.

const subject = @import("osd_geometry.zig");
const CARD_MARGIN_BOTTOM = subject.CARD_MARGIN_BOTTOM;
const CARD_Y_FINAL = subject.CARD_Y_FINAL;
const CARD_Y_OFFSCREEN = subject.CARD_Y_OFFSCREEN;
const CardType = subject.CardType;
const HINTS_CARD_H = subject.HINTS_CARD_H;
const HINTS_CARD_Y_FINAL = subject.HINTS_CARD_Y_FINAL;
const Layout = subject.TestAccess.Layout;
const STRIP_Y_FINAL = subject.STRIP_Y_FINAL;
const STRIP_Y_OFFSCREEN = subject.STRIP_Y_OFFSCREEN;
const TilePosition = subject.TilePosition;
const getAnimatedCardY = subject.getAnimatedCardY;
const getAnimatedStripY = subject.getAnimatedStripY;
const layoutTilePosition = subject.layoutTilePosition;
const std = @import("std");
const stripFilledSegments = subject.stripFilledSegments;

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
    const cases = [_]struct { layout: Layout, strip_x: u32, card_x: u32, settings_x: u32, strip_y: u32, hints_y: u32, settings_y: u32, offscreen_y: u32 }{
        .{ .layout = Layout.init(752, 560, null, 2), .strip_x = 0, .card_x = 176, .settings_x = 96, .strip_y = 504, .hints_y = 168, .settings_y = 168, .offscreen_y = 580 },
        .{ .layout = Layout.init(1025, 769, null, 3), .strip_x = 1, .card_x = 212, .settings_x = 92, .strip_y = 684, .hints_y = 180, .settings_y = 180, .offscreen_y = 798 },
    };
    for (cases) |case| {
        for ([_]CardType{ .volume, .brightness, .disc, .warning, .hints, .settings, .control_layout }) |kind| {
            const x = if (kind == .settings) case.settings_x else if (kind == .hints) case.card_x else case.strip_x;
            const y = if (kind == .hints) case.hints_y else if (kind == .settings) case.settings_y else case.strip_y;
            for ([_]bool{ true, false }) |appearing| {
                try std.testing.expectEqualDeep(TilePosition{ .x = x, .y = if (appearing) case.offscreen_y else y }, layoutTilePosition(case.layout, kind, -1, appearing));
                try std.testing.expectEqualDeep(TilePosition{ .x = x, .y = if (appearing) y else case.offscreen_y }, layoutTilePosition(case.layout, kind, 2, appearing));
            }
        }
    }
}

test "HINTS_CARD geometry: tile fits the Flip OSD layer" {
    // flip_gfx.osdLayerDimensions: at least 312 rows; the presenter rejects taller tiles.
    try std.testing.expect(HINTS_CARD_H <= 312);
}
