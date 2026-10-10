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

const pll = @import("ds_cpu_clock.zig");
const builtin = @import("builtin");

/// Owns a temporary DS clock change and the hardware mapping used to restore it.
pub const DsOverclock = struct {
    mapping: [*]u8,
    previous: pll.Settings,
    governor: [32]u8,
    governor_len: usize,
    governor_path: [*:0]const u8,
    speed_path: [*:0]const u8,
    active: bool = true,
    clock_touched: bool = false,

    /// Restores the captured clock and governor, and releases the mapping once.
    pub fn restore(self: *DsOverclock) void {
        if (!self.active) return;
        self.active = false;
        const regs: [*]volatile u16 = @ptrCast(@alignCast(self.mapping));
        var frequency_buf: [24]u8 = undefined;
        const previous_khz = std.fmt.bufPrint(&frequency_buf, "{d}", .{self.previous.mhz() * 1000}) catch "1200000";
        // Keep the kernel's nominal frequency consistent where it supports this rate.
        var restored = true;
        if (self.clock_touched) {
            _ = writeSysFile(self.speed_path, previous_khz);
            pll.program(regs, self.previous) catch {
                restored = false;
                argonrun_log.err("cpu: DS clock restore timed out or failed; restoring governor");
            };
        }
        if (!writeSysFile(self.governor_path, self.governor[0..self.governor_len])) {
            restored = false;
            argonrun_log.err("cpu: DS previous governor restore failed");
        }
        const actual = pll.read(regs) catch null;
        if (actual) |clock| {
            if (clock.lpf != self.previous.lpf or clock.divider != self.previous.divider) restored = false;
        } else restored = false;
        var log_buf: [192]u8 = undefined;
        const message = std.fmt.bufPrint(&log_buf, "cpu: DS clock restore requested_mhz={d} readback_mhz={d} governor={s} ok={}", .{
            self.previous.mhz(), if (actual) |clock| clock.mhz() else 0, self.governor[0..self.governor_len], restored,
        }) catch "cpu: DS clock restoration attempted";
        argonrun_log.info(message);
        _ = linux.munmap(self.mapping, pll.map_size);
    }
};

/// Enables an explicitly requested 1500-1800 MHz experiment on the SigmaStar Mini Flip.
pub fn beginDsOverclock(core: []const u8) ?DsOverclock {
    const env = std.c.getenv("ARGON_DS_CPU_MHZ");
    const value: ?[]const u8 = if (env) |text| std.mem.span(text) else null;
    const requested_mhz = pll.requested(core, value) orelse {
        if (value != null and std.mem.eql(u8, core, "dsperate"))
            argonrun_log.warn("cpu: ARGON_DS_CPU_MHZ ignored; supported experimental range is 1500-1800");
        return null;
    };
    if (comptime builtin.os.tag != .linux or builtin.cpu.arch != .arm or
        !std.mem.eql(u8, device.config.device_display_name, "MINI FLIP"))
    {
        argonrun_log.warn("cpu: DS overclock unavailable on this device");
        return null;
    }
    var governor_buf: [32]u8 = undefined;
    var governor_path: [*:0]const u8 = "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor";
    var speed_path: [*:0]const u8 = "/sys/devices/system/cpu/cpufreq/policy0/scaling_setspeed";
    var governor = readSysFile(governor_path, &governor_buf);
    if (governor.len == 0) {
        governor_path = "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor";
        speed_path = "/sys/devices/system/cpu/cpu0/cpufreq/scaling_setspeed";
        governor = readSysFile(governor_path, &governor_buf);
    }
    if (governor.len == 0) {
        argonrun_log.warn("cpu: DS overclock not applied; cannot capture governor");
        return null;
    }
    const fd_raw: isize = @bitCast(linux.open("/dev/mem", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0));
    if (fd_raw < 0) {
        argonrun_log.warn("cpu: DS overclock not applied; /dev/mem open failed");
        return null;
    }
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    const mapped = linux.mmap(null, pll.map_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, pll.physical_address);
    if (linux.errno(mapped) != .SUCCESS) {
        argonrun_log.warn("cpu: DS overclock not applied; PLL mapping failed");
        return null;
    }
    const mapping: [*]u8 = @ptrFromInt(mapped);
    const regs: [*]volatile u16 = @ptrCast(@alignCast(mapping));
    const previous = pll.read(regs) catch {
        _ = linux.munmap(mapping, pll.map_size);
        argonrun_log.warn("cpu: DS overclock not applied; invalid PLL readback");
        return null;
    };
    var session = DsOverclock{
        .mapping = mapping,
        .previous = previous,
        .governor = governor_buf,
        .governor_len = governor.len,
        .governor_path = governor_path,
        .speed_path = speed_path,
    };
    var applied = false;
    defer if (!applied) session.restore();
    if (!writeSysFile(governor_path, "userspace")) {
        argonrun_log.warn("cpu: DS overclock not applied; userspace governor unavailable");
        return null;
    }
    session.clock_touched = true;
    if (!writeSysFile(speed_path, "1200000")) {
        argonrun_log.warn("cpu: DS overclock not applied; userspace 1200 MHz baseline unavailable");
        return null;
    }
    pll.program(regs, .{ .lpf = pll.lpfFor(requested_mhz), .divider = 2 }) catch {
        argonrun_log.warn("cpu: DS overclock failed; rolling back");
        return null;
    };
    const actual = pll.read(regs) catch return null;
    if (actual.mhz() + 2 < requested_mhz or actual.mhz() > requested_mhz + 2) {
        argonrun_log.warn("cpu: DS overclock readback mismatch; rolling back");
        return null;
    }
    applied = true;
    var log_buf: [128]u8 = undefined;
    const message = std.fmt.bufPrint(&log_buf, "cpu: DS overclock requested_mhz={d} readback_mhz={d} previous_mhz={d} governor=userspace", .{ requested_mhz, actual.mhz(), previous.mhz() }) catch "cpu: DS overclock applied";
    argonrun_log.info(message);
    return session;
}
