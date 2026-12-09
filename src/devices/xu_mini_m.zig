//! Defines XU Mini M hardware paths.

const Config = @import("config.zig");
const _shared = @import("shared.zig");
const linux = @import("std").os.linux;
const evdev = @import("linux_input/evdev.zig");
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
        // "rockchip,rk817-codec Headphones" reports SW_HEADPHONE_INSERT.
        .headphone_jack = true,
        // The codec's Playback Path boots OFF; the backend's writeMuteGpio routes it once the jack state is known.
        .speaker_amp = false,
        .lid_sensor = false,
        .overclock = false,
        .rgb_lights = false,
        .suspend_to_ram = false,
    },

    // GO-Super Gamepad codes from the device probe; the merger emits these (see xu_mini_m/input_layout.zig).
    .KEY_L = 310,
    .KEY_L2 = 313,
    .KEY_R2 = 312,
    .KEY_R = 311,
    // The volume buttons produced no events on the device; these codes stay unused and harmless.
    .KEY_VOL_UP = 115,
    .KEY_VOL_DOWN = 114,
    // BTN_TRIGGER_HAPPY1.
    .KEY_MENU = 704,
    // The merger turns the hat into these d-pad keys.
    .KEY_UP = 544,
    .KEY_RIGHT = 547,
    .KEY_DOWN = 545,
    .KEY_LEFT = 546,
    .KEY_X = 307,
    .KEY_A = 308,
    .KEY_B = 305,
    .KEY_Y = 304,
    .KEY_SELECT = 314,
    .KEY_START = 315,
    .KEY_POWER = 116,
};

/// Names the release profile this build belongs to.
pub const profile_id: []const u8 = "aarch64-a35-gnu-glibc217";

/// Is empty: the XU Mini M has no lid sensor.
pub const hall_sensor_sysfs = "";

/// Selects the backlight level node (max_brightness 100).
pub const brightness_path = "/sys/class/backlight/backlight/brightness";

/// Identifies the ALSA card directory.
pub const alsa_card_dir = "/proc/asound";

/// Identifies the mixer executable.
pub const amixer_path = "/usr/bin/amixer";

/// Is empty: the XU Mini M has no power-management test executable.
pub const axp_test_path = "";

/// Names the device for diagnostics.
pub const device_display_name: []const u8 = "XU MINI M";

/// Exposes cpufreq clock limits; the PLL overclock path is unsupported.
pub const cpu_clock = @import("xu_mini_m_cpu_clock.zig");

/// Does nothing: the backend routes the codec output (see `audio.writeMuteGpio`).
pub fn enableSpeakerAmp() void {}

/// Names the battery charge file (percent).
pub const battery_capacity_path = "/sys/class/power_supply/battery/capacity";
/// Is empty: this device does not suspend.
pub const suspend_state_path = "";
/// Names the battery status file.
pub const battery_status_path = "/sys/class/power_supply/battery/status";

const jack_name = "rockchip,rk817-codec Headphones";
var jack_path_buf: [32]u8 = undefined;
var jack_path: ?[:0]const u8 = null;

/// Reads the jack switch; null when the jack device or its switch state is unreadable.
pub fn readHeadphonePlugged() ?bool {
    if (jack_path == null) jack_path = evdev.findByName(jack_name, &jack_path_buf);
    const path = jack_path orelse return null;
    const rc: isize = @bitCast(linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0));
    if (rc < 0) {
        jack_path = null;
        return null;
    }
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const bits = evdev.switchBits(fd) orelse return null;
    // SW_HEADPHONE_INSERT is bit 2.
    return bits[0] & (1 << 2) != 0;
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

const rga_rotator = @import("xu_mini_m/rga_rotator.zig");
/// Holds the process's RGA rotator; it opens `/dev/rga` on the first quarter-turn present.
pub var display_rotator: rga_rotator.RgaRotator = .{};

/// Returns the RGA quarter-turn rotator; it falls back to the CPU when `/dev/rga` is unusable.
pub fn displayRotator() ?@import("display/display.zig").Rotator {
    return display_rotator.rotator();
}
