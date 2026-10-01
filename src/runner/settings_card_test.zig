//! Exercises settings card behavior and regression cases.

const subject = @import("settings_card.zig");
const setTheme = subject.setTheme;
const std = @import("std");

test "settings card stores all theme colours" {
    const old_background = subject.TestAccess.theme_background.*;
    const old_foreground = subject.TestAccess.theme_foreground.*;
    const old_accent = subject.TestAccess.theme_accent.*;
    defer setTheme(old_background, old_foreground, old_accent);

    setTheme(0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expectEqual(@as(u32, 0xff101010), subject.TestAccess.theme_background.*);
    try std.testing.expectEqual(@as(u32, 0xfff0f0f0), subject.TestAccess.theme_foreground.*);
    try std.testing.expectEqual(@as(u32, 0xffe94560), subject.TestAccess.theme_accent.*);
}
