//! Composites OSD tiles into framebuffer pages.
const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");

/// Gives framebuffer storage bytes.
pub const BUF_SIZE: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;

fn clearOpaqueBlack(bytes: []u8) void {
    @memset(bytes, 0);
    var alpha_index: usize = 3;
    while (alpha_index < bytes.len) : (alpha_index += 4) bytes[alpha_index] = 0xff;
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
}
