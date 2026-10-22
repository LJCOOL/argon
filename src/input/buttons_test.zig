//! Verifies keycode-to-button translation for the active device.

const std = @import("std");
const subject = @import("buttons.zig");
const device = @import("device");

const Button = subject.Button;

test "every device keycode maps to its logical button" {
    const expected = .{
        .{ Button.up, device.config.KEY_UP },
        .{ Button.down, device.config.KEY_DOWN },
        .{ Button.left, device.config.KEY_LEFT },
        .{ Button.right, device.config.KEY_RIGHT },
        .{ Button.a, device.config.KEY_A },
        .{ Button.b, device.config.KEY_B },
        .{ Button.x, device.config.KEY_X },
        .{ Button.y, device.config.KEY_Y },
        .{ Button.l1, device.config.KEY_L },
        .{ Button.r1, device.config.KEY_R },
        .{ Button.l2, device.config.KEY_L2 },
        .{ Button.r2, device.config.KEY_R2 },
        .{ Button.start, device.config.KEY_START },
        .{ Button.select, device.config.KEY_SELECT },
        .{ Button.menu, device.config.KEY_MENU },
        .{ Button.power, device.config.KEY_POWER },
        .{ Button.volume_up, device.config.KEY_VOL_UP },
        .{ Button.volume_down, device.config.KEY_VOL_DOWN },
    };
    inline for (expected) |pair| {
        try std.testing.expectEqual(pair[0], subject.fromKeycode(pair[1]));
    }
}

test "keycode inverts fromKeycode for every button" {
    inline for (@typeInfo(Button).@"enum".fields) |field| {
        const button: Button = @enumFromInt(field.value);
        if (button == .none) continue;
        try std.testing.expectEqual(button, subject.fromKeycode(subject.keycode(button)));
    }
}

test "unmapped keycodes yield none" {
    try std.testing.expectEqual(Button.none, subject.fromKeycode(0));
    try std.testing.expectEqual(Button.none, subject.fromKeycode(0xffff));
    try std.testing.expectEqual(Button.none, subject.fromKeycode(116 + 1000));
}

test "mapped keycodes are unique per button" {
    inline for (@typeInfo(Button).@"enum".fields) |a| {
        inline for (@typeInfo(Button).@"enum".fields) |b| {
            const x: Button = @enumFromInt(a.value);
            const y: Button = @enumFromInt(b.value);
            if (x != y and x != .none and y != .none) {
                try std.testing.expect(subject.keycode(x) != subject.keycode(y));
            }
        }
    }
}
