//! Names the XU Mini M's input sources and the key codes its merged device emits.

const translate = @import("../linux_input/input_translate.zig");
const c = @import("../xu_mini_m.zig").config;

/// Lists the XU Mini M's evdev devices and the source each feeds.
const sources = [_]translate.SourceName{
    .{ .name = "GO-Super Gamepad", .source = .player },
    // The volume buttons; argon-xu-start loads the gpio_keys module that creates this device.
    .{ .name = "rg351-keys", .source = .keyboard },
    .{ .name = "rk8xx_pwrkey", .source = .power },
};

/// Lists every key code the merged device emits.
const output_codes = [_]u16{
    c.KEY_A,        c.KEY_B,     c.KEY_X,    c.KEY_Y,
    c.KEY_L,        c.KEY_R,     c.KEY_L2,   c.KEY_R2,
    c.KEY_SELECT,   c.KEY_START, c.KEY_MENU, c.KEY_VOL_UP,
    c.KEY_VOL_DOWN, c.KEY_POWER, c.KEY_UP,   c.KEY_DOWN,
    c.KEY_LEFT,     c.KEY_RIGHT,
};

/// Describes the XU Mini M's input for the shared merger.
pub const layout: translate.Layout = .{
    .sources = &sources,
    .output_codes = &output_codes,
    .hat_to_dpad = true,
    // The joypad reports up as HAT0Y +32767 and left as HAT0X +32767.
    .hat_inverted = true,
};
