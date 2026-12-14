//! Implements XU Mini M hardware controls.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const level_store = @import("level_store");
const alsa_ctl = @import("alsa_ctl");

/// Selects the ALSA control device of the rk817 codec.
pub const control_path = "/dev/snd/controlC0";

/// Names the codec's output routing control: OFF, SPK, HP, SPK_HP. It boots OFF, so nothing plays until set.
pub const playback_path = "Playback Path";
/// Selects `Playback Path` SPK.
pub const path_speaker: u32 = 1;
/// Selects `Playback Path` HP.
pub const path_headphones: u32 = 2;

/// Names the codec's output volume control (0..182, two channels).
pub const playback_volume = "Playback Volume";
/// Holds the codec at full scale; the runner's software gain is the volume control.
pub const playback_volume_max: c_long = 182;

/// Picks the `Playback Path` item for the jack state.
pub fn pathFor(headphones: bool) u32 {
    return if (headphones) path_headphones else path_speaker;
}

/// Selects the backlight level node.
pub const backlight_path = "/sys/class/backlight/backlight/brightness";

// max_brightness is 100 on the device.
const backlight_levels = [11]u32{ 3, 6, 11, 17, 25, 35, 44, 56, 69, 85, 100 };

/// Maps a brightness duty cycle (6 for level 0, else level × 10) to a backlight level.
pub fn backlightForDuty(duty: u32) u32 {
    return backlight_levels[@min(duty / 10, backlight_levels.len - 1)];
}

/// Provides hardware brightness operations.
pub const brightness = struct {
    /// Writes the backlight level for `duty`; open failures return `error.IO`.
    pub fn setDutyCycle(duty: u32) error{IO}!void {
        try level_store.writeNumber(linux, backlight_path, backlightForDuty(duty));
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
    /// Routes the codec to the headphones while muted (headphones in) and to the speaker otherwise.
    pub fn writeMuteGpio(muted: bool) error{IO}!void {
        var value: alsa_ctl.ElemValue = undefined;
        alsa_ctl.fillEnum(&value, playback_path, pathFor(muted));
        try alsa_ctl.write(control_path, &value);
        alsa_ctl.fillInts(&value, playback_volume, playback_volume_max, 2);
        alsa_ctl.write(control_path, &value) catch {};
    }
};

/// The XU Mini M has no RGB lights.
pub const lights = struct {
    /// Disables scaling.
    pub const scale_max: u32 = 0;
    /// Leaves accents unchanged.
    pub const gamma: f32 = 1.0;
    /// Does nothing.
    pub fn write(_: u24, _: u32) error{IO}!void {}
};
