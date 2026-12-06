//! Chooses the stock boot partition and the Argon card from probed partitions.
const std = @import("std");

/// What the early init found on one mountable partition.
pub const Partition = struct {
    name: []const u8,
    has_kernel: bool,
    has_system: bool,
    has_supervisor: bool,
    /// `argon-probe/` exists.
    has_probe_dir: bool,
};

pub const Mode = enum { argon, probe };

/// Partition names, e.g. "mmcblk1p1".
pub const Cards = struct { boot: []const u8, argon: []const u8 };

pub const SelectError = error{ NoStockBoot, NoArgonCard };

/// The boot card is the first partition holding kernel and system; the Argon
/// card is the first other partition carrying the supervisor (or probe dir).
pub fn select(parts: []const Partition, mode: Mode) SelectError!Cards {
    const boot_index = for (parts, 0..) |p, i| {
        if (p.has_kernel and p.has_system) break i;
    } else return error.NoStockBoot;
    for (parts, 0..) |p, i| {
        if (i == boot_index) continue;
        const wanted = switch (mode) {
            .argon => p.has_supervisor,
            .probe => p.has_probe_dir,
        };
        if (wanted) return .{ .boot = parts[boot_index].name, .argon = p.name };
    }
    return error.NoArgonCard;
}
