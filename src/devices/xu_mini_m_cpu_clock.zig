//! XU Mini M CPU clock controls: a cpufreq ceiling through sysfs. The PLL overclock surface
//! mirrors the Brick's inert one, since the RK3326 has no SigmaStar PLL page. Needs libc.

const std = @import("std");
const c = std.c;

/// Lowest accepted cpufreq ceiling in kHz.
pub const min_khz: u32 = 1008000;
/// Highest accepted cpufreq ceiling in kHz.
pub const max_khz: u32 = 1296000;

const max_freq_rel = "/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq";

fn maxFreqPath(root: []const u8, buf: *[std.fs.max_path_bytes]u8) error{NameTooLong}![:0]const u8 {
    return std.fmt.bufPrintZ(buf, "{s}{s}", .{ std.mem.trimEnd(u8, root, "/"), max_freq_rel }) catch error.NameTooLong;
}

/// Writes `khz`, clamped to `min_khz`..`max_khz`, as the policy0 ceiling under `root`.
pub fn setMaxKhz(root: []const u8, khz: u32) !void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try maxFreqPath(root, &path_buf);
    var num_buf: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&num_buf, "{d}\n", .{std.math.clamp(khz, min_khz, max_khz)}) catch unreachable;
    const fd = c.open(path, .{ .ACCMODE = .WRONLY, .TRUNC = true, .CLOEXEC = true });
    if (fd < 0) return error.OpenFailed;
    defer _ = c.close(fd);
    if (c.write(fd, text.ptr, text.len) != @as(isize, @intCast(text.len))) return error.WriteFailed;
}

/// Reads the policy0 ceiling under `root` in kHz.
pub fn readMaxKhz(root: []const u8) !u32 {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try maxFreqPath(root, &path_buf);
    const fd = c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return error.OpenFailed;
    defer _ = c.close(fd);
    var buf: [32]u8 = undefined;
    const n = c.read(fd, &buf, buf.len);
    if (n <= 0) return error.ReadFailed;
    return std.fmt.parseInt(u32, std.mem.trim(u8, buf[0..@intCast(n)], " \n\t"), 10);
}

/// Holds PLL loop-filter and divider values; never produced on the XU Mini M.
pub const Settings = struct {
    lpf: u32,
    divider: u16,
    /// Returns 0: the XU Mini M reports no PLL clock.
    pub fn mhz(self: Settings) u32 {
        _ = self;
        return 0;
    }
};

/// Returns null: the XU Mini M accepts no experimental clock request.
pub fn requested(core: []const u8, value: ?[]const u8) ?u32 {
    _ = core;
    _ = value;
    return null;
}

/// Returns 0: the XU Mini M has no loop filter to compute.
pub fn lpfFor(mhz: u32) u32 {
    _ = mhz;
    return 0;
}

/// Always fails: the XU Mini M has no PLL registers to read.
pub fn read(regs: [*]volatile u16) !Settings {
    _ = regs;
    return error.InvalidClock;
}

/// Always fails: the XU Mini M has no PLL registers to program.
pub fn program(regs: [*]volatile u16, target: Settings) !void {
    _ = regs;
    _ = target;
    return error.InvalidClock;
}

/// Mirrors the Flip mapping shape; never constructed on the XU Mini M.
pub const Mapping = struct {
    base: [*]u8,
    regs: [*]volatile u16,

    /// Does nothing: no mapping ever exists.
    pub fn unmap(self: Mapping) void {
        _ = self;
    }
};

/// Always fails with `error.OpenFailed`, so no caller can reach physical memory.
pub fn mapRegisters() error{ OpenFailed, MapFailed }!Mapping {
    return error.OpenFailed;
}
