//! Exercises video overlay behavior and regression cases.

const fixtures = @import("fixtures.zig");
const OsdTile = fixtures.OsdTile;
const OverlaySpan = fixtures.OverlaySpan;
const SoftwareFrame = fixtures.SoftwareFrame;
const activeOsdState = fixtures.activeOsdState;
const activeOsdTile = fixtures.activeOsdTile;
const tileRect = fixtures.tileRect;
const visibleOsdTile = fixtures.visibleOsdTile;
const device = fixtures.device;
const framebuffer = fixtures.framebuffer;
const libretro = fixtures.libretro;
const osd = fixtures.osd;
const osd_state = fixtures.osd_state;
const resetState = fixtures.resetState;
const std = fixtures.std;
const subject = fixtures.subject;
const z2d = fixtures.z2d;

const copyOverlayLayer = subject.TestAccess.copyOverlayLayer;

const copyTileLayer = subject.TestAccess.copyTileLayer;

const copyTileRows = subject.TestAccess.copyTileRows;

const prepareCachedOverlayLayer = subject.TestAccess.prepareCachedOverlayLayer;

const setOsdThemeColours = subject.setOsdThemeColours;

test "tile-layer copy preserves alpha and padded rows" {
    const tile = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0x33, .a = 0x7f },
        .{ .b = 0x44, .g = 0x55, .r = 0x66, .a = 0xee },
        .{ .b = 0x77, .g = 0x88, .r = 0x99, .a = 0x01 },
        .{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0xff },
    };
    var layer = [_]u8{0xaa} ** (16 * 2);

    try std.testing.expect(copyTileLayer(layer[0..], 16, tile[0..], 2, 2));
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[0]), layer[0..4]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[1]), layer[4..8]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[2]), layer[16..20]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[3]), layer[20..24]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 8), layer[8..16]);
}

test "tile-row copy rewrites only the given rows" {
    const tile = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0x33, .a = 0x7f },
        .{ .b = 0x44, .g = 0x55, .r = 0x66, .a = 0xee },
        .{ .b = 0x77, .g = 0x88, .r = 0x99, .a = 0x01 },
        .{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0xff },
    };
    var layer = [_]u8{0xaa} ** (16 * 2);

    try std.testing.expect(copyTileRows(layer[0..], 16, tile[0..], 2, 2, 1, 2));
    try std.testing.expectEqualSlices(u8, &([_]u8{0xaa} ** 16), layer[0..16]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[2]), layer[16..20]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[3]), layer[20..24]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xaa} ** 8), layer[24..32]);
    try std.testing.expect(!copyTileRows(layer[0..], 16, tile[0..], 2, 2, 1, 3));
}

test "overlay-layer copy clears and packs every span" {
    const spans = [_]OverlaySpan{
        .{ .dst_offset = 1, .len = 2 },
        .{ .dst_offset = 5, .len = 1 },
    };
    const pixels = [_]u32{ 0x7f112233, 0xee445566, 0x0199aabb };
    var layer = [_]u8{0xaa} ** 32;

    try std.testing.expect(copyOverlayLayer(layer[0..], spans[0..], pixels[0..]));
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 4), layer[0..4]);
    try std.testing.expectEqual(@as(u32, 0x7f112233), std.mem.readInt(u32, layer[4..8], .little));
    try std.testing.expectEqual(@as(u32, 0xee445566), std.mem.readInt(u32, layer[8..12], .little));
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 4), layer[12..16]);
    try std.testing.expectEqual(@as(u32, 0x0199aabb), std.mem.readInt(u32, layer[20..24], .little));
}

test "overlay layer is copied only after invalidation" {
    const spans = [_]OverlaySpan{.{ .dst_offset = 0, .len = 1 }};
    const pixels = [_]u32{0xff112233};
    var layer = [_]u8{0} ** 8;
    var ready = false;

    try std.testing.expect(prepareCachedOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expect(ready);
    layer[0] = 0xaa;
    try std.testing.expect(prepareCachedOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expectEqual(@as(u8, 0xaa), layer[0]);

    ready = false;
    try std.testing.expect(prepareCachedOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expectEqual(@as(u32, 0xff112233), std.mem.readInt(u32, layer[0..4], .little));
}

test "off-screen active OSD is not requested as a visible tile" {
    resetState();
    defer resetState();

    osd.get().active_osd = .volume;
    osd.get().anim_state = .appearing;
    osd.get().anim_t = 0.0;
    osd.get().strip_tile_ready = true;
    @memset(&osd.strip_tile, z2d.pixel.ARGB{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const tile = activeOsdTile() orelse return error.ExpectedOffscreenOsdTile;
    try std.testing.expect(tile.logical_y >= device.config.screen_height);
    try std.testing.expect(visibleOsdTile(activeOsdState()) == null);
    try std.testing.expect(tileRect(visibleOsdTile(activeOsdState())) == null);
}
test "partially visible OSD requests a tile clipped at the screen bottom" {
    resetState();
    defer resetState();

    osd.get().active_osd = .volume;
    osd.get().anim_state = .appearing;
    osd.get().anim_t = 0.5;
    osd.get().strip_tile_ready = true;
    @memset(&osd.strip_tile, z2d.pixel.ARGB{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const state = activeOsdState();
    const tile = switch (state) {
        .visible => |value| value,
        else => return error.ExpectedVisibleOsdTile,
    };
    try std.testing.expectEqual(@as(u32, 513), tile.logical_y);
    try std.testing.expectEqual(@as(u32, 560 - 513), tile.height);

    const rect = tileRect(tile) orelse return error.ExpectedTileRect;
    try std.testing.expectEqual(tile.logical_x, rect.x);
    try std.testing.expectEqual(tile.logical_y, rect.y);
    try std.testing.expectEqual(tile.width, rect.width);
    try std.testing.expectEqual(tile.height, rect.height);
}
test "dismissed OSD requests no tile" {
    const old_clear_frames = osd_state.osd_clear_frames;
    defer osd.resetState();
    defer {
        osd_state.osd_clear_frames = old_clear_frames;
    }

    osd.get().active_osd = .none;
    osd_state.osd_clear_frames = 2;
    try std.testing.expect(activeOsdTile() == null);
    try std.testing.expect(tileRect(visibleOsdTile(activeOsdState())) == null);
}
test "OSD theme update stores accent and invalidates changed tile colours" {
    const old_bg = framebuffer.g_osd_bg;
    const old_fg = framebuffer.g_osd_fg;
    const old_accent = framebuffer.g_osd_accent;
    defer osd.resetState();
    defer {
        framebuffer.g_osd_bg = old_bg;
        framebuffer.g_osd_fg = old_fg;
        framebuffer.g_osd_accent = old_accent;
    }

    osd.get().card_tile_ready = true;
    osd.get().ff_badge_tile_ready = true;
    osd.get().hints_card_tile_ready = true;
    osd.get().settings_card_tile_ready = true;
    osd.get().strip_tile_ready = true;
    setOsdThemeColours(0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expectEqual(@as(u32, 0xffe94560), framebuffer.g_osd_accent);
    try std.testing.expect(!osd.get().card_tile_ready);
    try std.testing.expect(!osd.get().ff_badge_tile_ready);
    try std.testing.expect(!osd.get().hints_card_tile_ready);
    try std.testing.expect(!osd.get().settings_card_tile_ready);
    try std.testing.expect(!osd.get().strip_tile_ready);
}
