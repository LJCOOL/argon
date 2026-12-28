//! Exercises overlay filename resolution and user overrides.

const subject = @import("overlays.zig");
const std = @import("std");

const io = std.testing.io;
const allocator = std.testing.allocator;

fn touch(dir: std.Io.Dir, path: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(io, parent);
    try dir.writeFile(io, .{ .sub_path = path, .data = "png" });
}

fn expectPath(root: []const u8, rel: []const u8, actual: ?[:0]u8) !void {
    const got = actual orelse return error.TestExpectedPath;
    defer allocator.free(got);
    const want = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ root, rel });
    defer allocator.free(want);
    try std.testing.expectEqualStrings(want, got);
}

const Fixture = struct {
    tmp: std.testing.TmpDir,
    buf: [std.fs.max_path_bytes]u8 = undefined,
    root: []const u8 = &.{},

    fn init(self: *Fixture) !void {
        self.tmp = std.testing.tmpDir(.{});
        const n = try self.tmp.dir.realPath(io, &self.buf);
        self.root = self.buf[0..n];
    }

    fn resolve(self: *Fixture, mode: subject.Mode) !?[:0]u8 {
        var user_buf: [std.fs.max_path_bytes]u8 = undefined;
        var sys_buf: [std.fs.max_path_bytes]u8 = undefined;
        const user = try std.fmt.bufPrint(&user_buf, "{s}/Overlays", .{self.root});
        const sys = try std.fmt.bufPrint(&sys_buf, "{s}/GBA.system", .{self.root});
        return subject.resolve(allocator, io, user, sys, "GBA", 752, 560, mode);
    }
};

test "resolve: built-in fit file found" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    try touch(f.tmp.dir, "GBA.system/overlays/752x560.fit.png");
    try expectPath(f.root, "GBA.system/overlays/752x560.fit.png", try f.resolve(.fit));
}

test "resolve: missing mode returns null" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    try touch(f.tmp.dir, "GBA.system/overlays/752x560.fit.png");
    try std.testing.expectEqual(@as(?[:0]u8, null), try f.resolve(.integer));
}

test "resolve: user override wins per file" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    try touch(f.tmp.dir, "GBA.system/overlays/752x560.fit.png");
    try touch(f.tmp.dir, "GBA.system/overlays/752x560.integer.png");
    try touch(f.tmp.dir, "Overlays/GBA/752x560.fit.png");
    try expectPath(f.root, "Overlays/GBA/752x560.fit.png", try f.resolve(.fit));
    try expectPath(f.root, "GBA.system/overlays/752x560.integer.png", try f.resolve(.integer));
}

test "resolve: user tag folder matches case-insensitively" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    try touch(f.tmp.dir, "Overlays/gba/752x560.fit.png");
    try expectPath(f.root, "Overlays/gba/752x560.fit.png", try f.resolve(.fit));
}

test "resolve: other resolution ignored" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    try touch(f.tmp.dir, "GBA.system/overlays/1024x768.fit.png");
    try touch(f.tmp.dir, "Overlays/GBA/1024x768.fit.png");
    try std.testing.expectEqual(@as(?[:0]u8, null), try f.resolve(.fit));
}

test "resolve: missing user root is not an error" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    try std.testing.expectEqual(@as(?[:0]u8, null), try f.resolve(.fit));
    try touch(f.tmp.dir, "GBA.system/overlays/752x560.integer.png");
    try expectPath(f.root, "GBA.system/overlays/752x560.integer.png", try f.resolve(.integer));
}

test "resolve: unreadable user root falls back to the built-in file" {
    var f: Fixture = .{ .tmp = undefined };
    try f.init();
    defer f.tmp.cleanup();
    try touch(f.tmp.dir, "GBA.system/overlays/752x560.fit.png");
    var sys_buf: [std.fs.max_path_bytes]u8 = undefined;
    const sys = try std.fmt.bufPrint(&sys_buf, "{s}/GBA.system", .{f.root});
    try expectPath(f.root, "GBA.system/overlays/752x560.fit.png", try subject.resolve(allocator, io, "/bad\x00root", sys, "GBA", 752, 560, .fit));
}
