const std = @import("std");
const brick = @import("brick.zig");

test "brick config pins the spec values" {
    const c = brick.config;
    try std.testing.expectEqual(@as(u32, 1024), c.screen_width);
    try std.testing.expectEqual(@as(u32, 768), c.screen_height);
    try std.testing.expectEqual(@as(u32, 4), c.bytes_per_pixel);
    try std.testing.expectEqualStrings("/dev/fb0", c.fb_device);
    try std.testing.expectEqual(.upright, c.panel_orientation);
    try std.testing.expectEqualStrings("BRICK", c.device_display_name);
    try std.testing.expectEqual(@as(u8, 3), c.default_ui_scale);

    try std.testing.expect(c.capabilities.headphone_jack);
    try std.testing.expect(!c.capabilities.speaker_amp);
    try std.testing.expect(!c.capabilities.lid_sensor);
    try std.testing.expect(!c.capabilities.overclock);

    try std.testing.expectEqual(@as(u16, 305), c.KEY_A);
    try std.testing.expectEqual(@as(u16, 304), c.KEY_B);
    try std.testing.expectEqual(@as(u16, 308), c.KEY_X);
    try std.testing.expectEqual(@as(u16, 307), c.KEY_Y);

    try std.testing.expectEqual(@as(u16, 310), c.KEY_L);
    try std.testing.expectEqual(@as(u16, 311), c.KEY_R);
    try std.testing.expectEqual(@as(u16, 312), c.KEY_L2);
    try std.testing.expectEqual(@as(u16, 313), c.KEY_R2);

    try std.testing.expectEqual(@as(u16, 314), c.KEY_SELECT);
    try std.testing.expectEqual(@as(u16, 315), c.KEY_START);
    try std.testing.expectEqual(@as(u16, 316), c.KEY_MENU);
    try std.testing.expectEqual(@as(u16, 115), c.KEY_VOL_UP);
    try std.testing.expectEqual(@as(u16, 114), c.KEY_VOL_DOWN);
    try std.testing.expectEqual(@as(u16, 116), c.KEY_POWER);

    try std.testing.expectEqual(@as(u16, 544), c.KEY_UP);
    try std.testing.expectEqual(@as(u16, 545), c.KEY_DOWN);
    try std.testing.expectEqual(@as(u16, 546), c.KEY_LEFT);
    try std.testing.expectEqual(@as(u16, 547), c.KEY_RIGHT);

    try std.testing.expectEqualStrings("aarch64-gnu-glibc217", brick.profile_id);
}

test "brick cpu clock never maps registers" {
    try std.testing.expectError(error.OpenFailed, brick.cpu_clock.mapRegisters());
}

test "every device exposes input start" {
    inline for (.{ brick, @import("flip.zig") }) |dev| {
        try std.testing.expect(@hasDecl(dev, "input"));
        const ret = @typeInfo(@TypeOf(dev.input.start)).@"fn".return_type.?;
        try std.testing.expectEqual(error{InputUnavailable}!void, ret);
    }
}

test "brick consumers read the merged input device" {
    try std.testing.expectEqualStrings("/tmp/argon-input", brick.config.input_device);
}

test "Brick levels persist apart from the Flip's" {
    const flip = @import("flip.zig");
    try std.testing.expect(std.mem.endsWith(u8, brick.brightness_persist_path, "/brightness-brick"));
    try std.testing.expect(std.mem.endsWith(u8, brick.volume_persist_path, "/volume-brick"));
    try std.testing.expect(!std.mem.eql(u8, brick.brightness_persist_path, flip.brightness_persist_path));
    try std.testing.expect(!std.mem.eql(u8, brick.volume_persist_path, flip.volume_persist_path));
}

test "headphone switch bit 2 reads as plugged" {
    try std.testing.expect(brick.headphoneInserted(.{ 0b100, 0, 0, 0, 0, 0, 0, 0 }));
    try std.testing.expect(!brick.headphoneInserted(.{ 0b010, 0, 0, 0, 0, 0, 0, 0 }));
}

test "Brick UI scale is stored under its own key" {
    try std.testing.expectEqualStrings("ui_scale_brick", brick.ui_scale_setting_key);
    try std.testing.expectEqualStrings("ui_scale", @import("flip.zig").ui_scale_setting_key);
}
