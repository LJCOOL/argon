//! Reads device state and shutdown flags.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");

/// Counts control-file reads in host test builds.
pub var control_discovery_reads: u32 = 0;

fn noteControlDiscoveryRead() void {
    if (comptime builtin.is_test) control_discovery_reads += 1;
}

const LOCK_EX: usize = 2;
const LOCK_UN: usize = 8;

fn syscallError(raw: usize) ?linux.E {
    const result: isize = @bitCast(raw);
    if (result >= 0) return null;
    return @enumFromInt(-result);
}

fn openShutdownRequestLock() ?i32 {
    const raw = linux.open(device.shutdown_request_lock_path, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, 0o644);
    const fd_result: isize = @bitCast(raw);
    if (fd_result < 0) return null;
    const fd: i32 = @intCast(fd_result);
    if (syscallError(linux.syscall2(.flock, @intCast(fd), LOCK_EX)) != null) {
        _ = linux.close(fd);
        return null;
    }
    return fd;
}

fn closeShutdownRequestLock(fd: *i32) void {
    if (fd.* < 0) return;
    _ = linux.syscall2(.flock, @intCast(fd.*), LOCK_UN);
    _ = linux.close(fd.*);
    fd.* = -1;
}

fn cleanupShutdownStaging() bool {
    const raw = linux.unlinkat(linux.AT.FDCWD, device.shutdown_requested_staging_tmpfs_path, 0);
    if (syscallError(raw)) |err| return err == .NOENT;
    return true;
}

fn readText(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    if (comptime builtin.os.tag != .linux) return null;
    const fd_raw = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return null;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    const n: isize = @bitCast(linux.read(fd, buf.ptr, buf.len));
    if (n <= 0) return null;
    return std.mem.trim(u8, buf[0..@intCast(n)], " \t\r\n");
}

/// Reads volume percent, clamped to 100.
pub fn readVolume() u8 {
    noteControlDiscoveryRead();
    var buf: [8]u8 = undefined;
    const text = readText(device.volume_tmpfs_path, &buf) orelse return 0;
    const value = std.fmt.parseInt(u8, text, 10) catch return 0;
    return @min(value, 100);
}

/// Reads brightness duty; six becomes zero.
pub fn readBrightness() u8 {
    noteControlDiscoveryRead();
    var buf: [8]u8 = undefined;
    const text = readText(device.brightness_tmpfs_path, &buf) orelse return 0;
    const duty = std.fmt.parseInt(u32, text, 10) catch return 0;
    if (duty == 6) return 0;
    return @intCast(@min(duty, 100));
}

/// Reads battery percent, defaulting to 100.
pub fn readBattery() u8 {
    var buf: [8]u8 = undefined;
    const text = readText(device.battery_tmpfs_path, &buf) orelse return 100;
    return std.fmt.parseInt(u8, text, 10) catch 100;
}

/// Reports charging state, defaulting to false.
pub fn readCharging() bool {
    var buf: [4]u8 = undefined;
    const text = readText(device.charging_tmpfs_path, &buf) orelse return false;
    return std.mem.eql(u8, text, "1");
}

/// Reports mute state, defaulting to false.
pub fn readMute() bool {
    return readMuteState() catch false;
}

/// Describes failures while reading the daemon-published headphone state.
pub const MuteReadError = error{ OpenFailed, ReadFailed, InvalidValue };

/// Reads the daemon-published headphone state without applying a fallback.
pub fn readMuteState() MuteReadError!bool {
    noteControlDiscoveryRead();
    if (comptime builtin.os.tag != .linux) return error.OpenFailed;

    const fd_raw = linux.open(device.internal_audio_mute_tmpfs_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return error.OpenFailed;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    var buf: [4]u8 = undefined;
    const n_raw = linux.read(fd, &buf, buf.len);
    const n_i: isize = @bitCast(n_raw);
    if (n_i <= 0) return error.ReadFailed;

    return parseMuteValue(std.mem.trim(u8, buf[0..@intCast(n_i)], " \t\r\n"));
}

fn parseMuteValue(value: []const u8) MuteReadError!bool {
    if (std.mem.eql(u8, value, "0")) return false;
    if (std.mem.eql(u8, value, "1")) return true;
    return error.InvalidValue;
}

test "strict mute parsing accepts only zero and one" {
    try std.testing.expectEqual(false, try parseMuteValue("0"));
    try std.testing.expectEqual(true, try parseMuteValue("1"));
    try std.testing.expectError(error.InvalidValue, parseMuteValue("2"));
    try std.testing.expectError(error.InvalidValue, parseMuteValue(""));
}

/// Publishes the rendered-CRT shutdown request and reports whether publication succeeded.
pub fn writeShutdownRequested(rendered_crt: bool) bool {
    if (comptime builtin.os.tag != .linux) return true;
    const content: []const u8 = if (rendered_crt) "1\n" else "0\n";
    var lock_fd = openShutdownRequestLock() orelse return false;
    defer closeShutdownRequestLock(&lock_fd);

    const staging_path: [*:0]const u8 = device.shutdown_requested_staging_tmpfs_path;
    const consumed_path: [*:0]const u8 = device.shutdown_requested_tmpfs_path;
    const fd_raw = linux.open(staging_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return false;
    const fd: i32 = @intCast(fd_i);

    var offset: usize = 0;
    var write_ok = true;
    while (offset < content.len) {
        const raw = linux.write(fd, content.ptr + offset, content.len - offset);
        const result: isize = @bitCast(raw);
        if (result > 0) {
            offset += @intCast(result);
        } else if (result < 0 and @as(linux.E, @enumFromInt(-result)) == .INTR) {
            continue;
        } else {
            write_ok = false;
            break;
        }
    }

    const close_result: isize = @bitCast(linux.close(fd));
    if (!write_ok or close_result < 0) {
        if (!cleanupShutdownStaging()) return false;
        return false;
    }
    if (@as(isize, @bitCast(linux.renameat(linux.AT.FDCWD, staging_path, linux.AT.FDCWD, consumed_path))) < 0) {
        if (!cleanupShutdownStaging()) return false;
        return false;
    }
    return true;
}
