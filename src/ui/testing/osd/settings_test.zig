//! Exercises osd settings behavior and regression cases.

const fixtures = @import("fixtures.zig");
const Layout = fixtures.Layout;
const setSettingsButtonLayout = fixtures.setSettingsButtonLayout;
const std = fixtures.std;
const subject = fixtures.subject;
const ui = fixtures.ui;
const z2d = fixtures.z2d;

const CARD_H = subject.CARD_H;

const CARD_W = subject.CARD_W;

const SETTINGS_CARD_H = subject.SETTINGS_CARD_H;

const SETTINGS_CARD_TILE_H = subject.SETTINGS_CARD_TILE_H;

const SETTINGS_CARD_TILE_W = subject.SETTINGS_CARD_TILE_W;

const SETTINGS_FOOTER_BASELINE = subject.TestAccess.SETTINGS_FOOTER_BASELINE;

const SETTINGS_HEADER_X = subject.TestAccess.SETTINGS_HEADER_X;

const SETTINGS_ROW_1_Y = subject.TestAccess.SETTINGS_ROW_1_Y;

const SETTINGS_ROW_2_Y = subject.TestAccess.SETTINGS_ROW_2_Y;

const SETTINGS_ROW_3_Y = subject.TestAccess.SETTINGS_ROW_3_Y;

const SETTINGS_ROW_GAP = subject.TestAccess.SETTINGS_ROW_GAP;

const SETTINGS_ROW_H = subject.TestAccess.SETTINGS_ROW_H;

const SettingsFocus = subject.SettingsFocus;

const atlas = subject.TestAccess.atlas;

const beginSettingsCard = subject.beginSettingsCard;

const input_map = subject.TestAccess.input_map;

const setSettingsFocus = subject.setSettingsFocus;

// Three-row cards hide one standard row above the header.
const CARD_TOP: f64 = SETTINGS_ROW_H + SETTINGS_ROW_GAP;

// Renders with an LCD system so the full three-row card is shown.
fn renderCardTile(io: std.Io, allocator: std.mem.Allocator, kind: subject.CardType, level: u8, bg: u32, fg: u32, accent: u32) void {
    if (subject.get().settings_system_tag.len == 0) {
        subject.setSettingsSystemTag("GBA");
        subject.setSettingsNativeEffect(.lcd);
    }
    fixtures.renderCardTile(io, allocator, kind, level, bg, fg, accent);
}

fn renderLayoutTile(io: std.Io, allocator: std.mem.Allocator, layout: Layout, kind: subject.CardType, level: u8, bg: u32, fg: u32, accent: u32) subject.LayoutTile {
    if (subject.get().settings_system_tag.len == 0) {
        subject.setSettingsSystemTag("GBA");
        subject.setSettingsNativeEffect(.lcd);
    }
    return fixtures.renderLayoutTile(io, allocator, layout, kind, level, bg, fg, accent);
}

test "settings card trims the hidden effect row from its top" {
    defer subject.resetState();
    subject.setSettingsSystemTag("NES");
    fixtures.renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const top = 2 * CARD_TOP;
    try expectNoOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, 0, @intFromFloat(top - 1));
    try std.testing.expect(hasOpaqueSettingsPixel(SETTINGS_HEADER_X, 180, @intFromFloat(top), @intFromFloat(top + SETTINGS_ROW_1_Y)));
}

test "1024x768 layout settings tile draws the selected row at native scale" {
    defer subject.resetState();
    subject.get().settings_focus = .scaling;
    const large = Layout.init(1024, 768, null, 3);
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, large, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const y = 105 + 26 * @as(usize, large.scale);
    try std.testing.expectEqual(ui.argbFromU32(0xffe94560), tile.pixels[y * tile.width + 38]);
}

test "scaled settings card at scale 2 draws the Flip card exactly" {
    defer subject.resetState();
    subject.get().settings_focus = .scaling;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const flip = try std.testing.allocator.dupe(z2d.pixel.ARGB, &subject.settings_card_tile);
    defer std.testing.allocator.free(flip);
    const layout = Layout.init(1024, 768, 2, 3);
    try std.testing.expect(!subject.usesLegacyFlipTiles(layout));
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, layout, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    try std.testing.expectEqual(SETTINGS_CARD_TILE_W, tile.width);
    try std.testing.expectEqual(SETTINGS_CARD_TILE_H, tile.height);
    try std.testing.expect(std.mem.eql(u8, std.mem.sliceAsBytes(flip), std.mem.sliceAsBytes(tile.pixels[0 .. tile.width * tile.height])));
}

test "1024x768 settings card centres the value between its arrows" {
    defer subject.resetState();
    subject.get().settings_focus = .scaling;
    const accent: u32 = 0xffe94560;
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, Layout.init(1024, 768, null, 3), .settings, 0, 0xff101010, 0xfff0f0f0, accent);
    const k = 1.5;
    // The selected first row spans its standard height below the trimmed top row.
    const row_top: usize = @intFromFloat((CARD_TOP + SETTINGS_ROW_1_Y) * k);
    const row_bottom: usize = @intFromFloat((CARD_TOP + SETTINGS_ROW_1_Y + SETTINGS_ROW_H) * k);
    // Between the arrows: left arrow centre 256 and right arrow centre 516, each 12 wide.
    const x_start: usize = @intFromFloat((256.0 + 8.0) * k);
    const x_end: usize = @intFromFloat((516.0 - 8.0) * k);
    var min_x: usize = x_end;
    var max_x: usize = x_start;
    for (row_top..row_bottom) |y| {
        for (x_start..x_end) |x| {
            if (!std.meta.eql(tile.pixels[y * tile.width + x], ui.argbFromU32(accent))) {
                min_x = @min(min_x, x);
                max_x = @max(max_x, x);
            }
        }
    }
    try std.testing.expect(max_x > min_x);
    const centre = @as(f64, @floatFromInt(min_x + max_x)) / 2.0;
    try std.testing.expectApproxEqAbs((272.0 + 234.0 / 2.0) * k, centre, 3.0);
}

test "settings card uses the approved expanded geometry" {
    defer subject.releaseSettingsRetained();
    try std.testing.expectEqual(@as(u32, 560), SETTINGS_CARD_TILE_W);
    try std.testing.expectEqual(@as(u32, 312), SETTINGS_CARD_TILE_H);
    try std.testing.expectEqual(@as(f64, 44.0), SETTINGS_ROW_H);
    try std.testing.expectEqual(@as(f64, 8.0), SETTINGS_ROW_GAP);
    try std.testing.expectEqual(@as(f64, 264.0), SETTINGS_FOOTER_BASELINE);
    try std.testing.expectEqual(CARD_W, @as(u32, 360));
    try std.testing.expectEqual(CARD_H, @as(u32, 120));
}

fn hasOpaqueSettingsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) bool {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            if ((&subject.settings_card_tile).*[@as(usize, y) * SETTINGS_CARD_TILE_W + x].a == 0xff) return true;
        }
    }
    return false;
}

fn expectNoOpaqueSettingsPixel(x_start: u32, x_end: u32, y_start: u32, y_end: u32) !void {
    var y = y_start;
    while (y < y_end) : (y += 1) {
        var x = x_start;
        while (x < x_end) : (x += 1) {
            try std.testing.expect((&subject.settings_card_tile).*[@as(usize, y) * SETTINGS_CARD_TILE_W + x].a != 0xff);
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
            if ((&subject.settings_card_tile).*[@as(usize, y) * SETTINGS_CARD_TILE_W + x].a != 0xff) continue;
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
            if (std.meta.eql((&subject.settings_card_tile).*[@as(usize, y) * SETTINGS_CARD_TILE_W + x], color)) return true;
        }
    }
    return false;
}

test "changing settings button layout invalidates its cached tile" {
    defer subject.resetState();

    subject.get().settings_button_layout = .nintendo;
    subject.get().settings_card_tile_ready = true;
    setSettingsButtonLayout(.playstation);

    try std.testing.expectEqual(input_map.ButtonLayout.playstation, subject.get().settings_button_layout);
    try std.testing.expect(!subject.get().settings_card_tile_ready);
}

test "changing settings focus invalidates only the settings tile" {
    defer subject.releaseSettingsRetained();
    defer beginSettingsCard();
    beginSettingsCard();
    defer subject.resetState();

    subject.get().settings_focus = .scaling;
    subject.get().settings_card_tile_ready = true;
    try std.testing.expect(setSettingsFocus(.overlay));
    try std.testing.expectEqual(SettingsFocus.overlay, subject.get().settings_focus);
    try std.testing.expect(!subject.get().settings_card_tile_ready);

    subject.get().settings_card_tile_ready = true;
    try std.testing.expect(!setSettingsFocus(.overlay));
    try std.testing.expect(subject.get().settings_card_tile_ready);
}

test "settings card highlights exactly the focused row" {
    defer subject.resetState();

    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;

    for ([_]SettingsFocus{ .scaling, .overlay, .effect }, 0..) |focus, selected| {
        subject.get().settings_focus = focus;
        renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);
        for (0..3) |index| {
            const y: usize = @intFromFloat(CARD_TOP + SETTINGS_ROW_1_Y + @as(f64, @floatFromInt(index)) * (SETTINGS_ROW_H + SETTINGS_ROW_GAP) + 20);
            try std.testing.expectEqual(index == selected, std.meta.eql(ui.argbFromU32(accent), subject.settings_card_tile[y * SETTINGS_CARD_TILE_W + 20]));
        }
    }
}

test "settings card layout leaves room for footer controls" {
    defer subject.releaseSettingsRetained();
    try std.testing.expect(SETTINGS_ROW_3_Y + SETTINGS_ROW_H < SETTINGS_FOOTER_BASELINE);
    try std.testing.expect(SETTINGS_FOOTER_BASELINE + 34.0 <= @as(f64, @floatFromInt(SETTINGS_CARD_H)));
}

test "settings card keeps unselected row content inside each row" {
    defer subject.resetState();

    subject.get().settings_focus = .effect;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expect(hasOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_1_Y), @intFromFloat(SETTINGS_ROW_1_Y + SETTINGS_ROW_H)));
    try std.testing.expect(hasOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_2_Y), @intFromFloat(SETTINGS_ROW_2_Y + SETTINGS_ROW_H)));
    try expectNoOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_1_Y + SETTINGS_ROW_H), @intFromFloat(SETTINGS_ROW_2_Y));
    try expectNoOpaqueSettingsPixel(0, SETTINGS_CARD_TILE_W, @intFromFloat(SETTINGS_ROW_2_Y + SETTINGS_ROW_H), @intFromFloat(SETTINGS_ROW_3_Y));
}

test "settings card keeps display heading in the header band" {
    defer subject.resetState();

    subject.get().settings_focus = .scaling;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expect(hasOpaqueSettingsPixel(SETTINGS_HEADER_X, 180, @intFromFloat(CARD_TOP), @intFromFloat(CARD_TOP + SETTINGS_ROW_1_Y)));
}

test "settings card reserves top padding above the display heading" {
    defer subject.resetState();

    subject.get().settings_focus = .effect;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    try expectNoOpaqueSettingsPixel(SETTINGS_HEADER_X, 180, @intFromFloat(CARD_TOP), @intFromFloat(CARD_TOP + 8));
    try std.testing.expect(findOpaqueSettingsBounds(SETTINGS_HEADER_X, 180, @intFromFloat(CARD_TOP + 8), @intFromFloat(CARD_TOP + 38)) != null);
}

test "settings card leaves breathing room below the display heading" {
    defer subject.resetState();

    subject.get().settings_focus = .effect;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    const heading = findOpaqueSettingsBounds(SETTINGS_HEADER_X, 180, @intFromFloat(CARD_TOP + 8), @intFromFloat(CARD_TOP + SETTINGS_ROW_1_Y)) orelse return error.ExpectedDisplayHeading;
    const row_top: u32 = @intFromFloat(CARD_TOP + SETTINGS_ROW_1_Y);
    try std.testing.expect(row_top > heading.bottom + 8);
}

test "settings display heading matches the volume typography scale" {
    defer subject.resetState();

    subject.get().settings_focus = .effect;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);

    const bounds = findOpaqueSettingsBounds(SETTINGS_HEADER_X, 180, @intFromFloat(CARD_TOP + 8), @intFromFloat(CARD_TOP + 38)) orelse return error.ExpectedDisplayHeading;
    try std.testing.expect(bounds.right - bounds.left + 1 >= 118);
}

test "settings card places cancel left of apply" {
    defer subject.resetState();

    subject.get().settings_focus = .effect;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
    const accent = 0xffe94560;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, accent);

    const footer_y: u32 = @intFromFloat(SETTINGS_FOOTER_BASELINE);
    try std.testing.expect(hasSettingsPixelColor(ui.argbFromU32(accent), 180, SETTINGS_CARD_TILE_W, footer_y, SETTINGS_CARD_TILE_H));
    try std.testing.expect(!hasSettingsPixelColor(ui.argbFromU32(accent), 0, 180, footer_y, SETTINGS_CARD_TILE_H));
}

test "settings card renders cancel hint filled" {
    defer subject.resetState();

    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;
    subject.get().settings_focus = .effect;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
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
            if (std.meta.eql((&subject.settings_card_tile).*[y * SETTINGS_CARD_TILE_W + x], ui.argbFromU32(fg))) foreground_pixels += 1;
        }
    }
    try std.testing.expect(foreground_pixels > 500);
}

test "settings card renders PlayStation glyphs for apply and cancel" {
    defer subject.resetState();

    const bg = 0xff101010;
    const fg = 0xfff0f0f0;
    const accent = 0xffe94560;
    setSettingsButtonLayout(.playstation);
    subject.get().settings_focus = .effect;
    subject.get().settings_scale_mode = .fit;
    subject.get().settings_display_effect = .off;
    subject.get().settings_overlay_available = false;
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

    try std.testing.expectEqual(ui.argbFromU32(fg), (&subject.settings_card_tile).*[center_y * SETTINGS_CARD_TILE_W + cancel_center_x]);
    try std.testing.expectEqual(
        ui.argbFromU32(ui.accentTextColour(accent, bg, fg)),
        (&subject.settings_card_tile).*[center_y * SETTINGS_CARD_TILE_W + apply_center_x],
    );
}

test "settings card opens focused on scaling" {
    defer subject.resetState();

    subject.get().settings_focus = .effect;
    subject.get().settings_card_tile_ready = true;
    beginSettingsCard();
    const settings_focus_at_open = subject.get().settings_focus;
    try std.testing.expectEqual(SettingsFocus.scaling, settings_focus_at_open);
    try std.testing.expect(!subject.get().settings_card_tile_ready);
}

test "settings highlight begins navigation at its previous row" {
    defer subject.releaseSettingsRetained();
    defer beginSettingsCard();
    beginSettingsCard();
    try std.testing.expect(setSettingsFocus(.overlay));
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
    const y: usize = @intFromFloat(CARD_TOP + SETTINGS_ROW_1_Y + 10);
    try std.testing.expectEqual(ui.argbFromU32(0xffe94560), subject.settings_card_tile[y * SETTINGS_CARD_TILE_W + 20]);
}

test "settings highlight eases for 120 milliseconds and retargets continuously" {
    defer subject.releaseSettingsRetained();
    defer beginSettingsCard();
    beginSettingsCard();
    _ = subject.TestAccess.setSettingsFocusAt(.overlay, 1_000_000_000);
    subject.updateAnimState(1_060_000_000);
    try std.testing.expectApproxEqAbs(@as(f64, 0.875), subject.TestAccess.settingsSelectionPosition(), 0.000001);
    subject.get().settings_card_tile_ready = true;
    _ = subject.TestAccess.setSettingsFocusAt(.scaling, 1_060_000_000);
    try std.testing.expectApproxEqAbs(@as(f64, 0.875), subject.TestAccess.settingsSelectionPosition(), 0.000001);
    subject.updateAnimState(1_120_000_000);
    try std.testing.expectApproxEqAbs(@as(f64, 0.109375), subject.TestAccess.settingsSelectionPosition(), 0.000001);
    try std.testing.expect(!subject.get().settings_card_tile_ready);
    subject.updateAnimState(1_180_000_000);
    try std.testing.expectEqual(@as(f64, 0), subject.TestAccess.settingsSelectionPosition());
    _ = subject.TestAccess.setSettingsFocusAt(.effect, 1_180_000_000);
    beginSettingsCard();
    try std.testing.expectEqual(@as(f64, 0), subject.TestAccess.settingsSelectionPosition());
}

test "settings layouts render the highlight between rows during navigation" {
    defer subject.releaseSettingsRetained();
    defer beginSettingsCard();
    beginSettingsCard();
    _ = subject.TestAccess.setSettingsFocusAt(.overlay, 1_000_000_000);
    subject.updateAnimState(1_060_000_000);
    const accent = 0xffe94560;
    renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, 0xff101010, 0xfff0f0f0, accent);
    const card_top: usize = @intFromFloat(CARD_TOP);
    try std.testing.expectEqual(ui.argbFromU32(accent), subject.settings_card_tile[(card_top + 105) * SETTINGS_CARD_TILE_W + 20]);
    const large = Layout.init(1024, 768, null, 3);
    const tile = renderLayoutTile(std.testing.io, std.testing.allocator, large, .settings, 0, 0xff101010, 0xfff0f0f0, accent);
    const y = 145 + 26 * @as(usize, large.scale);
    try std.testing.expectEqual(ui.argbFromU32(accent), tile.pixels[y * tile.width + 38]);
}

test "settings highlight snaps to its selected row with animations Off" {
    defer subject.releaseSettingsRetained();
    subject.get().animations_enabled = false;
    defer subject.resetState();
    beginSettingsCard();
    defer beginSettingsCard();
    try std.testing.expect(subject.TestAccess.setSettingsFocusAt(.overlay, 1_000));
    try std.testing.expectEqual(@as(f64, 1), subject.TestAccess.settingsSelectionPosition());
}

test "held preview hides settings and release restores the same selection" {
    defer subject.resetState();
    subject.get().active_osd = .settings;
    subject.get().settings_focus = .effect;
    subject.get().settings_hidden = true;
    try std.testing.expect(!subject.osdShouldRender());
    subject.get().settings_hidden = false;
    try std.testing.expect(subject.osdShouldRender());
    try std.testing.expectEqual(subject.SettingsFocus.effect, subject.get().settings_focus);
    subject.get().settings_hidden = true;
    subject.beginSettingsCard();
    try std.testing.expect(subject.osdShouldRender());
}

test "Hide hint changes its glyph with the button layout" {
    defer subject.resetState();
    for ([_]Layout{ Layout.init(752, 560, null, 2), Layout.init(1024, 768, null, 3) }) |layout| {
        const legacy = subject.usesLegacyFlipTiles(layout);
        const x: usize = if (legacy) 28 else 14 * @as(usize, layout.scale);
        const y: usize = if (legacy) @intFromFloat(SETTINGS_FOOTER_BASELINE + 8.0) else 134 * @as(usize, layout.scale);
        var nintendo: [24 * 24]u32 = undefined;
        setSettingsButtonLayout(.nintendo);
        const first = renderLayoutTile(std.testing.io, std.testing.allocator, layout, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
        for (0..24) |row| {
            for (0..24) |col| nintendo[row * 24 + col] = @bitCast(first.pixels[(y + row) * first.width + x + col]);
        }
        setSettingsButtonLayout(.playstation);
        const second = renderLayoutTile(std.testing.io, std.testing.allocator, layout, .settings, 0, 0xff101010, 0xfff0f0f0, 0xffe94560);
        var changed = false;
        for (0..24) |row| {
            for (0..24) |col| {
                if (nintendo[row * 24 + col] != @as(u32, @bitCast(second.pixels[(y + row) * second.width + x + col]))) changed = true;
            }
        }
        try std.testing.expect(changed);
    }
}
