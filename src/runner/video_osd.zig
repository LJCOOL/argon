//! Composites OSD tiles into framebuffer pages.
const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const osd = @import("osd");

/// Gives framebuffer storage bytes.
pub const BUF_SIZE: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;

fn clearOpaqueBlack(bytes: []u8) void {
    const pixels = std.mem.bytesAsSlice(u32, bytes);
    @memset(pixels, 0xff000000);
}

/// Clears framebuffer border pixels outside the rendered viewport.
pub fn clearOutsideViewport(buf: *[BUF_SIZE]u8, x_offset: u32, y_offset: u32, draw_w: u32, draw_h: u32) void {
    const fb_w = device.config.screen_width;
    const fb_h = device.config.screen_height;
    const row_stride = fb_w * 4;
    const left = @min(x_offset, fb_w);
    const top = @min(y_offset, fb_h);
    const right = @min(x_offset +| draw_w, fb_w);
    const bottom = @min(y_offset +| draw_h, fb_h);

    if (top > 0) clearOpaqueBlack(buf[0 .. top * row_stride]);
    if (bottom < fb_h) clearOpaqueBlack(buf[bottom * row_stride ..]);

    if (left > 0 or right < fb_w) {
        var row = top;
        while (row < bottom) : (row += 1) {
            const row_base = @as(usize, row) * row_stride;
            if (left > 0) clearOpaqueBlack(buf[row_base .. row_base + @as(usize, left) * 4]);
            if (right < fb_w) clearOpaqueBlack(buf[row_base + @as(usize, right) * 4 .. row_base + row_stride]);
        }
    }
}

/// Blends a tile into caller-owned bytes.
pub fn compositeCardTileBgra(buf: *[BUF_SIZE]u8, tile: []const z2d.pixel.ARGB, tile_w: u32, tile_h: u32, card_x_logical: u32, card_y_logical: u32) void {
    var src_y: u32 = 0;
    while (src_y < tile_h) : (src_y += 1) {
        var src_x: u32 = 0;
        while (src_x < tile_w) : (src_x += 1) {
            const src = tile[@as(usize, src_y) * tile_w + src_x];
            if (src.a == 0) continue;
            const logical_x = card_x_logical + src_x;
            const logical_y = card_y_logical + src_y;
            if (logical_x >= device.config.screen_width or logical_y >= device.config.screen_height) continue;
            const px = (device.config.screen_width - 1) - logical_x;
            const py = (device.config.screen_height - 1) - logical_y;
            const index = (@as(usize, py) * device.config.screen_width + px) * 4;
            if (index + 3 >= BUF_SIZE) continue;
            if (src.a == 255) {
                buf[index + 0] = src.b;
                buf[index + 1] = src.g;
                buf[index + 2] = src.r;
                buf[index + 3] = 0xff;
            } else {
                const inv_alpha: u32 = 255 - src.a;
                buf[index + 0] = @intCast(@as(u32, src.b) + @as(u32, buf[index + 0]) * inv_alpha / 255);
                buf[index + 1] = @intCast(@as(u32, src.g) + @as(u32, buf[index + 1]) * inv_alpha / 255);
                buf[index + 2] = @intCast(@as(u32, src.r) + @as(u32, buf[index + 2]) * inv_alpha / 255);
                buf[index + 3] = 0xff;
            }
        }
    }
}

/// Clears a card region while stale OSD frames remain eligible for cleanup.
pub fn clearCardRegion(
    buf: *[BUF_SIZE]u8,
    clear_frames: u32,
    x_offset: u32,
    y_offset: u32,
    draw_w: u32,
    draw_h: u32,
    card_x_logical: u32,
    card_w: u32,
    card_y_final: u32,
    card_h: u32,
) void {
    if (clear_frames == 0) return;
    const card_x_end = card_x_logical + card_w;
    const card_y_end = card_y_final + card_h;
    const covers_x = x_offset <= card_x_logical and (x_offset + draw_w) >= card_x_end;
    const covers_y = y_offset <= card_y_final and (y_offset + draw_h) >= card_y_end;
    if (covers_x and covers_y) return;
    var row: u32 = 0;
    while (row < card_h) : (row += 1) {
        var col: u32 = 0;
        while (col < card_w) : (col += 1) {
            const px: u32 = (device.config.screen_width - 1) - (card_x_logical + col);
            const py: u32 = (device.config.screen_height - 1) - (card_y_final + row);
            if (px >= device.config.screen_width or py >= device.config.screen_height) continue;
            const idx: usize = (@as(usize, py) * device.config.screen_width + @as(usize, px)) * 4;
            if (idx + 3 >= BUF_SIZE) continue;
            buf[idx + 0] = 0x00;
            buf[idx + 1] = 0x00;
            buf[idx + 2] = 0x00;
            buf[idx + 3] = 0xFF;
        }
    }
}

/// Clears the settings card using its production width, position, and bottom margin.
pub fn clearSettingsCardRegion(buf: *[BUF_SIZE]u8, clear_frames: u32, x_offset: u32, y_offset: u32, draw_w: u32, draw_h: u32) void {
    const card_x_logical = (device.config.screen_width - osd.SETTINGS_CARD_W) / 2;
    clearCardRegion(buf, clear_frames, x_offset, y_offset, draw_w, draw_h, card_x_logical, osd.SETTINGS_CARD_W, osd.SETTINGS_CARD_Y_FINAL, osd.SETTINGS_CARD_H);
}

/// Composites the settings card or clears its stale region.
pub fn compositeSettingsCard(
    buf: *[BUF_SIZE]u8,
    tile: []const z2d.pixel.ARGB,
    active: bool,
    animated_y: u32,
    clear_frames: u32,
    x_offset: u32,
    y_offset: u32,
    draw_w: u32,
    draw_h: u32,
) void {
    const card_x_logical = (device.config.screen_width - osd.SETTINGS_CARD_W) / 2;
    if (active) {
        compositeCardTileBgra(buf, tile, osd.SETTINGS_CARD_TILE_W, osd.SETTINGS_CARD_TILE_H, card_x_logical, animated_y);
    } else {
        clearSettingsCardRegion(buf, clear_frames, x_offset, y_offset, draw_w, draw_h);
    }
}

test "clearOutsideViewport clears unrendered bars and preserves game pixels" {
    var frame: [BUF_SIZE]u8 = undefined;
    @memset(&frame, 0x7b);

    clearOutsideViewport(&frame, 56, 40, 640, 480);

    const sentinel = [_]u8{ 0x7b, 0x7b, 0x7b, 0x7b };
    const black = [_]u8{ 0x00, 0x00, 0x00, 0xff };
    const inside_index = (@as(usize, 100) * device.config.screen_width + 100) * 4;
    const side_index = (@as(usize, 200) * device.config.screen_width) * 4;
    const bottom_index = (@as(usize, device.config.screen_height - 1) * device.config.screen_width + 300) * 4;

    try std.testing.expectEqualSlices(u8, &sentinel, frame[inside_index..][0..4]);
    try std.testing.expectEqualSlices(u8, &black, frame[side_index..][0..4]);
    try std.testing.expectEqualSlices(u8, &black, frame[bottom_index..][0..4]);

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        var x: u32 = 0;
        while (x < device.config.screen_width) : (x += 1) {
            const index = (@as(usize, y) * device.config.screen_width + x) * 4;
            const expected = if (x < 56 or x >= 696 or y < 40 or y >= 520) &black else &sentinel;
            try std.testing.expectEqualSlices(u8, expected, frame[index..][0..4]);
        }
    }
}

test "settings card compositor clears the widened right edge" {
    const settings_card_w = osd.SETTINGS_CARD_W;
    const settings_card_h = osd.SETTINGS_CARD_H;
    const settings_card_x: u32 = (device.config.screen_width - settings_card_w) / 2;
    const settings_card_y: u32 = device.config.screen_height - 80 - settings_card_h;

    var frame: [BUF_SIZE]u8 = undefined;
    @memset(&frame, 0x7f);

    const logical_x = settings_card_x + settings_card_w - 4;
    const logical_y = settings_card_y + settings_card_h / 2;
    const pixel_x = device.config.screen_width - 1 - logical_x;
    const pixel_y = device.config.screen_height - 1 - logical_y;
    const pixel_index = (@as(usize, pixel_y) * device.config.screen_width + pixel_x) * 4;

    compositeSettingsCard(&frame, &[_]z2d.pixel.ARGB{}, false, 0, 1, 0, 0, 0, 0);

    try std.testing.expectEqual(@as(u8, 0x00), frame[pixel_index + 0]);
    try std.testing.expectEqual(@as(u8, 0x00), frame[pixel_index + 1]);
    try std.testing.expectEqual(@as(u8, 0x00), frame[pixel_index + 2]);
    try std.testing.expectEqual(@as(u8, 0xff), frame[pixel_index + 3]);
}
