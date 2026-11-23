//! Exercises dev recording take state and raw frame writing.

const std = @import("std");
const subject = @import("dev_recording.zig");
const Access = subject.TestAccess;
const io = std.testing.io;

const Fixture = struct {
    tmp: std.testing.TmpDir,
    root_buf: [std.fs.max_path_bytes]u8 = undefined,
    boot_buf: [std.fs.max_path_bytes]u8 = undefined,
    root: []const u8 = "",

    fn init(self: *Fixture) !void {
        self.tmp = std.testing.tmpDir(.{});
        const n = try self.tmp.dir.realPath(io, &self.root_buf);
        const suffix = try std.fmt.bufPrint(self.root_buf[n..], "/recordings", .{});
        self.root = self.root_buf[0 .. n + suffix.len];
        const dir = self.root_buf[0..n];
        const boot = try std.fmt.bufPrint(&self.boot_buf, "{s}/boot_id", .{dir});
        try self.tmp.dir.writeFile(io, .{ .sub_path = "boot_id", .data = "boot-a\n" });
        Access.reset();
        Access.setRoot(self.root);
        Access.setBootIdPath(boot);
    }

    fn deinit(self: *Fixture) void {
        Access.reset();
        self.tmp.cleanup();
    }

    fn read(self: *Fixture, comptime sub: []const u8, buf: []u8) ![]u8 {
        return self.tmp.dir.readFile(io, "recordings/" ++ sub, buf);
    }

    fn exists(self: *Fixture, comptime sub: []const u8) bool {
        self.tmp.dir.access(io, "recordings/" ++ sub, .{}) catch return false;
        return true;
    }
};

test "argbToRgb565 packs channels" {
    try std.testing.expectEqual(@as(u16, 0xF800), subject.argbToRgb565(0xFFFF0000));
    try std.testing.expectEqual(@as(u16, 0x07E0), subject.argbToRgb565(0xFF00FF00));
    try std.testing.expectEqual(@as(u16, 0x001F), subject.argbToRgb565(0xFF0000FF));
    try std.testing.expectEqual(@as(u16, 0xFFFF), subject.argbToRgb565(0xFFFFFFFF));
}

test "toggle starts and stops" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var buf: [512]u8 = undefined;

    subject.toggle(io);
    try std.testing.expect(subject.active());
    const state = try f.read("active", &buf);
    try std.testing.expect(std.mem.indexOf(u8, state, "next=0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, state, "boot=boot-a\n") != null);

    subject.toggle(io);
    try std.testing.expect(!subject.active());
    try std.testing.expect(!f.exists("active"));
    try std.testing.expect(f.exists("take-0001/take.json"));
}

test "frames are numbered and sized" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var buf: [512]u8 = undefined;

    subject.toggle(io);
    subject.beginSegment(io, .launcher, 60, .logical);
    const px = [_]u32{0xFFFF0000} ** 8;
    subject.writeFrame(io, &px, 4, 2, 4);
    subject.writeFrame(io, &px, 4, 2, 4);
    const a = try f.read("take-0001/frame-000000.raw", &buf);
    try std.testing.expectEqual(@as(usize, 16), a.len);
    try std.testing.expectEqual(@as(u8, 0x00), a[0]);
    try std.testing.expectEqual(@as(u8, 0xF8), a[1]);
    const b = try f.read("take-0001/frame-000001.raw", &buf);
    try std.testing.expectEqual(@as(usize, 16), b.len);
    const state = try f.read("active", &buf);
    try std.testing.expect(std.mem.indexOf(u8, state, "next=2\n") != null);
}

test "writeRepeat duplicates last frame" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    subject.toggle(io);
    subject.beginSegment(io, .launcher, 60, .logical);
    const px = [_]u32{ 0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFFFFFFFF, 1, 2, 3, 4 };
    subject.writeFrame(io, &px, 4, 2, 4);
    subject.writeFrame(io, &px, 4, 2, 4);
    subject.writeRepeat(io);
    var a: [64]u8 = undefined;
    var b: [64]u8 = undefined;
    const one = try f.read("take-0001/frame-000001.raw", &a);
    const two = try f.read("take-0001/frame-000002.raw", &b);
    try std.testing.expectEqualSlices(u8, one, two);
}

test "resume continues index and opens segment" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var buf: [2048]u8 = undefined;

    subject.toggle(io);
    subject.beginSegment(io, .launcher, 60, .logical);
    const px = [_]u32{0xFF000000} ** 8;
    subject.writeFrame(io, &px, 4, 2, 4);
    subject.writeFrame(io, &px, 4, 2, 4);

    Access.reset();
    Access.setRoot(f.root);
    try std.testing.expect(!subject.active());
    subject.resumeAtStartup(io);
    try std.testing.expect(subject.active());
    subject.beginSegment(io, .runner_core, 50, .panel_reversed);

    const json = try f.read("take-0001/take.json", &buf);
    var doc = try std.json.parseFromSlice(struct {
        width: u32,
        height: u32,
        format: []const u8,
        segments: []const struct { start: u32, producer: []const u8, fps: f64, orientation: []const u8 },
    }, std.testing.allocator, json, .{});
    defer doc.deinit();
    try std.testing.expectEqual(@as(u32, 752), doc.value.width);
    try std.testing.expectEqual(@as(usize, 2), doc.value.segments.len);
    try std.testing.expectEqual(@as(u32, 2), doc.value.segments[1].start);
    try std.testing.expectEqual(@as(f64, 50), doc.value.segments[1].fps);
    try std.testing.expectEqualStrings("runner_core", doc.value.segments[1].producer);
}

test "stale boot id is cleared" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.tmp.dir.createDirPath(io, "recordings");
    try f.tmp.dir.writeFile(io, .{ .sub_path = "recordings/active", .data = "boot=old\ntake=/nowhere\nnext=3\n" });
    subject.resumeAtStartup(io);
    try std.testing.expect(!subject.active());
    try std.testing.expect(!f.exists("active"));
}

test "write failure stops and clears state" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    subject.toggle(io);
    subject.beginSegment(io, .launcher, 60, .logical);
    var take = try f.tmp.dir.openDir(io, "recordings/take-0001", .{ .iterate = true });
    defer take.close(io);
    try take.setPermissions(io, .fromMode(0o500));
    defer take.setPermissions(io, .fromMode(0o755)) catch {};

    const px = [_]u32{0xFF000000} ** 8;
    subject.writeFrame(io, &px, 4, 2, 4);
    try std.testing.expect(!subject.active());
    try std.testing.expect(!f.exists("active"));
}

test "take ends at the segment cap" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    subject.toggle(io);
    var i: u32 = 0;
    while (i < 256) : (i += 1) {
        subject.beginSegment(io, .launcher, @floatFromInt(30 + i), .logical);
    }
    try std.testing.expect(subject.active());
    subject.beginSegment(io, .launcher, 999, .logical);
    try std.testing.expect(!subject.active());
    try std.testing.expect(!f.exists("active"));
    try std.testing.expect(f.exists("take-0001/take.json"));
}
