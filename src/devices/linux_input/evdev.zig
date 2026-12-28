//! Finds input devices by name and reads their current state.

const std = @import("std");
const linux = std.os.linux;
const IOCTL = linux.IOCTL;
const translate = @import("input_translate.zig");
const sticks = @import("sticks.zig");
const evdev = @This();

/// Requests a device name of up to 256 bytes.
pub const EVIOCGNAME_256: u32 = IOCTL.IOR('E', 0x06, [256]u8);
/// Requests the held-key bitmap (`KEY_MAX` 0x2ff).
pub const EVIOCGKEY_96: u32 = IOCTL.IOR('E', 0x18, [translate.key_bitmap_bytes]u8);
/// Requests the switch-state bitmap.
pub const EVIOCGSW_8: u32 = IOCTL.IOR('E', 0x1b, [8]u8);

/// Requests one absolute axis's `input_absinfo` (six 32-bit values).
pub fn eviocgabs(axis: u8) u32 {
    return IOCTL.IOR('E', 0x40 + axis, [24]u8);
}

fn ok(rc: usize) bool {
    return @as(isize, @bitCast(rc)) >= 0;
}

/// Returns the `/dev/input/eventN` path of the first device named `name`, written into `path_buf`.
pub fn findByName(name: []const u8, path_buf: *[32]u8) ?[:0]const u8 {
    var index: u32 = 0;
    while (index < 32) : (index += 1) {
        const path = std.fmt.bufPrintZ(path_buf, "/dev/input/event{d}", .{index}) catch return null;
        const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
        if (!ok(rc)) continue;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        var name_buf: [256]u8 = @splat(0);
        if (!ok(linux.ioctl(fd, EVIOCGNAME_256, @intFromPtr(&name_buf)))) continue;
        if (std.mem.eql(u8, std.mem.sliceTo(&name_buf, 0), name)) return path;
    }
    return null;
}

/// Reads a source's held keys and, for the gamepad, its hat, trigger and `layout` stick axes; null when the keys cannot be read.
pub fn readState(fd: i32, source: translate.Source, layout: ?sticks.Layout) ?translate.SourceState {
    var state: translate.SourceState = .{};
    if (!ok(linux.ioctl(fd, EVIOCGKEY_96, @intFromPtr(&state.keys)))) return null;
    if (source != .player) return state;
    const axes = [_]struct { u8, *i32 }{
        .{ 16, &state.hat_x },
        .{ 17, &state.hat_y },
        .{ 2, &state.z },
        .{ 5, &state.rz },
    };
    for (axes) |axis| {
        var info: [6]i32 = @splat(0);
        if (ok(linux.ioctl(fd, eviocgabs(axis[0]), @intFromPtr(&info)))) axis[1].* = info[0];
    }
    if (layout) |l| {
        for (l.axes(), &state.sticks) |axis, *out| out.* = readAxis(fd, axis.code) orelse .{};
    }
    return state;
}

/// Reads one axis's value and range; null when the ioctl fails.
pub fn readAxis(fd: i32, code: u16) ?sticks.AxisState {
    var info: [6]i32 = @splat(0);
    if (!ok(linux.ioctl(fd, eviocgabs(@intCast(code)), @intFromPtr(&info)))) return null;
    return .{ .value = info[0], .range = .{ .min = info[1], .max = info[2] } };
}

/// Reads the switch-state bitmap; null when the ioctl fails.
pub fn switchBits(fd: i32) ?[8]u8 {
    var bits: [8]u8 = @splat(0);
    if (!ok(linux.ioctl(fd, EVIOCGSW_8, @intFromPtr(&bits)))) return null;
    return bits;
}

/// Supplies the real device calls to the shared jack and stick readers.
pub const SystemOps = struct {
    pub const findByName = evdev.findByName;
    pub const switchBits = evdev.switchBits;
    pub const readAxis = evdev.readAxis;

    /// Opens an input node for polling its state; null when it cannot be opened.
    pub fn open(path: [:0]const u8) ?i32 {
        const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
        return if (ok(rc)) @intCast(rc) else null;
    }

    /// Closes an input node.
    pub fn close(fd: i32) void {
        _ = linux.close(fd);
    }

    /// Returns the monotonic clock in milliseconds.
    pub fn nowMs() i64 {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
    }
};
