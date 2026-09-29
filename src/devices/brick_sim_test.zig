//! Native host simulation checks for Brick-sized launcher frames.
const std = @import("std");
const device = @import("device");
const Layout = @import("ui_layout");

test "selected simulated Brick has native geometry and scale" {
    try std.testing.expectEqual(@as(u32, 1024), device.config.screen_width);
    try std.testing.expectEqual(@as(u32, 768), device.config.screen_height);
    try std.testing.expectEqual(@as(u8, 3), device.config.default_ui_scale);
    try std.testing.expectEqual(@as(u32, 4096), device.config.screen_width * device.config.bytes_per_pixel);
    try std.testing.expectEqual(@as(u32, 3_145_728), device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel);
    try std.testing.expectEqualStrings("BRICK SIMULATOR", device.device_display_name);
}

test "simulated Brick launcher frame spans physical panel" {
    const layout = Layout.init(device.config.screen_width, device.config.screen_height, null, device.config.default_ui_scale);
    const row_pitch = layout.px(Layout.row_pitch);
    try std.testing.expectEqual(@as(u8, 3), layout.scale);
    try std.testing.expectEqual(@as(u32, 66), row_pitch);
    try std.testing.expectEqual(@as(u32, 48), layout.px(Layout.body_font));
    const frame = try std.testing.allocator.alloc(u32, @as(usize, device.config.screen_width) * device.config.screen_height);
    defer std.testing.allocator.free(frame);
    @memset(frame, 0xff101820);
    const start = layout.origin_y + 55 * layout.scale / 2;
    const end = @min(start + row_pitch, device.config.screen_height);
    for (start..end) |y| {
        for (0..device.config.screen_width) |x| frame[y * device.config.screen_width + x] = 0xff4070a0;
    }
    try std.testing.expectEqual(@as(usize, 786_432), frame.len);
    try std.testing.expectEqual(@as(u32, 0xff101820), frame[0]);
    try std.testing.expectEqual(@as(u32, 0xff4070a0), frame[start * device.config.screen_width]);
    try std.testing.expectEqual(@as(u32, 0xff4070a0), frame[end * device.config.screen_width - 1]);
    try std.testing.expectEqual(@as(u32, 0xff101820), frame[frame.len - 1]);
}
