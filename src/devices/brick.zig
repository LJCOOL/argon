//! Defines TrimUI Brick (TG3040) hardware paths.

const Config = @import("config.zig");
const _shared = @import("shared.zig");

/// Supplies the TrimUI Brick hardware configuration.
pub const config = Config.DeviceConfig{
    .screen_width = 1024,
    .screen_height = 768,
    .default_ui_scale = 3,
    .bytes_per_pixel = 4,
    .fb_device = "/dev/fb0",
    // The merged "Argon Input" device that `input.start` publishes.
    .input_device = "/tmp/argon-input",
    .panel_orientation = .upright,
    .device_display_name = "BRICK",
    .capabilities = .{
        .headphone_jack = true,
        .speaker_amp = false,
        .lid_sensor = false,
        .overclock = false,
    },

    // Triggers and the d-pad are BTN_TL2/BTN_TR2 and BTN_DPAD_*; the input adapter emits them from the analog axes and hats.
    .KEY_L = 310,
    .KEY_L2 = 312,
    .KEY_R2 = 313,
    .KEY_R = 311,
    .KEY_VOL_UP = 115,
    .KEY_VOL_DOWN = 114,
    .KEY_MENU = 316,
    .KEY_UP = 544,
    .KEY_RIGHT = 547,
    .KEY_DOWN = 545,
    .KEY_LEFT = 546,
    .KEY_X = 308,
    .KEY_A = 305,
    .KEY_B = 304,
    .KEY_Y = 307,
    .KEY_SELECT = 314,
    .KEY_START = 315,
    .KEY_POWER = 116,
};

/// Names the release profile this build belongs to.
pub const profile_id: []const u8 = "aarch64-gnu-glibc217";

/// Is empty: the Brick has no lid sensor.
pub const hall_sensor_sysfs = "";

/// Is empty: Brick brightness is a display-engine ioctl, not a sysfs node.
pub const brightness_path = "";

/// Identifies the Brick ALSA card directory.
pub const alsa_card_dir = "/proc/asound";

/// Identifies the Brick mixer executable.
pub const amixer_path = "/usr/bin/amixer";

/// Is empty: the Brick has no power-management test executable.
pub const axp_test_path = "";

/// Names the device for diagnostics.
pub const device_display_name: []const u8 = "BRICK";

/// Exposes inert clock controls; the Brick has no SigmaStar PLL.
pub const cpu_clock = @import("brick_cpu_clock.zig");

/// Does nothing: the Brick speaker needs no amplifier enable.
pub fn enableSpeakerAmp() void {}

/// Returns null until the Brick jack switch is read.
pub fn readHeadphonePlugged() ?bool {
    return null;
}

/// Keeps Brick brightness apart from the Flip's on a shared card.
pub const brightness_persist_path = _shared.data_path ++ "/brightness-brick";
/// Keeps Brick volume apart from the Flip's on a shared card.
pub const volume_persist_path = _shared.data_path ++ "/volume-brick";

/// Re-exports the held-key query.
pub const isKeyHeld = _shared.isKeyHeld;

/// Merges the Brick input devices into one device at `config.input_device`.
pub const input = @import("brick/input_merger.zig");
