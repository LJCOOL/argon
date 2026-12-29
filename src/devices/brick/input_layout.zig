//! Names the Brick's input sources and the key codes its merged device emits.

const translate = @import("../linux_input/input_translate.zig");
const brick = @import("device.zig");

const c = brick.config;

/// Lists the Brick's evdev devices and the source each feeds.
const sources = [_]translate.SourceName{
    .{ .name = "TRIMUI Player1", .source = .player },
    .{ .name = "sunxi-keyboard", .source = .keyboard },
    .{ .name = "axp2202-pek", .source = .power },
};

/// Lists every key code the merged device emits.
const output_codes = [_]u16{
    c.KEY_A,        c.KEY_B,     c.KEY_X,               c.KEY_Y,
    c.KEY_L,        c.KEY_R,     c.KEY_L2,              c.KEY_R2,
    c.KEY_SELECT,   c.KEY_START, c.KEY_MENU,            c.KEY_VOL_UP,
    c.KEY_VOL_DOWN, c.KEY_POWER, c.KEY_UP,              c.KEY_DOWN,
    c.KEY_LEFT,     c.KEY_RIGHT, c.KEY_BRIGHTNESS_UP.?, c.KEY_BRIGHTNESS_DOWN.?,
};

/// Describes the Brick's input for the shared merger.
pub const layout: translate.Layout = .{
    .sources = &sources,
    .output_codes = &output_codes,
    .hat_to_dpad = true,
};
