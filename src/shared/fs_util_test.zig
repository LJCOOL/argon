//! Verifies ensureDir creation, silence on existing directories, and failure logging.
const std = @import("std");
const log = @import("log");
const fs_util = @import("fs_util");

const Fixture = struct {
    tmp: std.testing.TmpDir,
    root: [std.fs.max_path_bytes]u8 = undefined,
    root_len: usize = 0,
    log_path: [std.fs.max_path_bytes + 16:0]u8 = undefined,

    fn init(self: *Fixture) !void {
        self.tmp = std.testing.tmpDir(.{});
        self.root_len = try self.tmp.dir.realPath(std.testing.io, &self.root);
        _ = try std.fmt.bufPrintZ(&self.log_path, "{s}/log/test.log", .{self.root[0..self.root_len]});
        log.open(&self.log_path, .truncate);
    }

    fn deinit(self: *Fixture) void {
        log.close();
        self.tmp.cleanup();
    }

    fn abs(self: *Fixture, buf: []u8, name: []const u8) ![]u8 {
        return std.fmt.bufPrint(buf, "{s}/{s}", .{ self.root[0..self.root_len], name });
    }

    fn readLog(self: *Fixture, buf: []u8) ![]const u8 {
        return self.tmp.dir.readFile(std.testing.io, "log/test.log", buf);
    }
};

test "ensureDir creates missing directory" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const p = try fx.abs(&pb, "made");
    fs_util.ensureDir(std.testing.io, p);
    const st = try fx.tmp.dir.statFile(std.testing.io, "made", .{});
    try std.testing.expect(st.kind == .directory);
}

test "ensureDir is silent when directory exists" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const p = try fx.abs(&pb, "twice");
    fs_util.ensureDir(std.testing.io, p);
    fs_util.ensureDir(std.testing.io, p);
    var lb: [256]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try fx.readLog(&lb)).len);
}

test "ensureDir logs when path is a file" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    try fx.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "afile", .data = "x" });
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const p = try fx.abs(&pb, "afile");
    fs_util.ensureDir(std.testing.io, p);
    var lb: [1024]u8 = undefined;
    const out = try fx.readLog(&lb);
    try std.testing.expect(std.mem.indexOf(u8, out, "ensureDir failed") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, p) != null);
}

test "ensureDir ignores empty path" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    fs_util.ensureDir(std.testing.io, "");
    var lb: [256]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try fx.readLog(&lb)).len);
}
