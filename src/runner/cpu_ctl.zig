//! Applies best-effort CPU performance controls.
const std = @import("std");
const linux = std.os.linux;

const argonrun_log = @import("log.zig");
const device = @import("device");

fn readSysFile(path: [*:0]const u8, buf: []u8) []const u8 {
    const fd_raw: isize = @bitCast(linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return "";
    const fd: i32 = @intCast(fd_raw);
    const n: isize = @bitCast(linux.read(fd, buf.ptr, buf.len));
    _ = linux.close(fd);
    if (n <= 0) return "";
    return std.mem.trimEnd(u8, buf[0..@intCast(n)], "\n ");
}

fn writeSysFile(path: [*:0]const u8, val: []const u8) bool {
    const fd_raw: isize = @bitCast(linux.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return false;
    const fd: i32 = @intCast(fd_raw);
    const w: isize = @bitCast(linux.write(fd, val.ptr, val.len));
    _ = linux.close(fd);
    return w > 0;
}

/// Requests ondemand governors and permits maximum supported frequencies.
pub fn setCpuGovernorOndemand() void {
    const gov_paths = [_][*:0]const u8{
        "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor",
        "/sys/devices/system/cpu/cpu1/cpufreq/scaling_governor",
        "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor",
    };
    var prev_buf: [32]u8 = undefined;
    const prev = readSysFile(gov_paths[0], &prev_buf);

    var set_count: u32 = 0;
    for (gov_paths) |p| {
        if (writeSysFile(p, "ondemand")) set_count += 1;
    }

    var avail_buf: [256]u8 = undefined;
    const avail = readSysFile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_available_frequencies", &avail_buf);
    var max_khz: u64 = 0;
    var it = std.mem.tokenizeAny(u8, avail, " \t\n");
    while (it.next()) |tok| {
        const v = std.fmt.parseInt(u64, tok, 10) catch continue;
        if (v > max_khz) max_khz = v;
    }
    if (max_khz > 0) {
        var num_buf: [20]u8 = undefined;
        const s = std.fmt.bufPrint(&num_buf, "{d}", .{max_khz}) catch "";
        _ = writeSysFile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq", s);
        _ = writeSysFile("/sys/devices/system/cpu/cpu1/cpufreq/scaling_max_freq", s);
        _ = writeSysFile("/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq", s);
    }

    var cur_buf: [32]u8 = undefined;
    const cur = readSysFile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq", &cur_buf);
    var b: [224]u8 = undefined;
    const m = std.fmt.bufPrint(&b, "cpu: governor ondemand (was {s}, {d} paths set) cur_khz={s} max_khz={d} avail=[{s}]", .{ prev, set_count, cur, max_khz, avail }) catch "cpu: governor set";
    if (set_count > 0) argonrun_log.info(m) else argonrun_log.warn("cpu: no cpufreq path writable");
}

/// Restores ondemand governors without reporting errors.
pub fn restoreCpuGovernor() void {
    const gov_paths = [_][*:0]const u8{
        "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor",
        "/sys/devices/system/cpu/cpu1/cpufreq/scaling_governor",
        "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor",
    };
    for (gov_paths) |p| {
        _ = writeSysFile(p, "ondemand");
    }
    argonrun_log.info("cpu: governor restored to ondemand");
}

/// Writes the emulator PID when possible.
pub fn writePidFile(pid: linux.pid_t) void {
    var pid_buf: [32]u8 = undefined;
    const s = std.fmt.bufPrint(&pid_buf, "{d}\n", .{pid}) catch return;
    const path: [*:0]const u8 = device.emulator_pid_file;
    const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return;
    const fd: i32 = @intCast(fd_i);
    _ = linux.write(fd, s.ptr, s.len);
    _ = linux.close(fd);
}

/// Removes the emulator PID when present.
pub fn removePidFile() void {
    const path: [*:0]const u8 = device.emulator_pid_file;
    _ = linux.unlinkat(linux.AT.FDCWD, path, 0);
}
