//! Simulated Brick configuration for native host frame tests.
//! NOT SAFE FOR REAL BRICK HARDWARE: only the panel geometry and default UI scale
//! are specified. Input, framebuffer, power, audio, and rotation need validation.
const Config = @import("config.zig");

/// Host simulation values, not a deployable hardware description.
pub const config = Config.DeviceConfig{
    .screen_width = 1024,
    .screen_height = 768,
    .default_ui_scale = 3,
    .bytes_per_pixel = 4, // ARGB8888 simulation buffer, not a hardware format claim.
    .fb_device = "/dev/null", // Simulation placeholder; never opened by the test.
    .input_device = "/dev/null", // Simulation placeholder; never opened by the test.
    .fb_rotated_180 = false, // Simulation orientation; hardware rotation unknown.
    .device_display_name = "BRICK SIMULATOR",
    // Distinct simulator-only codes permit switch compilation; none are hardware claims.
    .KEY_L = 1000,
    .KEY_L2 = 1001,
    .KEY_R2 = 1002,
    .KEY_R = 1003,
    .KEY_VOL_UP = 1004,
    .KEY_VOL_DOWN = 1005,
    .KEY_MENU = 1006,
    .KEY_UP = 1007,
    .KEY_RIGHT = 1008,
    .KEY_DOWN = 1009,
    .KEY_LEFT = 1010,
    .KEY_X = 1011,
    .KEY_A = 1012,
    .KEY_B = 1013,
    .KEY_Y = 1014,
    .KEY_SELECT = 1015,
    .KEY_START = 1016,
    .KEY_POWER = 1017,
};

// All paths below are explicit non-hardware placeholders. Hardware access is
// blocked for Brick ARM builds in device.zig until real values are validated.
pub const hall_sensor_sysfs = "/dev/null";
pub const brightness_path = "/dev/null";
pub const alsa_card_dir = "/dev/null";
pub const amixer_path = "/dev/null";
pub const axp_test_path = "/dev/null";
pub const device_display_name = "BRICK SIMULATOR";
