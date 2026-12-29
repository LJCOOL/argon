const std = @import("std");
const contract = @import("contract.zig");
const flip = @import("flip/device.zig");
const brick = @import("brick/device.zig");
const xu = @import("xu_mini_m/device.zig");

test "a misspelt member is reported" {
    const Device = struct {
        pub fn read() void {}
        pub fn clsoe() void {}
    };
    try std.testing.expectEqualStrings(" close", comptime contract.missingMembers(Device, &contract.sticks));
}

test "no-op parts satisfy the contract" {
    try std.testing.expectEqualStrings("", comptime contract.missingMembers(@import("common/no_sticks.zig"), &contract.sticks));
    try std.testing.expectEqualStrings("", comptime contract.missingMembers(@import("common/no_shared_screen.zig"), &contract.shared_screen));
}

test "no overclock never maps registers" {
    try std.testing.expectError(error.OpenFailed, @import("common/no_overclock.zig").mapRegisters());
}

test "every device exposes input start" {
    inline for (.{ flip, brick, xu }) |dev| {
        try std.testing.expect(@hasDecl(dev, "input"));
        const ret = @typeInfo(@TypeOf(dev.input.start)).@"fn".return_type.?;
        try std.testing.expectEqual(error{InputUnavailable}!void, ret);
    }
}

test "saved settings keep their names on every device" {
    inline for (.{
        .{ flip, "brightness", "volume", "ui_scale" },
        .{ brick, "brightness-brick", "volume-brick", "ui_scale_brick" },
        .{ xu, "brightness-xu_mini_m", "volume-xu_mini_m", "ui_scale_xu_mini_m" },
    }) |case| {
        try std.testing.expectEqualStrings("/mnt/SDCARD/.data/" ++ case[1], case[0].brightness_persist_path);
        try std.testing.expectEqualStrings("/mnt/SDCARD/.data/" ++ case[2], case[0].volume_persist_path);
        try std.testing.expectEqualStrings(case[3], case[0].ui_scale_setting_key);
    }
}

test "only the Brick has brightness keys" {
    inline for (.{ flip, xu }) |dev| {
        try std.testing.expectEqual(@as(?u16, null), dev.config.KEY_BRIGHTNESS_UP);
        try std.testing.expectEqual(@as(?u16, null), dev.config.KEY_BRIGHTNESS_DOWN);
    }
    try std.testing.expect(brick.config.KEY_BRIGHTNESS_UP != null);
    try std.testing.expect(brick.config.KEY_BRIGHTNESS_DOWN != null);
}
