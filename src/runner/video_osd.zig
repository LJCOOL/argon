//! Composites OSD tiles into framebuffer pages.
const device = @import("device");
const z2d = @import("z2d");

/// Gives framebuffer storage bytes.
pub const BUF_SIZE: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;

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
