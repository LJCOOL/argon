//! Tests card partition selection.
const std = @import("std");
const cards = @import("cards.zig");

const Partition = cards.Partition;

fn part(name: []const u8, flags: struct {
    kernel: bool = false,
    system: bool = false,
    supervisor: bool = false,
    probe_dir: bool = false,
}) Partition {
    return .{
        .name = name,
        .has_kernel = flags.kernel,
        .has_system = flags.system,
        .has_supervisor = flags.supervisor,
        .has_probe_dir = flags.probe_dir,
    };
}

test "select picks stock boot and argon card" {
    const parts = [_]Partition{
        part("mmcblk1p1", .{ .kernel = true, .system = true }),
        part("mmcblk0p1", .{ .supervisor = true }),
    };
    const got = try cards.select(&parts, .argon);
    try std.testing.expectEqualStrings("mmcblk1p1", got.boot);
    try std.testing.expectEqualStrings("mmcblk0p1", got.argon);
}

test "select ignores supervisor on the boot partition" {
    const both = [_]Partition{
        part("mmcblk1p1", .{ .kernel = true, .system = true, .supervisor = true }),
        part("mmcblk0p1", .{ .supervisor = true }),
    };
    const got = try cards.select(&both, .argon);
    try std.testing.expectEqualStrings("mmcblk0p1", got.argon);
    try std.testing.expectError(error.NoArgonCard, cards.select(both[0..1], .argon));
}

test "select without stock boot" {
    const parts = [_]Partition{part("mmcblk0p1", .{ .supervisor = true })};
    try std.testing.expectError(error.NoStockBoot, cards.select(&parts, .argon));
}

test "select probe mode" {
    const parts = [_]Partition{
        part("mmcblk1p1", .{ .kernel = true, .system = true }),
        part("mmcblk0p1", .{ .probe_dir = true }),
    };
    const got = try cards.select(&parts, .probe);
    try std.testing.expectEqualStrings("mmcblk0p1", got.argon);
    try std.testing.expectError(error.NoArgonCard, cards.select(&parts, .argon));
}
