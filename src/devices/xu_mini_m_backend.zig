//! Implements XU Mini M hardware controls.

const std = @import("std");
const linux = std.os.linux;
const alsa_ctl = @import("alsa/ctl.zig");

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

/// Selects transient brightness persistence.
pub const brightness_tmpfs_path = "/tmp/argon-brightness";

/// Selects transient volume persistence.
pub const volume_tmpfs_path = "/tmp/argon-volume";

// Literal paths: this module must not import xu_mini_m.zig, which belongs to the device module.
/// Selects persistent brightness storage.
pub const brightness_persist_path = "/mnt/SDCARD/.data/brightness-xu_mini_m";

/// Selects persistent volume storage.
pub const volume_persist_path = "/mnt/SDCARD/.data/volume-xu_mini_m";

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
        try writeNumber(backlight_path, backlightForDuty(duty));
    }

    /// Formatting/open failures return `error.IO`; writes ignored.
    pub fn writeTmpfs(duty: u32) error{IO}!void {
        try writeNumber(brightness_tmpfs_path, duty);
    }

    /// Reads bytes; distinguishes missing files.
    pub fn readPersist(buf: *[8]u8) error{ FileNotFound, IO }!usize {
        return readFile(brightness_persist_path, buf);
    }

    /// Open failures return `error.IO`; writes ignored.
    pub fn writePersist(bytes: []const u8) error{IO}!void {
        try writeFile(brightness_persist_path, bytes);
    }
};

/// Provides hardware volume operations.
pub const volume = struct {
    /// Accepts the authoritative in-process volume level; the codec mixer stays at stock levels.
    pub fn setVolume(_: u8) error{IO}!void {}

    /// Formatting/open failures return `error.IO`; writes ignored.
    pub fn writeTmpfs(pct: u8) error{IO}!void {
        try writeNumber(volume_tmpfs_path, pct);
    }

    /// Reads bytes; distinguishes missing files.
    pub fn readPersist(buf: *[16]u8) error{ FileNotFound, IO }!usize {
        return readFile(volume_persist_path, buf);
    }

    /// Open failures return `error.IO`; writes ignored.
    pub fn writePersist(bytes: []const u8) error{IO}!void {
        try writeFile(volume_persist_path, bytes);
    }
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

fn writeNumber(path: [*:0]const u8, value: u32) error{IO}!void {
    var buf: [12]u8 = undefined;
    const content = std.fmt.bufPrint(&buf, "{d}\n", .{value}) catch return error.IO;
    try writeFile(path, content);
}

fn writeFile(path: [*:0]const u8, bytes: []const u8) error{IO}!void {
    const rc: isize = @bitCast(linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644));
    if (rc < 0) return error.IO;
    const fd: i32 = @intCast(rc);
    _ = linux.write(fd, bytes.ptr, bytes.len);
    _ = linux.close(fd);
}

fn readFile(path: [*:0]const u8, buf: []u8) error{ FileNotFound, IO }!usize {
    const rc: isize = @bitCast(linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (rc < 0) {
        if (-rc == @as(isize, @intFromEnum(linux.E.NOENT))) return error.FileNotFound;
        return error.IO;
    }
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n: isize = @bitCast(linux.read(fd, buf.ptr, buf.len));
    if (n <= 0) return 0;
    return @intCast(n);
}
