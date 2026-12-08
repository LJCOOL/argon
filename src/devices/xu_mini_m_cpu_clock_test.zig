const std = @import("std");
const clock = @import("xu_mini_m_cpu_clock.zig");

const Root = struct {
    tmp: std.testing.TmpDir,
    buf: [std.fs.max_path_bytes]u8 = undefined,

    fn create() !Root {
        const self: Root = .{ .tmp = std.testing.tmpDir(.{}) };
        try std.Io.Dir.createDirPath(self.tmp.dir, std.testing.io, "sys/devices/system/cpu/cpufreq/policy0");
        try std.Io.Dir.writeFile(self.tmp.dir, std.testing.io, .{ .sub_path = "sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq", .data = "1296000\n" });
        return self;
    }
};

fn rootPath(root: *Root) ![]const u8 {
    const len = try root.tmp.dir.realPath(std.testing.io, &root.buf);
    return root.buf[0..len];
}

test "clamps above 1296000" {
    var root = try Root.create();
    defer root.tmp.cleanup();
    const path = try rootPath(&root);
    try clock.setMaxKhz(path, 1800000);
    try std.testing.expectEqual(@as(u32, 1296000), try clock.readMaxKhz(path));
}

test "clamps below 1008000" {
    var root = try Root.create();
    defer root.tmp.cleanup();
    const path = try rootPath(&root);
    try clock.setMaxKhz(path, 600000);
    try std.testing.expectEqual(@as(u32, 1008000), try clock.readMaxKhz(path));
}

test "round-trips" {
    var root = try Root.create();
    defer root.tmp.cleanup();
    const path = try rootPath(&root);
    try clock.setMaxKhz(path, 1200000);
    try std.testing.expectEqual(@as(u32, 1200000), try clock.readMaxKhz(path));
}

test "pll surface stays inert" {
    try std.testing.expectError(error.OpenFailed, clock.mapRegisters());
    try std.testing.expectEqual(@as(?u32, null), clock.requested("any", "1500"));
}
