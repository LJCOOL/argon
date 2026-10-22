//! Translates raw device keycodes into logical buttons at compile time.

const device = @import("device");

/// Names a logical control, independent of the device's evdev keycodes.
pub const Button = enum {
    up,
    down,
    left,
    right,
    a,
    b,
    x,
    y,
    l1,
    r1,
    l2,
    r2,
    start,
    select,
    menu,
    power,
    volume_up,
    volume_down,
    /// Marks a keycode that no device button uses.
    none,
};

const Entry = struct { button: Button, code: u16 };

// Lookup order is precedence when two buttons share a keycode.
const table = [_]Entry{
    .{ .button = .up, .code = device.config.KEY_UP },
    .{ .button = .down, .code = device.config.KEY_DOWN },
    .{ .button = .left, .code = device.config.KEY_LEFT },
    .{ .button = .right, .code = device.config.KEY_RIGHT },
    .{ .button = .a, .code = device.config.KEY_A },
    .{ .button = .b, .code = device.config.KEY_B },
    .{ .button = .x, .code = device.config.KEY_X },
    .{ .button = .y, .code = device.config.KEY_Y },
    .{ .button = .l1, .code = device.config.KEY_L },
    .{ .button = .r1, .code = device.config.KEY_R },
    .{ .button = .l2, .code = device.config.KEY_L2 },
    .{ .button = .r2, .code = device.config.KEY_R2 },
    .{ .button = .start, .code = device.config.KEY_START },
    .{ .button = .select, .code = device.config.KEY_SELECT },
    .{ .button = .menu, .code = device.config.KEY_MENU },
    .{ .button = .power, .code = device.config.KEY_POWER },
    .{ .button = .volume_up, .code = device.config.KEY_VOL_UP },
    .{ .button = .volume_down, .code = device.config.KEY_VOL_DOWN },
};

/// Returns the logical button for a raw keycode, or `.none` for unmapped keys.
pub fn fromKeycode(code: u16) Button {
    inline for (table) |entry| {
        if (code == entry.code) return entry.button;
    }
    return .none;
}

/// Returns the raw keycode the device assigns to a logical button; `.none` is rejected at compile time.
pub fn keycode(comptime button: Button) u16 {
    if (button == .none) @compileError("Button.none has no keycode");
    inline for (table) |entry| {
        if (entry.button == button) return entry.code;
    }
    unreachable;
}
