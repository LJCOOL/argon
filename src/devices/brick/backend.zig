//! Implements TrimUI Brick hardware controls.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const level_store = @import("level_store");
const disp = @import("brick_disp");
const alsa_ctl = @import("alsa_ctl");

/// Selects the display-engine device that sets the backlight.
pub const disp_path = "/dev/disp";

/// Selects the ALSA control device of the built-in codec.
pub const control_path = "/dev/snd/controlC0";

/// Names the codec switch that powers the speaker path.
pub const speaker_switch = "HpSpeaker Switch";

const backlight_levels = [11]u32{ 8, 16, 28, 44, 64, 88, 112, 144, 176, 216, 255 };

/// Maps a brightness duty cycle (6 for level 0, else level × 10) to a backlight level.
pub fn backlightForDuty(duty: u32) u32 {
    return backlight_levels[@min(duty / 10, backlight_levels.len - 1)];
}

/// Provides hardware brightness operations.
pub const brightness = struct {
    /// Sets the backlight for `duty`; open or ioctl failures return `error.IO`.
    pub fn setDutyCycle(duty: u32) error{IO}!void {
        const rc: isize = @bitCast(linux.open(disp_path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0));
        if (rc < 0) return error.IO;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        disp.setBrightness(fd, backlightForDuty(duty)) catch return error.IO;
    }

    const store = level_store.LevelStore(linux, .{ .tmpfs = device.brightness_tmpfs_path, .persist = device.brightness_persist_path });
    /// Publishes the level for other processes.
    pub const writeTmpfs = store.writeTmpfs;
    /// Reads the saved level.
    pub const readPersist = store.readPersist;
    /// Saves the level across reboots.
    pub const writePersist = store.writePersist;
};

/// Provides hardware volume operations.
pub const volume = struct {
    /// Accepts the authoritative in-process volume level; the codec mixer stays at stock levels.
    pub fn setVolume(_: u8) error{IO}!void {}

    const store = level_store.LevelStore(linux, .{ .tmpfs = device.volume_tmpfs_path, .persist = device.volume_persist_path });
    /// Publishes the level for other processes.
    pub const writeTmpfs = store.writeTmpfs;
    /// Reads the saved level.
    pub const readPersist = store.readPersist;
    /// Saves the level across reboots.
    pub const writePersist = store.writePersist;
};

/// Provides hardware audio mute operations.
pub const audio = struct {
    /// Switches the speaker path off while muted (headphones in) and back on otherwise.
    pub fn writeMuteGpio(muted: bool) error{IO}!void {
        try alsa_ctl.writeBool(control_path, speaker_switch, !muted);
    }
};

/// Stores the LED animation driver directory.
pub const led_root = "/sys/class/led_anim";

// Verified on card: `lr` drives both sticks, `m` the middle, `f1`/`f2` the front;
// effect 4 is "static"; driver help gives 60 as the tg5040 brightness limit; colours are "RRGGBB ".
const led_zones = .{ "lr", "m", "f1", "f2" };
const led_static_effect: u32 = 4;
const led_disable_effect: u32 = 0;
const led_scale_files = .{ "max_scale", "max_scale_lr", "max_scale_f1f2" };

/// Picks the driver effect for a scale; zero disables the lights, since max_scale alone may not blank every zone.
pub fn effectForScale(scale: u32) u32 {
    return if (scale == 0) led_disable_effect else led_static_effect;
}

/// Formats a colour as the driver's uppercase "RRGGBB " string.
pub fn formatRgbHex(rgb: u24, buf: *[7]u8) []const u8 {
    return std.fmt.bufPrint(buf, "{X:0>6} ", .{rgb}) catch unreachable;
}

/// Drives the RGB lights through the LED animation driver.
pub const lights = struct {
    /// Stores the driver brightness limit.
    pub const scale_max: u32 = 60;
    /// Deepens accents; the LEDs respond linearly and wash colours toward white.
    pub const gamma: f32 = 2.2;

    /// Shows one static colour on every zone at the given scale.
    pub fn write(rgb: u24, scale: u32) error{IO}!void {
        // On card, max_scale alone left the sticks and front at their stock limit of 40, so every limit is set,
        // and set before the effect starts in case the driver latches it then.
        inline for (led_scale_files) |file| try level_store.writeNumber(linux, led_root ++ "/" ++ file, scale);
        var hex_buf: [7]u8 = undefined;
        const hex = formatRgbHex(rgb, &hex_buf);
        inline for (led_zones) |zone| {
            try level_store.writeFile(linux, led_root ++ "/effect_rgb_hex_" ++ zone, hex);
            try level_store.writeFile(linux, led_root ++ "/effect_cycles_" ++ zone, "-1\n");
            try level_store.writeNumber(linux, led_root ++ "/effect_" ++ zone, effectForScale(scale));
        }
    }
};
