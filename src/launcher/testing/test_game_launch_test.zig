//! Exercises test game launch behavior and regression cases.

const subject = @import("test_game_launch.zig");
const launchGame = subject.launchGame;
const std = @import("std");

test "scripted launch captures autosave identity" {
    var banner: ?[]const u8 = null;
    const result = launchGame(
        std.testing.allocator,
        std.testing.io,
        &.{},
        -1,
        0,
        0,
        0,
        .nintendo,
        &banner,
        .{ .from_autosave = .{
            .system_tag = "GB",
            .rom_path = "/mnt/SDCARD/Roms/Metroid.gb",
        } },
        null,
    );

    try std.testing.expect(result != null);
    const call = (&subject.last_launch_call).* orelse return error.MissingLaunchCapture;
    try std.testing.expect(call.kind == .autosave);
    try std.testing.expectEqualStrings("GB", call.identity.system_tag);
    try std.testing.expectEqualStrings("/mnt/SDCARD/Roms/Metroid.gb", call.identity.rom_path);
}
