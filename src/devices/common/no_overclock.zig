//! Supplies CPU clock controls for devices that cannot overclock: nothing is ever mapped.

/// Holds PLL loop-filter and divider values; never produced here.
pub const Settings = struct {
    lpf: u32,
    divider: u16,
    /// Returns 0: this device reports no PLL clock.
    pub fn mhz(self: Settings) u32 {
        _ = self;
        return 0;
    }
};

/// Returns null: this device accepts no experimental clock request.
pub fn requested(core: []const u8, value: ?[]const u8) ?u32 {
    _ = core;
    _ = value;
    return null;
}

/// Returns 0: this device has no loop filter to compute.
pub fn lpfFor(mhz: u32) u32 {
    _ = mhz;
    return 0;
}

/// Always fails: this device has no PLL registers to read.
pub fn read(regs: [*]volatile u16) !Settings {
    _ = regs;
    return error.InvalidClock;
}

/// Always fails: this device has no PLL registers to program.
pub fn program(regs: [*]volatile u16, target: Settings) !void {
    _ = regs;
    _ = target;
    return error.InvalidClock;
}

/// Mirrors the Flip mapping shape; never constructed here.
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
