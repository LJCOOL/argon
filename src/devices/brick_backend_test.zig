const std = @import("std");
const backend = @import("brick_backend.zig");
const alsa_ctl = @import("brick/alsa_ctl.zig");
const brick = @import("brick.zig");

test "brightness levels map onto the Brick backlight table" {
    try std.testing.expectEqual(@as(u32, 8), backend.backlightForDuty(6));
    try std.testing.expectEqual(@as(u32, 88), backend.backlightForDuty(50));
    try std.testing.expectEqual(@as(u32, 255), backend.backlightForDuty(100));
    try std.testing.expectEqual(@as(u32, 255), backend.backlightForDuty(250));
}

test "control element value matches the 64-bit ALSA ABI" {
    try std.testing.expectEqual(@as(usize, 64), @sizeOf(alsa_ctl.ElemId));
    try std.testing.expectEqual(@as(usize, 1224), @sizeOf(alsa_ctl.ElemValue));
    try std.testing.expectEqual(@as(u32, 0xc4c85513), alsa_ctl.ELEM_WRITE);
}

test "fillBool addresses a mixer control by name" {
    var v: alsa_ctl.ElemValue = undefined;
    alsa_ctl.fillBool(&v, "HpSpeaker Switch", false);
    try std.testing.expectEqual(@as(u32, 0), v.id.numid);
    try std.testing.expectEqual(@as(i32, 2), v.id.iface);
    try std.testing.expectEqualStrings("HpSpeaker Switch", v.id.name[0..16]);
    try std.testing.expectEqual(@as(u8, 0), v.id.name[16]);
    try std.testing.expectEqual(@as(c_long, 0), v.value.integer[0]);
    alsa_ctl.fillBool(&v, "HpSpeaker Switch", true);
    try std.testing.expectEqual(@as(c_long, 1), v.value.integer[0]);
}

test "backend persist paths match the device's" {
    try std.testing.expectEqualStrings(brick.brightness_persist_path, backend.brightness_persist_path);
    try std.testing.expectEqualStrings(brick.volume_persist_path, backend.volume_persist_path);
}

test "formatRgbHex writes the driver colour format" {
    var buf: [7]u8 = undefined;
    try std.testing.expectEqualStrings("E94560 ", backend.formatRgbHex(0xe94560, &buf));
    try std.testing.expectEqualStrings("00000A ", backend.formatRgbHex(0x00000a, &buf));
}

test "zero scale disables the light effect instead of relying on max_scale" {
    try std.testing.expectEqual(@as(u32, 0), backend.effectForScale(0));
    try std.testing.expectEqual(@as(u32, 4), backend.effectForScale(1));
    try std.testing.expectEqual(@as(u32, 4), backend.effectForScale(60));
}
