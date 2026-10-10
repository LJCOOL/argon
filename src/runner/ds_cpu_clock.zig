//! SigmaStar CPU PLL operations, adapted from DraStic's Miyoo SDL port.
//! https://github.com/tigerhu67/nds_drastic/blob/master/sdl2/src/video/mmiyoo/SDL_video_mmiyoo.c
const std = @import("std");
const divsrc: u64 = 432000000 * 524288;
pub const physical_address = 0x1f206000;
pub const map_size = 0x1000;
pub const min_experimental_mhz = 1500;
pub const max_experimental_mhz = 1800;

pub fn requested(core: []const u8, value: ?[]const u8) ?u32 {
    if (!std.mem.eql(u8, core, "dsperate")) return null;
    const text = value orelse return null;
    const mhz = std.fmt.parseInt(u32, text, 10) catch return null;
    if (mhz < min_experimental_mhz or mhz > max_experimental_mhz) return null;
    return mhz;
}

pub const Settings = struct {
    lpf: u32,
    divider: u16,
    pub fn mhz(self: Settings) u32 {
        return @intCast((divsrc * 32 / (@as(u64, self.lpf) * self.divider) + 500000) / 1000000);
    }
};

pub fn lpfFor(mhz: u32) u32 {
    return @intCast(divsrc / (@as(u64, mhz) * 1000000 / 16));
}

fn validDivider(divider: u16) bool {
    return divider == 2 or divider == 4 or divider == 8 or divider == 16;
}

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
