const std = @import("std");
const backend = @import("xu_mini_m_backend.zig");
const alsa_ctl = @import("alsa/ctl.zig");

test "backlight levels stay within max_brightness 100" {
    try std.testing.expectEqual(@as(u32, 100), backend.backlightForDuty(100));
    try std.testing.expectEqual(@as(u32, 100), backend.backlightForDuty(255));
    var prev: u32 = 0;
    var duty: u32 = 0;
    while (duty <= 100) : (duty += 10) {
        const level = backend.backlightForDuty(duty);
        try std.testing.expect(level > prev and level <= 100);
        prev = level;
    }
}

test "playback path follows the jack" {
    try std.testing.expectEqual(@as(u32, 1), backend.pathFor(false));
    try std.testing.expectEqual(@as(u32, 2), backend.pathFor(true));
}

test "enum and integer controls fill by name" {
    var v: alsa_ctl.ElemValue = undefined;
    alsa_ctl.fillEnum(&v, "Playback Path", 1);
    try std.testing.expectEqualStrings("Playback Path", std.mem.sliceTo(&v.id.name, 0));
    try std.testing.expectEqual(@as(u32, 1), v.value.enumerated[0]);
    try std.testing.expectEqual(@as(u32, 0), v.value.enumerated[1]);
    alsa_ctl.fillInts(&v, "Playback Volume", 182, 2);
    try std.testing.expectEqual(@as(c_long, 182), v.value.integer[0]);
    try std.testing.expectEqual(@as(c_long, 182), v.value.integer[1]);
    try std.testing.expectEqual(@as(c_long, 0), v.value.integer[2]);
}
