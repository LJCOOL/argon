//! Implements XU Mini M hardware controls.

const std = @import("std");
const linux = std.os.linux;

/// Selects the backlight level node. unverified: RG351-family path.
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

// unverified: assumes max_brightness 255 until the device probe reports it.
const backlight_levels = [11]u32{ 8, 16, 28, 44, 64, 88, 112, 144, 176, 216, 255 };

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
    /// Does nothing: no headphone detect or speaker switch is known (unverified).
    pub fn writeMuteGpio(_: bool) error{IO}!void {}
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
