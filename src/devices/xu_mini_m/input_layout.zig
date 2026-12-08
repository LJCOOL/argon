//! Names the XU Mini M's input sources and the key codes its merged device emits.

const translate = @import("../linux_input/input_translate.zig");

// Unverified: these follow the RG351-family odroidgo3-joypad driver until a device probe confirms them.
const BTN_SOUTH = 304;
const BTN_EAST = 305;
const BTN_NORTH = 307;
const BTN_WEST = 308;
const BTN_TL = 310;
const BTN_TR = 311;
const BTN_TL2 = 312;
const BTN_TR2 = 313;
const BTN_SELECT = 314;
const BTN_START = 315;
const BTN_MODE = 316;
const BTN_THUMBL = 317;
const BTN_THUMBR = 318;
const BTN_DPAD_UP = 544;
const BTN_DPAD_DOWN = 545;
const BTN_DPAD_LEFT = 546;
const BTN_DPAD_RIGHT = 547;
const KEY_VOL_DOWN = 114;
const KEY_VOL_UP = 115;
const KEY_POWER = 116;

/// Lists the XU Mini M's evdev devices and the source each feeds.
const sources = [_]translate.SourceName{
    .{ .name = "GO-Super Gamepad", .source = .player },
    .{ .name = "rk8xx_pwrkey", .source = .power },
};

/// Lists every key code the merged device emits.
const output_codes = [_]u16{
    BTN_SOUTH,      BTN_EAST,    BTN_NORTH,     BTN_WEST,
    BTN_TL,         BTN_TR,      BTN_TL2,       BTN_TR2,
    BTN_SELECT,     BTN_START,   BTN_MODE,      BTN_THUMBL,
    BTN_THUMBR,     BTN_DPAD_UP, BTN_DPAD_DOWN, BTN_DPAD_LEFT,
    BTN_DPAD_RIGHT, KEY_VOL_UP,  KEY_VOL_DOWN,  KEY_POWER,
};

/// Describes the XU Mini M's input for the shared merger.
pub const layout: translate.Layout = .{
    .sources = &sources,
    .output_codes = &output_codes,
    .hat_to_dpad = true,
};
