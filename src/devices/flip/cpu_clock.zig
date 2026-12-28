//! SigmaStar CPU PLL operations and register mapping, adapted from DraStic's Miyoo SDL port.
//! https://github.com/tigerhu67/nds_drastic/blob/master/sdl2/src/video/mmiyoo/SDL_video_mmiyoo.c
//! This is an altered version, rewritten in Zig. The original's notice follows.
//!
//! Copyright (C) 1997-2022 Sam Lantinga <slouken@libsdl.org>
//! Copyright (C) 2022-2022 Steward Fu <steward.fu@gmail.com>
//!
//! This software is provided 'as-is', without any express or implied
//! warranty.  In no event will the authors be held liable for any damages
//! arising from the use of this software.
//!
//! Permission is granted to anyone to use this software for any purpose,
//! including commercial applications, and to alter it and redistribute it
//! freely, subject to the following restrictions:
//!
//! 1. The origin of this software must not be misrepresented; you must not
//!    claim that you wrote the original software. If you use this software
//!    in a product, an acknowledgment in the product documentation would be
//!    appreciated but is not required.
//! 2. Altered source versions must be plainly marked as such, and must not be
//!    misrepresented as being the original software.
//! 3. This notice may not be removed or altered from any source distribution.
const std = @import("std");
const linux = std.os.linux;
const divsrc: u64 = 432000000 * 524288;
/// Gives the physical address of the PLL register page.
pub const physical_address = 0x1f206000;
/// Gives the PLL register page size in bytes.
pub const map_size = 0x1000;
/// Gives the lowest accepted experimental clock in MHz.
pub const min_experimental_mhz = 1500;
/// Gives the highest accepted experimental clock in MHz.
pub const max_experimental_mhz = 1800;

/// Reports whether a core may use benchmark mode and experimental clocks.
pub fn benchmarkCore(core: []const u8) bool {
    return std.mem.eql(u8, core, "dsperate") or std.mem.eql(u8, core, "parallel_n64");
}

/// Parses an explicit clock request for a benchmark core, or returns null when absent or out of range.
pub fn requested(core: []const u8, value: ?[]const u8) ?u32 {
    if (!benchmarkCore(core)) return null;
    const text = value orelse return null;
    const mhz = std.fmt.parseInt(u32, text, 10) catch return null;
    if (mhz < min_experimental_mhz or mhz > max_experimental_mhz) return null;
    return mhz;
}

/// Holds PLL loop-filter and divider values.
pub const Settings = struct {
    lpf: u32,
    divider: u16,
    /// Converts the settings to a rounded clock in MHz.
    pub fn mhz(self: Settings) u32 {
        return @intCast((divsrc * 32 / (@as(u64, self.lpf) * self.divider) + 500000) / 1000000);
    }
};

/// Computes the loop-filter value for a target clock in MHz.
pub fn lpfFor(mhz: u32) u32 {
    return @intCast(divsrc / (@as(u64, mhz) * 1000000 / 16));
}

fn validDivider(divider: u16) bool {
    return divider == 2 or divider == 4 or divider == 8 or divider == 16;
}

/// Reads the current PLL settings and rejects implausible values.
pub fn read(regs: [*]volatile u16) !Settings {
    var lpf = @as(u32, regs[0x2a4]) | (@as(u32, regs[0x2a6]) << 16);
    const divider = (regs[0x232] & 0xf) + 1;
    if (lpf == 0) {
        const bytes: [*]volatile u8 = @ptrCast(regs);
        lpf = (@as(u32, bytes[0x2c2 << 1]) << 16) |
            (@as(u32, bytes[0x2c1 << 1]) << 8) | bytes[0x2c0 << 1];
    }
    if (lpf == 0 or !validDivider(divider)) return error.InvalidClock;
    const settings = Settings{ .lpf = lpf, .divider = divider };
    if (settings.mhz() < 100 or settings.mhz() > 2000) return error.InvalidClock;
    return settings;
}

/// Programs the PLL and fails on invalid settings or lock timeout.
pub fn program(regs: [*]volatile u16, target: Settings) !void {
    const old_divider = (regs[0x232] & 0xf) + 1;
    if (target.lpf == 0 or !validDivider(target.divider) or !validDivider(old_divider)) return error.InvalidClock;
    var divider = old_divider;
    while (divider < target.divider) {
        divider *= 2;
        regs[0x232] = (regs[0x232] & 0xfff0) | (divider - 1);
    }
    regs[0x2a8] = 0;
    regs[0x2ae] = 0x000f;
    regs[0x2a4] = @truncate(target.lpf);
    regs[0x2a6] = @truncate(target.lpf >> 16);
    regs[0x2b0] = 1;
    regs[0x2b2] |= 0x1000;
    regs[0x2a8] = 1;
    var polls: usize = 0;
    while ((regs[0x2ba] & 1) == 0) : (polls += 1) {
        if (polls == 1000000) return error.Timeout;
    }
    regs[0x2a0] = @truncate(target.lpf);
    regs[0x2a2] = @truncate(target.lpf >> 16);
    while (divider > target.divider) {
        divider /= 2;
        regs[0x232] = (regs[0x232] & 0xfff0) | (divider - 1);
    }
}

/// Holds a live mapping of the PLL register page.
pub const Mapping = struct {
    base: [*]u8,
    regs: [*]volatile u16,

    /// Releases the register mapping.
    pub fn unmap(self: Mapping) void {
        _ = linux.munmap(self.base, map_size);
    }
};

/// Maps the PLL register page through /dev/mem.
pub fn mapRegisters() error{ OpenFailed, MapFailed }!Mapping {
    const fd_raw: isize = @bitCast(linux.open("/dev/mem", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return error.OpenFailed;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    const mapped = linux.mmap(null, map_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, physical_address);
    if (linux.errno(mapped) != .SUCCESS) return error.MapFailed;
    const base: [*]u8 = @ptrFromInt(mapped);
    return .{ .base = base, .regs = @ptrCast(@alignCast(base)) };
}
