//! Native host simulation checks for Brick-sized launcher frames.
const std = @import("std");
const device = @import("device");
const Layout = @import("ui_layout");
const z2d = @import("z2d");
const charging_render = @import("charging_render");

test "selected simulated Brick has native geometry and scale" {
    try std.testing.expectEqual(@as(u32, 1024), device.config.screen_width);
    try std.testing.expectEqual(@as(u32, 768), device.config.screen_height);
    try std.testing.expectEqual(@as(u8, 3), device.config.default_ui_scale);
    try std.testing.expectEqual(@as(u32, 4096), device.config.screen_width * device.config.bytes_per_pixel);
    try std.testing.expectEqual(@as(u32, 3_145_728), device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel);
    try std.testing.expectEqualStrings("BRICK SIMULATOR", device.device_display_name);
}

test "simulated Brick charging screen renders a native full frame" {
    const layout = Layout.init(device.config.screen_width, device.config.screen_height, null, device.config.default_ui_scale);
    const row_pitch = layout.px(Layout.row_pitch);
    try std.testing.expectEqual(@as(u8, 3), layout.scale);
    try std.testing.expectEqual(@as(u32, 66), row_pitch);
    try std.testing.expectEqual(@as(u32, 48), layout.px(Layout.body_font));
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, device.config.screen_width, device.config.screen_height);
    defer surface.deinit(std.testing.allocator);
    try charging_render.drawFrame(std.testing.allocator, std.testing.io, &surface, layout, 50, true, 0xff000000, 0xffffffff, 0xffffffff);
    const pixels = surface.image_surface_argb.buf;
    try std.testing.expectEqual(@as(usize, 786_432), pixels.len);
    const bg: z2d.pixel.ARGB = @bitCast(@as(u32, 0xff000000));
    try std.testing.expect(!std.meta.eql(bg, pixels[(device.config.screen_height - 1 - 200) * device.config.screen_width + (device.config.screen_width - 1 - 510)])); // battery
    var text_pixels: usize = 0;
    for (380..465) |y| for (435..595) |x| {
        if (!std.meta.eql(bg, pixels[y * device.config.screen_width + x])) text_pixels += 1;
    };
    try std.testing.expect(text_pixels > 50); // charging text at 3x
    try std.testing.expect(std.meta.eql(bg, pixels[0]));
    try std.testing.expect(std.meta.eql(bg, pixels[pixels.len - 1]));
}
