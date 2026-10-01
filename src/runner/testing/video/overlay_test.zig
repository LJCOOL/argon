//! Exercises video overlay behavior and regression cases.

const fixtures = @import("fixtures.zig");
const MiGfxTile = fixtures.MiGfxTile;
const OverlaySpan = fixtures.OverlaySpan;
const SoftwareFrame = fixtures.SoftwareFrame;
const activeMiGfxOsdState = fixtures.activeMiGfxOsdState;
const activeMiGfxOsdTile = fixtures.activeMiGfxOsdTile;
const buildMiGfxFramePlan = fixtures.buildMiGfxFramePlan;
const device = fixtures.device;
const framebuffer = fixtures.framebuffer;
const libretro = fixtures.libretro;
const mi_gfx = fixtures.mi_gfx;
const osd = fixtures.osd;
const osd_state = fixtures.osd_state;
const resetState = fixtures.resetState;
const std = fixtures.std;
const subject = fixtures.subject;
const z2d = fixtures.z2d;

const copyMiGfxOverlayLayer = subject.TestAccess.copyMiGfxOverlayLayer;

const copyMiGfxTileLayer = subject.TestAccess.copyMiGfxTileLayer;

const prepareCachedMiGfxOverlayLayer = subject.TestAccess.prepareCachedMiGfxOverlayLayer;

const setOsdThemeColours = subject.setOsdThemeColours;

test "MI_GFX tile-layer copy preserves alpha and padded rows" {
    const tile = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0x33, .a = 0x7f },
        .{ .b = 0x44, .g = 0x55, .r = 0x66, .a = 0xee },
        .{ .b = 0x77, .g = 0x88, .r = 0x99, .a = 0x01 },
        .{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0xff },
    };
    var layer = [_]u8{0xaa} ** (16 * 2);

    try std.testing.expect(copyMiGfxTileLayer(layer[0..], 16, tile[0..], 2, 2));
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[0]), layer[0..4]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[1]), layer[4..8]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[2]), layer[16..20]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[3]), layer[20..24]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 8), layer[8..16]);
}

test "MI_GFX overlay-layer copy clears and packs every span" {
    const spans = [_]OverlaySpan{
        .{ .dst_offset = 1, .len = 2 },
        .{ .dst_offset = 5, .len = 1 },
    };
    const pixels = [_]u32{ 0x7f112233, 0xee445566, 0x0199aabb };
    var layer = [_]u8{0xaa} ** 32;

    try std.testing.expect(copyMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..]));
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 4), layer[0..4]);
    try std.testing.expectEqual(@as(u32, 0x7f112233), std.mem.readInt(u32, layer[4..8], .little));
    try std.testing.expectEqual(@as(u32, 0xee445566), std.mem.readInt(u32, layer[8..12], .little));
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 4), layer[12..16]);
    try std.testing.expectEqual(@as(u32, 0x0199aabb), std.mem.readInt(u32, layer[20..24], .little));
}

test "MI_GFX overlay layer is copied only after invalidation" {
    const spans = [_]OverlaySpan{.{ .dst_offset = 0, .len = 1 }};
    const pixels = [_]u32{0xff112233};
    var layer = [_]u8{0} ** 8;
    var ready = false;

    try std.testing.expect(prepareCachedMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expect(ready);
    layer[0] = 0xaa;
    try std.testing.expect(prepareCachedMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expectEqual(@as(u8, 0xaa), layer[0]);

    ready = false;
    try std.testing.expect(prepareCachedMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expectEqual(@as(u32, 0xff112233), std.mem.readInt(u32, layer[0..4], .little));
}

test "MI_GFX frame plan orders clear effects overlay OSD and badge" {
    const source_pixel: u32 = 0;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source_pixel),
        .width = 320,
        .height = 240,
        .pitch = 320 * 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    const logical_x: u32 = 100;
    const logical_y: u32 = 200;
    const tile_w: u32 = 80;
    const tile_h: u32 = 40;
    const tile_pixels = [_]z2d.pixel.ARGB{.{ .b = 1, .g = 2, .r = 3, .a = 0x7f }};
    const tile = MiGfxTile{
        .pixels = tile_pixels[0..],
        .width = tile_w,
        .height = tile_h,
        .logical_x = logical_x,
        .logical_y = logical_y,
    };
    var lease: mi_gfx.FrameLease = .{};

    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = frame,
            .back = 1,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 12,
            .y_offset = 20,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
            .effect_source = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 240, .stride_bytes = 16, .used_bytes = 3840 },
            .overlay_source = .{ .kind = .overlay, .padd = 0, .width = 752, .height = 560, .stride_bytes = 3008, .used_bytes = 1684480 },
            .osd_source = .{ .kind = .osd, .padd = 0, .width = tile_w, .height = tile_h, .stride_bytes = 3008, .used_bytes = 120320 },
            .badge_source = .{ .kind = .badge, .padd = 0, .width = osd.FF_BADGE_W, .height = osd.BADGE_H, .stride_bytes = 320, .used_bytes = 10240 },
            .effect = .scanlines,
            .overlay_active = true,
            .osd_tile = tile,
            .badge_active = true,
        },
    ));

    const plan = &lease.plan;
    try std.testing.expectEqual(mi_gfx.SourceKind.clear, plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(mi_gfx.SourceKind.overlay, plan.ops[3].blend.source.kind);
    try std.testing.expectEqual(@as(u32, 752 - logical_x - tile_w), plan.ops[4].blend.dst_x);
    try std.testing.expectEqual(@as(u32, 560 - logical_y - tile_h), plan.ops[4].blend.dst_y);
    try std.testing.expectEqual(mi_gfx.SourceKind.badge, plan.ops[5].blend.source.kind);
    try std.testing.expectEqual(@as(u8, 6), plan.op_count);
}

test "MI_GFX off-screen active OSD keeps a clear-and-core plan" {
    resetState();
    defer resetState();

    osd.active_osd = .volume;
    osd.anim_state = .appearing;
    osd.anim_t = 0.0;
    osd.strip_tile_ready = true;
    @memset(&osd.strip_tile, z2d.pixel.ARGB{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const tile = activeMiGfxOsdTile() orelse return error.ExpectedOffscreenOsdTile;
    try std.testing.expect(tile.logical_y >= device.config.screen_height);

    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 0,
            .y_offset = 0,
            .draw_w = device.config.screen_width,
            .draw_h = device.config.screen_height,
            .safe_w = device.config.screen_width,
            .safe_h = device.config.screen_height,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
            .osd_tile = tile,
        },
    ));
    try std.testing.expectEqual(@as(u8, 2), lease.plan.op_count);
}

test "MI_GFX partially visible OSD clips its tile at the screen bottom" {
    resetState();
    defer resetState();

    osd.active_osd = .volume;
    osd.anim_state = .appearing;
    osd.anim_t = 0.5;
    osd.strip_tile_ready = true;
    @memset(&osd.strip_tile, z2d.pixel.ARGB{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const state = activeMiGfxOsdState();
    const tile = switch (state) {
        .visible => |value| value,
        else => return error.ExpectedVisibleOsdTile,
    };
    try std.testing.expectEqual(@as(u32, 513), tile.logical_y);
    try std.testing.expectEqual(@as(u32, 560 - 513), tile.height);

    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    const tile_stride_bytes: u32 = 3008;
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 0,
            .y_offset = 0,
            .draw_w = device.config.screen_width,
            .draw_h = device.config.screen_height,
            .safe_w = device.config.screen_width,
            .safe_h = device.config.screen_height,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
            .osd_source = .{ .kind = .osd, .padd = 0, .width = tile.width, .height = tile.height, .stride_bytes = tile_stride_bytes, .used_bytes = tile.height * tile_stride_bytes },
            .osd_tile = tile,
        },
    ));

    try std.testing.expectEqual(@as(u8, 3), lease.plan.op_count);
    try std.testing.expectEqual(mi_gfx.SourceKind.osd, lease.plan.ops[2].blend.source.kind);
    try std.testing.expectEqual(tile.height, lease.plan.ops[2].blend.source.height);
    try std.testing.expectEqual(tile.height * tile_stride_bytes, lease.plan.ops[2].blend.source.used_bytes);
    try std.testing.expectEqual(tile.width, lease.plan.ops[2].blend.dst_w);
    try std.testing.expectEqual(tile.height, lease.plan.ops[2].blend.dst_h);
    try std.testing.expectEqual(@as(u32, 0), lease.plan.ops[2].blend.dst_y);
}

test "MI_GFX dismissed OSD keeps the clear and omits a tile" {
    const old_active_osd = osd.active_osd;
    const old_clear_frames = osd_state.osd_clear_frames;
    defer {
        osd.active_osd = old_active_osd;
        osd_state.osd_clear_frames = old_clear_frames;
    }

    osd.active_osd = .none;
    osd_state.osd_clear_frames = 2;
    try std.testing.expect(activeMiGfxOsdTile() == null);

    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 0,
            .y_offset = 0,
            .draw_w = 752,
            .draw_h = 560,
            .safe_w = 752,
            .safe_h = 560,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
        },
    ));
    try std.testing.expectEqual(mi_gfx.SourceKind.clear, lease.plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(@as(u8, 2), lease.plan.op_count);
}

test "OSD theme update stores accent and invalidates changed tile colours" {
    const old_bg = framebuffer.g_osd_bg;
    const old_fg = framebuffer.g_osd_fg;
    const old_accent = framebuffer.g_osd_accent;
    const old_card_ready = osd.card_tile_ready;
    const old_ff_ready = osd.ff_badge_tile_ready;
    const old_hints_ready = osd.hints_card_tile_ready;
    const old_settings_ready = osd.settings_card_tile_ready;
    const old_strip_ready = osd.strip_tile_ready;
    defer {
        framebuffer.g_osd_bg = old_bg;
        framebuffer.g_osd_fg = old_fg;
        framebuffer.g_osd_accent = old_accent;
        osd.card_tile_ready = old_card_ready;
        osd.ff_badge_tile_ready = old_ff_ready;
        osd.hints_card_tile_ready = old_hints_ready;
        osd.settings_card_tile_ready = old_settings_ready;
        osd.strip_tile_ready = old_strip_ready;
    }

    osd.card_tile_ready = true;
    osd.ff_badge_tile_ready = true;
    osd.hints_card_tile_ready = true;
    osd.settings_card_tile_ready = true;
    osd.strip_tile_ready = true;
    setOsdThemeColours(0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expectEqual(@as(u32, 0xffe94560), framebuffer.g_osd_accent);
    try std.testing.expect(!osd.card_tile_ready);
    try std.testing.expect(!osd.ff_badge_tile_ready);
    try std.testing.expect(!osd.hints_card_tile_ready);
    try std.testing.expect(!osd.settings_card_tile_ready);
    try std.testing.expect(!osd.strip_tile_ready);
}
