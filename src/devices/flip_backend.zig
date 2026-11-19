//! Implements Mini Flip hardware controls.

const std = @import("std");
const linux = std.os.linux;

/// Selects the hardware brightness duty-cycle node.
pub const duty_path = "/sys/class/pwm/pwmchip0/pwm0/duty_cycle";

/// Selects the hardware brightness enable node.
pub const enable_path = "/sys/class/pwm/pwmchip0/pwm0/enable";

/// Selects transient brightness persistence.
pub const brightness_tmpfs_path = "/tmp/argon-brightness";

/// Selects transient volume persistence.
pub const volume_tmpfs_path = "/tmp/argon-volume";

/// Selects persistent brightness storage.
pub const brightness_persist_path = "/mnt/SDCARD/.data/brightness";

/// Selects persistent volume storage.
pub const volume_persist_path = "/mnt/SDCARD/.data/volume";

/// Provides hardware brightness operations.
pub const brightness = struct {
    /// Open/format failures return `error.IO`; writes ignored.
    pub fn setDutyCycle(duty: u32) error{IO}!void {
        {
            const efd_raw = linux.open(enable_path, .{ .ACCMODE = .WRONLY, .TRUNC = true }, 0);
            const efd_i: isize = @bitCast(efd_raw);
            if (efd_i >= 0) {
                const efd: i32 = @intCast(efd_i);
                _ = linux.write(efd, "1", 1);
                _ = linux.close(efd);
            }
        }

        const path: [*:0]const u8 = duty_path;
        var buf: [8]u8 = undefined;
        const content = std.fmt.bufPrint(&buf, "{d}", .{duty}) catch return error.IO;
        const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .TRUNC = true }, 0);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) return error.IO;
        const fd: i32 = @intCast(fd_i);
        _ = linux.write(fd, content.ptr, content.len);
        _ = linux.close(fd);
    }

    /// Formatting/open failures return `error.IO`; writes ignored.
    pub fn writeTmpfs(duty: u32) error{IO}!void {
        var buf: [8]u8 = undefined;
        const content = std.fmt.bufPrint(&buf, "{d}\n", .{duty}) catch return error.IO;
        const path: [*:0]const u8 = brightness_tmpfs_path;
        const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) return error.IO;
        const fd: i32 = @intCast(fd_i);
        _ = linux.write(fd, content.ptr, content.len);
        _ = linux.close(fd);
    }

    /// Reads bytes; distinguishes missing files.
    pub fn readPersist(buf: *[8]u8) error{ FileNotFound, IO }!usize {
        const path: [*:0]const u8 = brightness_persist_path;
        const fd_raw = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) {
            if (-fd_i == @as(isize, @intFromEnum(linux.E.NOENT))) return error.FileNotFound;
            return error.IO;
        }
        const fd: i32 = @intCast(fd_i);
        defer _ = linux.close(fd);

        const n = linux.read(fd, buf, buf.len);
        const n_i: isize = @bitCast(n);
        if (n_i <= 0) return 0;
        return @intCast(n_i);
    }

    /// Open failures return `error.IO`; writes ignored.
    pub fn writePersist(bytes: []const u8) error{IO}!void {
        const path: [*:0]const u8 = brightness_persist_path;
        const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) return error.IO;
        const fd: i32 = @intCast(fd_i);
        _ = linux.write(fd, bytes.ptr, bytes.len);
        _ = linux.close(fd);
    }
};

/// Provides hardware volume operations.
pub const volume = struct {
    /// Accepts the authoritative in-process volume level.
    pub fn setVolume(_: u8) error{IO}!void {}

    /// Formatting/open failures return `error.IO`; writes ignored.
    pub fn writeTmpfs(pct: u8) error{IO}!void {
        var buf: [8]u8 = undefined;
        const content = std.fmt.bufPrint(&buf, "{d}\n", .{pct}) catch return error.IO;
        const path: [*:0]const u8 = volume_tmpfs_path;
        const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) return error.IO;
        const fd: i32 = @intCast(fd_i);
        _ = linux.write(fd, content.ptr, content.len);
        _ = linux.close(fd);
    }

    /// Reads bytes; distinguishes missing files.
    pub fn readPersist(buf: *[16]u8) error{ FileNotFound, IO }!usize {
        const path: [*:0]const u8 = volume_persist_path;
        const fd_raw = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) {
            if (-fd_i == @as(isize, @intFromEnum(linux.E.NOENT))) return error.FileNotFound;
            return error.IO;
        }
        const fd: i32 = @intCast(fd_i);
        defer _ = linux.close(fd);

        const n = linux.read(fd, buf, buf.len);
        const n_i: isize = @bitCast(n);
        if (n_i <= 0) return 0;
        return @intCast(n_i);
    }

    /// Open failures return `error.IO`; writes ignored.
    pub fn writePersist(bytes: []const u8) error{IO}!void {
        const path: [*:0]const u8 = volume_persist_path;
        const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) return error.IO;
        const fd: i32 = @intCast(fd_i);
        _ = linux.write(fd, bytes.ptr, bytes.len);
        _ = linux.close(fd);
    }
};

/// Provides hardware audio mute operations.
pub const audio = struct {
    /// Selects the mute GPIO value node.
    pub const gpio44_value_path = "/sys/class/gpio/gpio44/value";

    /// Writes the speaker mute GPIO.
    pub fn writeMuteGpio(muted: bool) error{IO}!void {
        const gpio_val: []const u8 = if (muted) "0" else "1";
        var failed = false;
        {
            const gfd_raw = linux.open(gpio44_value_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
            const gfd_i: isize = @bitCast(gfd_raw);
            if (gfd_i < 0) {
                failed = true;
            } else {
                const gfd: i32 = @intCast(gfd_i);
                if (linux.write(gfd, gpio_val.ptr, gpio_val.len) != gpio_val.len) failed = true;
                _ = linux.close(gfd);
            }
        }

        if (failed) return error.IO;
    }
};

/// The Flip has no RGB lights.
pub const lights = struct {
    /// Disables scaling.
    pub const scale_max: u32 = 0;
    /// Leaves accents unchanged.
    pub const gamma: f32 = 1.0;
    /// Does nothing.
    pub fn write(_: u24, _: u32) error{IO}!void {}
};
