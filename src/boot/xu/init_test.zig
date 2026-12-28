//! Tests the XU hook-mode init sequence against a scripted fake.
const std = @import("std");
const init = @import("init.zig");

const FakeOps = struct {
    calls: std.ArrayList([]const u8) = .empty,
    fail_remount: bool = false,
    fail_overlay: bool = false,
    missing_start: bool = false,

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
        if (self.fail_remount and flags & init.ms_remount != 0) return error.ReadOnlyFs;
        if (self.fail_overlay and std.mem.eql(u8, fstype, "overlay")) return error.NoDevice;
    }

    pub fn moveMount(self: *FakeOps, src: []const u8, dst: []const u8) !void {
        self.record("move {s} {s}", .{ src, dst });
    }

    pub fn exists(self: *FakeOps, path: []const u8) bool {
        self.record("exists {s}", .{path});
        return !self.missing_start;
    }

    pub fn mkdirP(self: *FakeOps, path: []const u8) !void {
        self.record("mkdir {s}", .{path});
    }

    pub fn quietConsole(self: *FakeOps) void {
        self.record("quiet-console", .{});
    }

    pub fn log(self: *FakeOps, line: []const u8) void {
        _ = self;
        _ = line;
    }

    pub fn setLogFile(self: *FakeOps, path: []const u8) void {
        self.record("logfile {s}", .{path});
    }

    pub fn switchRoot(self: *FakeOps, new_root: []const u8) !void {
        self.record("switch_root {s}", .{new_root});
    }

    fn count(self: *const FakeOps, prefix: []const u8) usize {
        var n: usize = 0;
        for (self.calls.items) |c| {
            if (std.mem.startsWith(u8, c, prefix)) n += 1;
        }
        return n;
    }

    fn expectExact(self: *const FakeOps, expected: []const []const u8) !void {
        if (self.calls.items.len != expected.len) {
            std.debug.print("expected {d} calls, got {d}\ncalls:\n", .{ expected.len, self.calls.items.len });
            for (self.calls.items) |c| std.debug.print("  {s}\n", .{c});
            return error.TestExpectedExact;
        }
        for (expected, self.calls.items) |want, got| try std.testing.expectEqualStrings(want, got);
    }
};

test "hook boot reaches exec_start in order" {
    var ops: FakeOps = .{};
    defer ops.deinit();
    const out = init.run(&ops);
    try std.testing.expect(out == .exec_start);
    try ops.expectExact(&.{
        "quiet-console",
        "mount vfat /dev/mmcblk1p1 /argon-tf2 remount -",
        "mkdir /argon-tf2/.logs",
        "logfile /argon-tf2/.logs/argon-xu-init.log",
        "mkdir /rw",
        "mount tmpfs tmpfs /rw -",
        "mkdir /rw/upper",
        "mkdir /rw/work",
        "mkdir /newroot",
        "mount overlay overlay /newroot lowerdir=/sysroot,upperdir=/rw/upper,workdir=/rw/work",
        "mkdir /newroot/mnt/SDCARD",
        "move /argon-tf2 /newroot/mnt/SDCARD",
        "mkdir /newroot/flash",
        "move /flash /newroot/flash",
        "mkdir /newroot/dev",
        "move /dev /newroot/dev",
        "mkdir /newroot/proc",
        "move /proc /newroot/proc",
        "mkdir /newroot/sys",
        "move /sys /newroot/sys",
        "mkdir /newroot/tmp",
        "mount tmpfs tmpfs /newroot/tmp -",
        "exists /newroot" ++ init.start_script,
        "switch_root /newroot",
    });
    // Stock already mounted these; the init must not mount or loop anything else.
    for ([_][]const u8{ "mount proc", "mount sysfs", "mount devtmpfs", "mount squashfs", "loop" }) |p|
        try std.testing.expectEqual(@as(usize, 0), ops.count(p));
}

test "hook boot logs to the argon card" {
    var ops: FakeOps = .{};
    defer ops.deinit();
    _ = init.run(&ops);
    try std.testing.expectEqualStrings("mount vfat /dev/mmcblk1p1 /argon-tf2 remount -", ops.calls.items[1]);
    try std.testing.expectEqualStrings("logfile /argon-tf2/.logs/argon-xu-init.log", ops.calls.items[3]);
}

test "console is quieted before anything else" {
    var ops: FakeOps = .{ .fail_remount = true };
    defer ops.deinit();
    _ = init.run(&ops);
    try std.testing.expectEqualStrings("quiet-console", ops.calls.items[0]);
}

test "tf2 remount failure powers off" {
    var ops: FakeOps = .{ .fail_remount = true };
    defer ops.deinit();
    const out = init.run(&ops);
    try std.testing.expectEqualStrings("remount-tf2", out.poweroff);
    try std.testing.expectEqual(@as(usize, 0), ops.count("mount tmpfs"));
}

test "overlay failure powers off" {
    var ops: FakeOps = .{ .fail_overlay = true };
    defer ops.deinit();
    const out = init.run(&ops);
    try std.testing.expectEqualStrings("mount-overlay", out.poweroff);
    try std.testing.expectEqual(@as(usize, 0), ops.count("switch_root"));
    try std.testing.expectEqual(@as(usize, 0), ops.count("move"));
}

test "missing start script powers off before switch_root" {
    var ops: FakeOps = .{ .missing_start = true };
    defer ops.deinit();
    const out = init.run(&ops);
    try std.testing.expectEqualStrings("missing-start", out.poweroff);
    try std.testing.expectEqual(@as(usize, 1), ops.count("exists /newroot/mnt/SDCARD/boot/argon-xu-start"));
    try std.testing.expectEqual(@as(usize, 0), ops.count("switch_root"));
}

test "only failure lines reach the console" {
    try std.testing.expect(init.consoleWorthy("fail remount-tf2: ReadOnlyFs"));
    try std.testing.expect(init.consoleWorthy("poweroff: exec-failed"));
    try std.testing.expect(init.consoleWorthy("panic"));
    try std.testing.expect(!init.consoleWorthy("argon-xu-init start"));
    try std.testing.expect(!init.consoleWorthy("switched root"));
}
