const std = @import("std");
const xu = @import("xu_mini_m.zig");
const device_profiles = @import("device_profiles");

test "xu config matches spec" {
    const c = xu.config;
    try std.testing.expectEqual(@as(u32, 640), c.screen_width);
    try std.testing.expectEqual(@as(u32, 480), c.screen_height);
    try std.testing.expectEqual(@as(u8, 2), c.default_ui_scale);
    try std.testing.expectEqual(@as(u32, 4), c.bytes_per_pixel);
    try std.testing.expectEqualStrings("/dev/fb0", c.fb_device);
    try std.testing.expectEqualStrings("/tmp/argon-input", c.input_device);
    // The 480x640 portrait panel shows the logical screen a quarter turn clockwise; the display applies it.
    try std.testing.expectEqual(.rotated_90, c.panel_orientation);
    try std.testing.expectEqualStrings("XU MINI M", c.device_display_name);
    try std.testing.expectEqualStrings("XU MINI M", xu.device_display_name);

    try std.testing.expect(c.capabilities.headphone_jack);
    try std.testing.expect(!c.capabilities.speaker_amp);
    try std.testing.expect(!c.capabilities.lid_sensor);
    try std.testing.expect(!c.capabilities.overclock);
    try std.testing.expect(!c.capabilities.rgb_lights);
    try std.testing.expect(!c.capabilities.suspend_to_ram);

    try std.testing.expect(std.mem.endsWith(u8, xu.brightness_persist_path, "/brightness-xu_mini_m"));
    try std.testing.expect(std.mem.endsWith(u8, xu.volume_persist_path, "/volume-xu_mini_m"));
    try std.testing.expectEqualStrings("ui_scale_xu_mini_m", xu.ui_scale_setting_key);
    try std.testing.expectEqualStrings("aarch64-a35-gnu-glibc217", xu.profile_id);
}

test "profile id matches device_profiles" {
    try std.testing.expectEqualStrings(device_profiles.profileFor(.xu_mini_m).id, xu.profile_id);
}

test "the jack switch reads set when nothing is plugged in" {
    try std.testing.expect(!xu.pluggedFromSwitches(.{ 1 << 2, 0, 0, 0, 0, 0, 0, 0 }));
    try std.testing.expect(xu.pluggedFromSwitches(@splat(0)));
}

test "key codes unique" {
    const c = xu.config;
    const codes = [_]u16{
        c.KEY_L,    c.KEY_L2,   c.KEY_R2,    c.KEY_R,      c.KEY_VOL_UP, c.KEY_VOL_DOWN,
        c.KEY_MENU, c.KEY_UP,   c.KEY_RIGHT, c.KEY_DOWN,   c.KEY_LEFT,   c.KEY_X,
        c.KEY_A,    c.KEY_B,    c.KEY_Y,     c.KEY_SELECT, c.KEY_START,  c.KEY_POWER,
    };
    for (codes, 0..) |a, i| for (codes[i + 1 ..]) |b| try std.testing.expect(a != b);
}

test "xu has no per-path present hook and exposes input start" {
    try std.testing.expect(!@hasDecl(xu, "presentLogicalFrame"));
    const ret = @typeInfo(@TypeOf(xu.input.start)).@"fn".return_type.?;
    try std.testing.expectEqual(error{InputUnavailable}!void, ret);
}
