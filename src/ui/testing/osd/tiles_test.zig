//! Exercises osd tiles behavior and regression cases.

const fixtures = @import("fixtures.zig");
const Layout = fixtures.Layout;
const renderCardTile = fixtures.renderCardTile;
const renderLayoutTile = fixtures.renderLayoutTile;
const setSettingsButtonLayout = fixtures.setSettingsButtonLayout;
const std = fixtures.std;
const subject = fixtures.subject;
const ui = fixtures.ui;
const z2d = fixtures.z2d;

const CardType = subject.CardType;

const HINTS_CARD_TILE_H = subject.HINTS_CARD_TILE_H;

const HINTS_CARD_TILE_W = subject.HINTS_CARD_TILE_W;

const HINTS_ROW_H = subject.TestAccess.HINTS_ROW_H;

const ensureLayout = subject.ensureLayout;

const invalidateThemeTiles = subject.invalidateThemeTiles;

const layoutTilePosition = subject.layoutTilePosition;

const renderFfBadgeTile = subject.renderFfBadgeTile;

const renderStripTile = subject.renderStripTile;

const usesLegacyFlipTiles = subject.usesLegacyFlipTiles;

test "layout tiles render each overlay class at native Flip and 1024x768 layout sizes" {
    defer subject.releaseSettingsRetained();
    const cases = [_]struct { kind: CardType, flip_w: u32, flip_h: u32, large_w: u32, large_h: u32 }{
        .{ .kind = .volume, .flip_w = 752, .flip_h = 56, .large_w = 1023, .large_h = 84 },
        .{ .kind = .brightness, .flip_w = 752, .flip_h = 56, .large_w = 1023, .large_h = 84 },
        .{ .kind = .disc, .flip_w = 752, .flip_h = 56, .large_w = 1023, .large_h = 84 },
        .{ .kind = .warning, .flip_w = 752, .flip_h = 56, .large_w = 1023, .large_h = 84 },
        .{ .kind = .control_layout, .flip_w = 752, .flip_h = 56, .large_w = 1023, .large_h = 84 },
        .{ .kind = .hints, .flip_w = 400, .flip_h = 312, .large_w = 600, .large_h = 468 },
        .{ .kind = .settings, .flip_w = 560, .flip_h = 312, .large_w = 840, .large_h = 468 },
    };
    for (cases) |case| {
        for ([_]Layout{ Layout.init(752, 560, null, 2), Layout.init(1024, 768, null, 3) }) |layout| {
            const tile = renderLayoutTile(std.testing.io, std.testing.allocator, layout, case.kind, 5, 0xff101010, 0xfff0f0f0, 0xffe94560);
            try std.testing.expectEqual(if (layout.scale == 2) case.flip_w else case.large_w, tile.width);
            try std.testing.expectEqual(if (layout.scale == 2) case.flip_h else case.large_h, tile.height);
            try std.testing.expect(tile.pixels.len >= @as(usize, tile.width) * tile.height);
            try std.testing.expect(std.mem.indexOfScalar(u8, std.mem.sliceAsBytes(tile.pixels[0 .. @as(usize, tile.width) * tile.height]), 0xff) != null);
        }
    }
}

test "1024x768 layout at two times uses viewport-width strip and returning to Flip redraws legacy tile" {
    defer subject.releaseSettingsRetained();
    const large = Layout.init(1024, 768, 2, 3);
    const flip = Layout.init(752, 560, null, 2);
    try std.testing.expect(!usesLegacyFlipTiles(large));
    const large_tile = renderLayoutTile(std.testing.io, std.testing.allocator, large, .volume, 80, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expectEqual(@as(u32, 1024), large_tile.width);
    subject.get().strip_tile_ready = false;
    const flip_tile = renderLayoutTile(std.testing.io, std.testing.allocator, flip, .volume, 80, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expectEqual(@as(u32, 752), flip_tile.width);
    try std.testing.expect(subject.get().strip_tile_ready);
}

test "switching selected UI scale invalidates legacy OSD caches" {
    defer subject.releaseSettingsRetained();
    const flip = Layout.init(752, 560, null, 2);
    const smaller = Layout.init(752, 560, 1, 2);
    ensureLayout(flip);
    subject.get().strip_tile_ready = true;
    subject.get().hints_card_tile_ready = true;
    subject.get().settings_card_tile_ready = true;
    ensureLayout(smaller);
    try std.testing.expect(!subject.get().strip_tile_ready);
    try std.testing.expect(!subject.get().hints_card_tile_ready);
    try std.testing.expect(!subject.get().settings_card_tile_ready);
    ensureLayout(flip);
}

test "missing and invalid OSD preferences use device default scale" {
    defer subject.releaseSettingsRetained();
    for ([_]?u8{ null, 0, 4 }) |requested| {
        const large = Layout.init(1024, 768, requested, 3);
        const tile = renderLayoutTile(std.testing.io, std.testing.allocator, large, .volume, 50, 0xff101010, 0xfff0f0f0, 0xffe94560);
        try std.testing.expectEqual(@as(u8, 3), large.scale);
        try std.testing.expectEqual(@as(u32, 1023), tile.width);
        try std.testing.expectEqual(@as(u32, 84), tile.height);
    }
}

test "layout overlay positions preserve Flip and fit centered 1024x768 layout viewport" {
    defer subject.releaseSettingsRetained();
    const flip = Layout.init(752, 560, null, 2);
    const large = Layout.init(1025, 769, null, 3);
    const flip_strip = layoutTilePosition(flip, .volume, 1, true);
    try std.testing.expectEqual(@as(u32, 0), flip_strip.x);
    try std.testing.expectEqual(@as(u32, 504), flip_strip.y);
    for ([_]CardType{ .volume, .brightness, .disc, .warning, .hints, .settings, .control_layout }) |kind| {
        const tile = renderLayoutTile(std.testing.io, std.testing.allocator, large, kind, 5, 0xff101010, 0xfff0f0f0, 0xffe94560);
        const pos = layoutTilePosition(large, kind, 1, true);
        try std.testing.expect(pos.x >= large.origin_x);
        try std.testing.expect(pos.y >= large.origin_y);
        try std.testing.expect(pos.x + tile.width <= large.origin_x + large.px(large.viewport_width));
        try std.testing.expect(pos.y + tile.height <= large.origin_y + large.px(large.viewport_height));
    }
}

test "1024x768 layout hotkey tile fills scaled badges with the foreground colour" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    const large = Layout.init(1024, 768, null, 3);
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, large, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const pixel = tile.pixels[123 * tile.width + 39];
    try std.testing.expectEqual(ui.argbFromU32(0xfff0f0f0), pixel);
}

test "theme invalidation clears every themed tile cache" {
    defer subject.releaseSettingsRetained();
    subject.get().card_tile_ready = true;
    subject.get().ff_badge_tile_ready = true;
    subject.get().hints_card_tile_ready = true;
    subject.get().settings_card_tile_ready = true;
    subject.get().strip_tile_ready = true;

    invalidateThemeTiles();

    try std.testing.expect(!subject.get().card_tile_ready);
    try std.testing.expect(!subject.get().ff_badge_tile_ready);
    try std.testing.expect(!subject.get().hints_card_tile_ready);
    try std.testing.expect(!subject.get().settings_card_tile_ready);
    try std.testing.expect(!subject.get().strip_tile_ready);
}

fn expectTilePixel(tile: []const z2d.pixel.ARGB, expected: z2d.pixel.ARGB) !void {
    for (tile) |pixel| {
        if (std.meta.eql(pixel, expected)) return;
    }
    return error.ExpectedTilePixelNotFound;
}

fn hasOpaqueHintsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) bool {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if ((&subject.hints_card_tile).*[@as(usize, y) * HINTS_CARD_TILE_W + x].a == 0xff) return true;
        }
    }
    return false;
}

fn expectNoOpaqueHintsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) !void {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            try std.testing.expect((&subject.hints_card_tile).*[@as(usize, y) * HINTS_CARD_TILE_W + x].a != 0xff);
        }
    }
}

fn hasHintsPixelColor(color: z2d.pixel.ARGB, x_start: u32, x_end: u32, y_start: u32, y_end: u32) bool {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if (std.meta.eql((&subject.hints_card_tile).*[@as(usize, y) * HINTS_CARD_TILE_W + x], color)) return true;
        }
    }
    return false;
}

test "hints card uses the approved tile dimensions" {
    try std.testing.expectEqual(@as(u32, 400), HINTS_CARD_TILE_W);
    try std.testing.expectEqual(@as(u32, 312), HINTS_CARD_TILE_H);
}

test "hints card renders heading and six separated static rows" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    const row_y: u32 = 44;
    const row_h: u32 = 40;
    const row_gap: u32 = 4;
    try std.testing.expectEqual(@as(f64, 40.0), HINTS_ROW_H);
    try std.testing.expect(hasOpaqueHintsPixel(20, 220, 8, 38));
    var row: u32 = 0;
    while (row < 6) : (row += 1) {
        const y = row_y + row * (row_h + row_gap);
        try std.testing.expect(hasOpaqueHintsPixel(0, HINTS_CARD_TILE_W, y, y + row_h));
        if (row > 0) {
            const gap_start = y - row_gap;
            try expectNoOpaqueHintsPixel(0, HINTS_CARD_TILE_W, gap_start, y);
        }
    }
    try expectNoOpaqueHintsPixel(0, HINTS_CARD_TILE_W, 38, row_y);

    const last_row_bottom = row_y + 5 * (row_h + row_gap) + row_h;
    try std.testing.expectEqual(@as(u32, 8), HINTS_CARD_TILE_H - last_row_bottom);
}

test "hints card fills controller badges with the foreground colour" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    const accent = 0xffe94560;
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, accent);

    try std.testing.expectEqual(ui.argbFromU32(0xfff0f0f0), (&subject.hints_card_tile).*[60 * HINTS_CARD_TILE_W + 16]);
}

test "save state hotkey renders two separate badges" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const foreground_pixel = ui.argbFromU32(0xfff0f0f0);
    try std.testing.expect(std.meta.eql((&subject.hints_card_tile).*[60 * HINTS_CARD_TILE_W + 16], foreground_pixel));
    try std.testing.expect(!std.meta.eql((&subject.hints_card_tile).*[60 * HINTS_CARD_TILE_W + 115], foreground_pixel));
    try std.testing.expect(std.meta.eql((&subject.hints_card_tile).*[60 * HINTS_CARD_TILE_W + 145], foreground_pixel));
}

test "hotkey face hint follows button layout" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    const old_layout = subject.get().settings_button_layout;
    defer setSettingsButtonLayout(old_layout);
    setSettingsButtonLayout(.nintendo);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    var nintendo: [HINTS_CARD_TILE_W * 40]z2d.pixel.ARGB = undefined;
    @memcpy(&nintendo, (&subject.hints_card_tile).*[44 * HINTS_CARD_TILE_W .. 84 * HINTS_CARD_TILE_W]);
    subject.get().hints_card_tile_ready = true;
    setSettingsButtonLayout(.playstation);
    try std.testing.expect(!subject.get().hints_card_tile_ready);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(&nintendo), std.mem.sliceAsBytes((&subject.hints_card_tile).*[44 * HINTS_CARD_TILE_W .. 84 * HINTS_CARD_TILE_W])));
}

test "PlayStation save state hotkey draws square" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    const old_layout = subject.get().settings_button_layout;
    defer setSettingsButtonLayout(old_layout);
    setSettingsButtonLayout(.playstation);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const glyph_color = ui.argbFromU32(ui.accentTextColour(0xfff0f0f0, 0xff101010, 0xfff0f0f0));
    var top_stroke_pixels: usize = 0;
    for (130..170) |x| top_stroke_pixels += @intFromBool(std.meta.eql((&subject.hints_card_tile).*[57 * HINTS_CARD_TILE_W + x], glyph_color));
    try std.testing.expect(top_stroke_pixels > 10);
}

test "hints card renders descriptions with the supplied foreground colour" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    const foreground = 0xfff0f0f0;
    const accent = 0xffe94560;
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, foreground, accent);

    try std.testing.expect(hasHintsPixelColor(ui.argbFromU32(foreground), 70, 300, 44, 84));
    try std.testing.expectEqual(ui.argbFromU32(0xfff0f0f0), (&subject.hints_card_tile).*[60 * HINTS_CARD_TILE_W + 16]);
}

test "runner OSD tiles render supplied theme colours" {
    defer subject.releaseSettingsRetained();
    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;

    renderStripTile(std.testing.io, std.testing.allocator, .volume, 80, bg, fg, accent);
    try std.testing.expect(subject.get().strip_tile_ready);
    try expectTilePixel(&(&subject.strip_tile).*, ui.argbFromU32(accent));

    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, bg, fg, accent);
    try std.testing.expect(subject.get().hints_card_tile_ready);
    try expectTilePixel(&(&subject.hints_card_tile).*, ui.argbFromU32(fg));

    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);
    try std.testing.expect(subject.get().settings_card_tile_ready);
    try expectTilePixel(&(&subject.settings_card_tile).*, ui.argbFromU32(accent));

    renderFfBadgeTile(std.testing.io, std.testing.allocator, "FF", bg, fg, accent);
    try std.testing.expect(subject.get().ff_badge_tile_ready);
    try expectTilePixel(&(&subject.ff_badge_tile).*, ui.withAlpha(ui.argbFromU32(accent), 255));
}

test "runner light backgrounds increase card and strip tint at the threshold" {
    defer subject.releaseSettingsRetained();
    defer subject.setRunnerBackgroundTint(0xff101010);
    const cases = [_]struct { bg: u32, alpha: u8 }{
        .{ .bg = 0xff7f7f7f, .alpha = 204 },
        .{ .bg = 0xff808080, .alpha = 230 },
        .{ .bg = 0xffffffff, .alpha = 230 },
    };
    for (cases) |case| {
        subject.setRunnerBackgroundTint(case.bg);
        for ([_]Layout{ Layout.init(752, 560, null, 2), Layout.init(1024, 768, null, 3) }) |layout| {
            for ([_]CardType{ .settings, .hints, .volume }) |kind| {
                const tile = renderLayoutTile(std.testing.io, std.testing.allocator, layout, kind, 5, case.bg, 0xff101010, 0xffe94560);
                const pixel = tile.pixels[@as(usize, tile.width) * (tile.height - 2) + tile.width / 2];
                try std.testing.expectEqual(case.alpha, pixel.a);
            }
        }
    }
}

test "hints card without disc hint renders four bottom-anchored rows" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(false);
    subject.setHintsShowCheats(false);
    defer subject.setDiscHintVisible(true);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    const step: u32 = 44;
    try expectNoOpaqueHintsPixel(0, HINTS_CARD_TILE_W, 0, 2 * step);
    try std.testing.expect(hasOpaqueHintsPixel(20, 220, 2 * step + 8, 2 * step + 38));
    const row_y: u32 = 44 + 2 * step;
    var row: u32 = 0;
    while (row < 4) : (row += 1) {
        const y = row_y + row * step;
        try std.testing.expect(hasOpaqueHintsPixel(0, HINTS_CARD_TILE_W, y, y + 40));
    }
    const last_row_bottom = row_y + 3 * step + 40;
    try std.testing.expectEqual(@as(u32, 8), HINTS_CARD_TILE_H - last_row_bottom);
}

test "setDiscHintVisible invalidates the hints tile only on change" {
    defer subject.setDiscHintVisible(true);
    subject.setDiscHintVisible(true);
    subject.get().hints_card_tile_ready = true;
    subject.setDiscHintVisible(true);
    try std.testing.expect(subject.get().hints_card_tile_ready);
    subject.setDiscHintVisible(false);
    try std.testing.expect(!subject.get().hints_card_tile_ready);
}

test "adaptive hints tile without disc hint leaves two row steps transparent at the top" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(false);
    subject.setHintsShowCheats(false);
    defer subject.setDiscHintVisible(true);
    const large = Layout.init(1024, 768, null, 3);
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, large, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const top: usize = 2 * 20 * 3;
    for (tile.pixels[0 .. top * tile.width]) |pixel| try std.testing.expectEqual(@as(u8, 0), pixel.a);
    try std.testing.expect(tile.pixels[(top + 2) * tile.width + tile.width / 2].a != 0);
}

test "control layout strip names the D-pad and stick layouts" {
    try std.testing.expectEqualStrings("DPAD", subject.controlLayoutLabel(0));
    try std.testing.expectEqualStrings("STICK", subject.controlLayoutLabel(1));
}

test "volume strip names headphone output and redraws when it changes" {
    defer subject.setHeadphoneVolume(false);
    try std.testing.expectEqualStrings("VOLUME", subject.volumeLabel());
    subject.get().strip_tile_ready = true;
    subject.setHeadphoneVolume(true);
    try std.testing.expectEqualStrings("HEADPHONE VOLUME", subject.volumeLabel());
    try std.testing.expect(!subject.get().strip_tile_ready);
}

fn hintLabels(buf: *[8][]const u8) [][]const u8 {
    const entries = subject.TestAccess.visibleHintEntries();
    for (entries, 0..) |e, i| buf[i] = e.label;
    return buf[0..entries.len];
}

test "cheats hint hidden when unavailable" {
    subject.setHintsShowCheats(false);
    var buf: [8][]const u8 = undefined;
    for (hintLabels(&buf)) |l| try std.testing.expect(!std.mem.eql(u8, l, "Cheats"));
}

test "cheats hint shown after save states" {
    defer subject.setHintsShowCheats(false);
    defer subject.setDiscHintVisible(false);
    for ([_]bool{ false, true }) |disc| {
        subject.setDiscHintVisible(disc);
        subject.setHintsShowCheats(true);
        var buf: [8][]const u8 = undefined;
        const labels = hintLabels(&buf);
        try std.testing.expectEqual(@as(usize, if (disc) 6 else 5), labels.len);
        try std.testing.expectEqualStrings("Save states", labels[0]);
        try std.testing.expectEqualStrings("Cheats", labels[1]);
        try std.testing.expectEqualStrings("B", subject.TestAccess.visibleHintEntries()[1].key);
    }
}

test "setHintsShowCheats invalidates the hints tile only on change" {
    defer subject.setHintsShowCheats(false);
    subject.setHintsShowCheats(false);
    subject.get().hints_card_tile_ready = true;
    subject.setHintsShowCheats(false);
    try std.testing.expect(subject.get().hints_card_tile_ready);
    subject.setHintsShowCheats(true);
    try std.testing.expect(!subject.get().hints_card_tile_ready);
}

test "cheats hint uses back glyph on playstation" {
    defer subject.releaseSettingsRetained();
    subject.setDiscHintVisible(true);
    subject.setHintsShowCheats(true);
    defer subject.setHintsShowCheats(false);
    const old_layout = subject.get().settings_button_layout;
    defer setSettingsButtonLayout(old_layout);
    const row_start: usize = 88 * HINTS_CARD_TILE_W;
    const row_end: usize = 128 * HINTS_CARD_TILE_W;
    setSettingsButtonLayout(.nintendo);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    var nintendo: [HINTS_CARD_TILE_W * 40]z2d.pixel.ARGB = undefined;
    @memcpy(&nintendo, (&subject.hints_card_tile).*[row_start..row_end]);
    setSettingsButtonLayout(.playstation);
    renderCardTile(std.testing.io, std.testing.allocator, .hints, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(&nintendo), std.mem.sliceAsBytes((&subject.hints_card_tile).*[row_start..row_end])));
}
