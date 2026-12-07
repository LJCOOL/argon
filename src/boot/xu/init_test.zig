//! Tests the XU initramfs /init sequence against a scripted fake.
const std = @import("std");
const init = @import("init.zig");
const cards = @import("cards.zig");

const boot_files = [_][]const u8{ "/cards/mmcblk1p1/KERNEL", "/cards/mmcblk1p1/SYSTEM" };
const argon_files = [_][]const u8{"/cards/mmcblk0p1/boot/argon-supervisor"};
const probe_files = [_][]const u8{"/cards/mmcblk0p1/argon-probe"};

const FakeOps = struct {
    calls: std.ArrayList([]const u8) = .empty,
    files: []const []const u8 = &.{},
    /// Partitions listed from poll `appear_at` (0-based) onward.
    partitions: []const []const u8 = &.{},
    appear_at: usize = 0,
    polls: usize = 0,
    fail_overlay: bool = false,

    fn deinit(self: *FakeOps) void {
        for (self.calls.items) |c| std.testing.allocator.free(c);
        self.calls.deinit(std.testing.allocator);
    }

    fn record(self: *FakeOps, comptime fmt: []const u8, args: anytype) void {
        const line = std.fmt.allocPrint(std.testing.allocator, fmt, args) catch @panic("oom");
        self.calls.append(std.testing.allocator, line) catch @panic("oom");
    }

    pub fn mountFs(self: *FakeOps, src: []const u8, dst: []const u8, fstype: []const u8, flags: u32, data: ?[]const u8) !void {
        const ro = if (flags & init.ms_rdonly != 0) " ro" else "";
        const remount = if (flags & init.ms_remount != 0) " remount" else "";
        self.record("mount {s} {s} {s}{s}{s} {s}", .{ fstype, src, dst, ro, remount, data orelse "-" });
        if (self.fail_overlay and std.mem.eql(u8, fstype, "overlay")) return error.NoDevice;
    }

    pub fn moveMount(self: *FakeOps, src: []const u8, dst: []const u8) !void {
        self.record("move {s} {s}", .{ src, dst });
    }

    pub fn mkdirP(self: *FakeOps, path: []const u8) !void {
        self.record("mkdir {s}", .{path});
    }

    pub fn exists(self: *FakeOps, path: []const u8) bool {
        for (self.files) |f| if (std.mem.eql(u8, f, path)) return true;
        return false;
    }

    pub fn listPartitions(self: *FakeOps, buf: *[16][32]u8) []const []const u8 {
        const S = struct {
            var slices: [16][]const u8 = undefined;
        };
        defer self.polls += 1;
        if (self.polls < self.appear_at) return &.{};
        for (self.partitions, 0..) |p, i| {
            @memcpy(buf[i][0..p.len], p);
            S.slices[i] = buf[i][0..p.len];
        }
        return S.slices[0..self.partitions.len];
    }

    pub fn loopAttachReadOnly(self: *FakeOps, file: []const u8, out: *[32]u8) ![]const u8 {
        self.record("loop {s}", .{file});
        const dev = "/dev/loop0";
        @memcpy(out[0..dev.len], dev);
        return out[0..dev.len];
    }

    pub fn sleepMs(self: *FakeOps, ms: u32) void {
        self.record("sleep {d}", .{ms});
    }

    pub fn log(self: *FakeOps, line: []const u8) void {
        _ = self;
        _ = line;
    }

    pub fn setLogFile(self: *FakeOps, path: []const u8) void {
        self.record("logfile {s}", .{path});
    }

    pub fn copyFile(self: *FakeOps, src: []const u8, dst: []const u8) !void {
        self.record("copy {s} {s}", .{ src, dst });
    }

    pub fn writeFile(self: *FakeOps, path: []const u8, bytes: []const u8) !void {
        self.record("write {s}\n{s}", .{ path, bytes });
    }

    pub fn switchRoot(self: *FakeOps, new_root: []const u8) !void {
        self.record("switchRoot {s}", .{new_root});
    }

    fn count(self: *const FakeOps, prefix: []const u8) usize {
        var n: usize = 0;
        for (self.calls.items) |c| {
            if (std.mem.startsWith(u8, c, prefix)) n += 1;
        }
        return n;
    }

    fn expectInOrder(self: *const FakeOps, expected: []const []const u8) !void {
        var at: usize = 0;
        for (expected) |want| {
            while (at < self.calls.items.len and !std.mem.eql(u8, self.calls.items[at], want)) at += 1;
            if (at == self.calls.items.len) {
                std.debug.print("missing in order: {s}\ncalls:\n", .{want});
                for (self.calls.items) |c| std.debug.print("  {s}\n", .{c});
                return error.TestExpectedInOrder;
            }
            at += 1;
        }
    }
};

const both = [_][]const u8{ "mmcblk1p1", "mmcblk0p1" };
const all_files = boot_files ++ argon_files;

test "argon boot reaches exec_start in order" {
    var ops: FakeOps = .{ .files = &all_files, .partitions = &both };
    defer ops.deinit();
    const out = init.run(&ops, .argon);
    try std.testing.expect(out == .exec_start);
    try ops.expectInOrder(&.{
        "mount proc proc /proc -",
        "mount sysfs sysfs /sys -",
        "mount devtmpfs devtmpfs /dev -",
        "mount vfat /dev/mmcblk1p1 /cards/mmcblk1p1 ro -",
        "mount vfat /dev/mmcblk0p1 /cards/mmcblk0p1 ro -",
        "mount vfat /dev/mmcblk0p1 /cards/mmcblk0p1 remount -",
        "loop /cards/mmcblk1p1/SYSTEM",
        "mount squashfs /dev/loop0 /lower ro -",
        "mount tmpfs tmpfs /rw -",
        "mkdir /rw/upper",
        "mkdir /rw/work",
        "mount overlay overlay /newroot lowerdir=/lower,upperdir=/rw/upper,workdir=/rw/work",
        "mkdir /newroot/mnt/SDCARD",
        "mkdir /newroot/flash",
        "move /cards/mmcblk0p1 /newroot/mnt/SDCARD",
        "move /cards/mmcblk1p1 /newroot/flash",
        "move /dev /newroot/dev",
        "move /proc /newroot/proc",
        "move /sys /newroot/sys",
        "mount tmpfs tmpfs /newroot/tmp -",
        "switchRoot /newroot",
    });
    try std.testing.expectEqual(@as(usize, 0), ops.count("sleep"));
}

test "partitions appear late" {
    var ops: FakeOps = .{ .files = &all_files, .partitions = &both, .appear_at = 2 };
    defer ops.deinit();
    const out = init.run(&ops, .argon);
    try std.testing.expect(out == .exec_start);
    try std.testing.expectEqual(@as(usize, 2), ops.count("sleep 50"));
    try std.testing.expectEqual(@as(usize, 2), ops.count("sleep"));
}

test "no argon card powers off" {
    var ops: FakeOps = .{ .files = &boot_files, .partitions = &.{"mmcblk1p1"} };
    defer ops.deinit();
    const out = init.run(&ops, .argon);
    try std.testing.expectEqualStrings("no-argon-card", out.poweroff);
    try std.testing.expectEqual(@as(usize, 100), ops.polls);
    try std.testing.expectEqual(@as(usize, 0), ops.count("loop"));
    // Each partition is mounted once, not once per poll.
    try std.testing.expectEqual(@as(usize, 1), ops.count("mount vfat"));
}

test "no stock boot powers off" {
    var ops: FakeOps = .{ .files = &argon_files, .partitions = &.{"mmcblk0p1"} };
    defer ops.deinit();
    const out = init.run(&ops, .argon);
    try std.testing.expectEqualStrings("no-stock-boot", out.poweroff);
}

test "overlay failure powers off" {
    var ops: FakeOps = .{ .files = &all_files, .partitions = &both, .fail_overlay = true };
    defer ops.deinit();
    const out = init.run(&ops, .argon);
    try std.testing.expectEqualStrings("mount-overlay", out.poweroff);
    try std.testing.expectEqual(@as(usize, 0), ops.count("switchRoot"));
    try std.testing.expectEqual(@as(usize, 0), ops.count("move"));
}

test "probe mode stops before system" {
    const files = boot_files ++ probe_files;
    var ops: FakeOps = .{ .files = &files, .partitions = &both };
    defer ops.deinit();
    const out = init.run(&ops, .probe);
    try std.testing.expectEqualStrings("mmcblk1p1", out.probe_ready.boot);
    try std.testing.expectEqualStrings("mmcblk0p1", out.probe_ready.argon);
    try std.testing.expectEqual(@as(usize, 0), ops.count("loop"));
    try ops.expectInOrder(&.{"mount vfat /dev/mmcblk0p1 /cards/mmcblk0p1 remount -"});
}

test "argon boot logs to the argon card" {
    var ops: FakeOps = .{ .files = &all_files, .partitions = &both };
    defer ops.deinit();
    _ = init.run(&ops, .argon);
    try ops.expectInOrder(&.{
        "mount vfat /dev/mmcblk0p1 /cards/mmcblk0p1 remount -",
        "mkdir /cards/mmcblk0p1/.logs",
        "logfile /cards/mmcblk0p1/.logs/argon-xu-init.log",
    });
}

test "probe mode without stock boot writes a rescue report to the probe card" {
    var ops: FakeOps = .{ .files = &probe_files, .partitions = &.{"mmcblk0p1"} };
    defer ops.deinit();
    const out = init.run(&ops, .probe);
    try std.testing.expectEqualStrings("no-stock-boot", out.poweroff);
    try ops.expectInOrder(&.{
        "mount vfat /dev/mmcblk0p1 /cards/mmcblk0p1 ro -",
        "mount vfat /dev/mmcblk0p1 /cards/mmcblk0p1 remount -",
        "mkdir /cards/mmcblk0p1/argon-probe/report",
        "logfile /cards/mmcblk0p1/argon-probe/report/argon-xu-init.log",
        "copy /proc/partitions /cards/mmcblk0p1/argon-probe/report/proc-partitions.txt",
        "write /cards/mmcblk0p1/argon-probe/report/partitions.txt\n" ++
            "mmcblk0p1 kernel=no system=no supervisor=no probe_dir=yes\n",
    });
}

test "probe rescue never remounts a partition with KERNEL or SYSTEM" {
    const files = [_][]const u8{ "/cards/mmcblk1p1/KERNEL", "/cards/mmcblk1p1/argon-probe" };
    var ops: FakeOps = .{ .files = &files, .partitions = &.{"mmcblk1p1"} };
    defer ops.deinit();
    const out = init.run(&ops, .probe);
    try std.testing.expectEqualStrings("no-stock-boot", out.poweroff);
    for (ops.calls.items) |c| try std.testing.expect(std.mem.indexOf(u8, c, "remount") == null);
    try std.testing.expectEqual(@as(usize, 0), ops.count("write"));
    try std.testing.expectEqual(@as(usize, 0), ops.count("copy"));
}

test "argon mode without stock boot writes no rescue report" {
    const files = argon_files ++ probe_files;
    var ops: FakeOps = .{ .files = &files, .partitions = &.{"mmcblk0p1"} };
    defer ops.deinit();
    _ = init.run(&ops, .argon);
    try std.testing.expectEqual(@as(usize, 0), ops.count("write"));
    for (ops.calls.items) |c| try std.testing.expect(std.mem.indexOf(u8, c, "remount") == null);
}

test "only mmcblk partitions are listed" {
    const isMmcPartition = @import("linux_ops.zig").isMmcPartition;
    try std.testing.expect(isMmcPartition("mmcblk0p1"));
    try std.testing.expect(isMmcPartition("mmcblk1p12"));
    try std.testing.expect(!isMmcPartition("mmcblk0"));
    try std.testing.expect(!isMmcPartition("mmcblk0boot0"));
    try std.testing.expect(!isMmcPartition("mmcblk0p"));
    try std.testing.expect(!isMmcPartition("loop0"));
}
