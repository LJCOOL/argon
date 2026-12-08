//! Defines XU Mini M hardware paths.

const Config = @import("config.zig");
const _shared = @import("shared.zig");
const software_present = @import("xu_mini_m/software_present.zig");

/// Supplies the XU Mini M hardware configuration.
pub const config = Config.DeviceConfig{
    .screen_width = 640,
    .screen_height = 480,
    .default_ui_scale = 2,
    .bytes_per_pixel = 4,
    .fb_device = "/dev/fb0",
    // The merged "Argon Input" device that `input.start` publishes.
    .input_device = "/tmp/argon-input",
    // Shared code sees an upright screen; the panel's quarter turn is private to xu_mini_m/rotate_blit.zig.
    .panel_orientation = .upright,
    .device_display_name = "XU MINI M",
    .capabilities = .{
        // unverified: no headphone detect line is known until the device probe returns.
        .headphone_jack = false,
        .speaker_amp = false,
        .lid_sensor = false,
        .overclock = false,
        .rgb_lights = false,
        .suspend_to_ram = false,
    },

    // unverified: RG351-family odroidgo3-joypad codes; the merger emits these (see xu_mini_m/input_layout.zig).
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
pub const profile_id: []const u8 = "aarch64-a35-gnu-glibc217";

/// Is empty: the XU Mini M has no lid sensor.
pub const hall_sensor_sysfs = "";

/// Selects the backlight level node. unverified: RG351-family path.
pub const brightness_path = "/sys/class/backlight/backlight/brightness";

/// Identifies the ALSA card directory.
pub const alsa_card_dir = "/proc/asound";

/// Identifies the mixer executable. unverified.
pub const amixer_path = "/usr/bin/amixer";

/// Is empty: the XU Mini M has no power-management test executable.
pub const axp_test_path = "";

/// Names the device for diagnostics.
pub const device_display_name: []const u8 = "XU MINI M";

/// Exposes cpufreq clock limits; the PLL overclock path is unsupported.
pub const cpu_clock = @import("xu_mini_m_cpu_clock.zig");

/// Does nothing: the XU Mini M speaker needs no amplifier enable.
pub fn enableSpeakerAmp() void {}

/// Names the battery charge file (percent). unverified: RG351-family path.
pub const battery_capacity_path = "/sys/class/power_supply/battery/capacity";
/// Is empty: this device does not suspend.
pub const suspend_state_path = "";
/// Names the battery status file. unverified: RG351-family path.
pub const battery_status_path = "/sys/class/power_supply/battery/status";

/// Returns null: no headphone detect line is known (unverified).
pub fn readHeadphonePlugged() ?bool {
    return null;
}

/// Keeps XU Mini M brightness apart from other devices' on a shared card.
pub const brightness_persist_path = _shared.data_path ++ "/brightness-xu_mini_m";
/// Keeps XU Mini M volume apart from other devices' on a shared card.
pub const volume_persist_path = _shared.data_path ++ "/volume-xu_mini_m";

/// Keeps the XU Mini M UI scale apart in the shared settings file.
pub const ui_scale_setting_key = "ui_scale_xu_mini_m";

/// Re-exports the held-key query.
pub const isKeyHeld = _shared.isKeyHeld;

/// Shows a logical software frame on the quarter-turned panel; shared code detects it with `@hasDecl`.
pub const presentLogicalFrame = software_present.presentLogicalFrame;

/// Merges the XU Mini M input devices into one device at `config.input_device`.
pub const input = struct {
    const merger = @import("linux_input/input_merger.zig");
    const xu_layout = @import("xu_mini_m/input_layout.zig");

    /// Starts the merger with the XU Mini M's sources and key codes.
    pub fn start() error{InputUnavailable}!void {
        return merger.start(xu_layout.layout);
    }
};
