//! Defines TrimUI Brick (TG3040) hardware paths.

const std = @import("std");
const linux = std.os.linux;
const Config = @import("config.zig");
const evdev = @import("linux_input/evdev.zig");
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
        .rgb_lights = true,
        .suspend_to_ram = true,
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

/// Names the battery charge file (percent).
pub const battery_capacity_path = "/sys/class/power_supply/axp2202-battery/capacity";
/// Receives "mem" to suspend to RAM.
pub const suspend_state_path = "/sys/power/state";
/// Names the battery status file ("Charging", "Discharging", "Full", ...).
pub const battery_status_path = "/sys/class/power_supply/axp2202-battery/status";

/// Reports whether a switch bitmap has `SW_HEADPHONE_INSERT` (bit 2) set.
pub fn headphoneInserted(bits: [8]u8) bool {
    return bits[0] & (1 << 2) != 0;
}

const jack_name = "audiocodec sunxi Audio Jack";
var jack_path_buf: [32]u8 = undefined;
var jack_path: ?[:0]const u8 = null;

fn openJack() ?i32 {
    if (jack_path == null) jack_path = evdev.findByName(jack_name, &jack_path_buf);
    const path = jack_path orelse return null;
    const rc: isize = @bitCast(linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0));
    if (rc < 0) {
        // The node moved or vanished; look it up again next time.
        jack_path = null;
        return null;
    }
    return @intCast(rc);
}

/// Reads the jack switch; null when the jack device or its switch state is unreadable.
pub fn readHeadphonePlugged() ?bool {
    const fd = openJack() orelse return null;
    defer _ = linux.close(fd);
    const bits = evdev.switchBits(fd) orelse return null;
    return headphoneInserted(bits);
}

/// Keeps Brick brightness apart from the Flip's on a shared card.
pub const brightness_persist_path = _shared.data_path ++ "/brightness-brick";
/// Keeps Brick volume apart from the Flip's on a shared card.
pub const volume_persist_path = _shared.data_path ++ "/volume-brick";

/// Keeps the Brick UI scale apart from the Flip's in the shared settings file.
pub const ui_scale_setting_key = "ui_scale_brick";

/// Re-exports the held-key query.
pub const isKeyHeld = _shared.isKeyHeld;

/// Merges the Brick input devices into one device at `config.input_device`.
pub const input = struct {
    const merger = @import("linux_input/input_merger.zig");
    const brick_layout = @import("brick/input_layout.zig");

    /// Starts the merger with the Brick's sources and key codes.
    pub fn start() error{InputUnavailable}!void {
        return merger.start(brick_layout.layout);
    }
};

/// Has no hardware rotator: the Brick panel is upright.
pub fn displayRotator() ?@import("display/display.zig").Rotator {
    return null;
}
