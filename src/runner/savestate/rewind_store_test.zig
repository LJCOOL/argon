//! Exercises rewind state files: naming, listing, pruning and failed writes.

const subject = @import("rewind_store.zig");
const savestate = @import("savestate.zig");
const core_frame = @import("core_frame");
const builtin = @import("builtin");
const std = @import("std");

const testing = std.testing;
const alloc = testing.allocator;

/// A game's state folder in a temporary directory.
const Folder = struct {
    tmp: testing.TmpDir,
    buf: [std.fs.max_path_bytes + 1]u8 = undefined,
    len: usize = 0,

    fn init(self: *Folder) !void {
        self.* = .{ .tmp = testing.tmpDir(.{ .iterate = true }) };
        const len = try self.tmp.dir.realPath(testing.io, self.buf[0..std.fs.max_path_bytes]);
        self.buf[len] = 0;
        self.len = len;
    }
    fn deinit(self: *Folder) void {
        self.tmp.cleanup();
    }
    fn path(self: *const Folder) [:0]const u8 {
        return self.buf[0..self.len :0];
    }
    fn put(self: *Folder, name: []const u8, data: []const u8) !void {
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
    }
    fn has(self: *Folder, name: []const u8) bool {
        self.tmp.dir.access(testing.io, name, .{}) catch return false;
        return true;
    }
    fn count(self: *Folder) !usize {
        var n: usize = 0;
        var it = self.tmp.dir.iterate();
        while (try it.next(testing.io)) |_| n += 1;
        return n;
    }
};

test "rewind paths pad the play time to twenty digits" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("/s/rewind_00000000000000030000.state", subject.statePath(&buf, "/s", 30_000).?);
    try testing.expectEqualStrings("/s/rewind_00000000000000030000.state", subject.statePath(&buf, "/s/", 30_000).?);
    try testing.expectEqualStrings("/s/rewind_00000000000000030000.screenshot.raw", subject.framePath(&buf, "/s", 30_000).?);
}

test "rewind paths reject play time zero" {
    var buf: [128]u8 = undefined;
    try testing.expect(subject.statePath(&buf, "/s", 0) == null);
    try testing.expect(subject.framePath(&buf, "/s", 0) == null);
}

test "rewind and saved state names never match each other" {
    const parse = subject.TestAccess.parseStateName;
    try testing.expectEqual(@as(?u64, 42), parse("rewind_00000000000000000042.state"));
    try testing.expectEqual(@as(?u64, null), parse("rewind_00000000000000000000.state"));
    try testing.expectEqual(@as(?u64, null), parse("rewind_42.state"));
    try testing.expectEqual(@as(?u64, null), parse("rewind_+0000000000000000042.state"));
    try testing.expectEqual(@as(?u64, null), parse("rewind_00000000000000000042.state.pending"));
    try testing.expectEqual(@as(?u64, null), parse("state_00000000000000000042.state"));
    try testing.expectEqual(@as(?u64, null), savestate.TestAccess.parseStateFilename("rewind_00000000000000000042.state"));
}

test "the newest three states are listed oldest first" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var folder: Folder = undefined;
    try folder.init();
    defer folder.deinit();
    try testing.expectEqual(@as(usize, 0), subject.newest(folder.path()).slice().len);

    try folder.put("rewind_00000000000000090000.state", "S");
    try testing.expectEqualSlices(u64, &.{90_000}, subject.newest(folder.path()).slice());
    try folder.put("rewind_00000000000000030000.state", "S");
    try folder.put("rewind_00000000000000120000.state", "S");
    try folder.put("rewind_00000000000000060000.state", "S");
    try folder.put("state_00000000000000999999.state", "S");
    try folder.put("rewind_00000000000000150000.state.pending", "S");
    try testing.expectEqualSlices(u64, &.{ 60_000, 90_000, 120_000 }, subject.newest(folder.path()).slice());

    var saved = try savestate.enumerateSavedStates(alloc, folder.path());
    defer saved.deinit();
    try testing.expectEqualSlices(u64, &.{999_999}, saved.ids);
}

test "a missing folder lists nothing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    try testing.expectEqual(@as(usize, 0), subject.newest("/nonexistent/rewind").slice().len);
}

test "prune keeps the newest three complete and removes everything else of its own" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var folder: Folder = undefined;
    try folder.init();
    defer folder.deinit();
    const kept = [_][]const u8{
        "rewind_00000000000000060000.state",
        "rewind_00000000000000060000.screenshot.raw",
        "rewind_00000000000000060000.cheats",
        "rewind_00000000000000090000.state",
        "rewind_00000000000000120000.state",
        // Not rewind states: the player's files and the play time.
        "rewind.playtime",
        "restore.state",
        "state_00000000000000000001.state",
        "state_00000000000000000001.state.tmp",
        "rewind_notes.txt",
    };
    const removed = [_][]const u8{
        "rewind_00000000000000030000.state",
        "rewind_00000000000000030000.screenshot.raw",
        "rewind_00000000000000030000.cheats",
        "rewind_00000000000000150000.state.pending",
        "rewind_00000000000000150000.state.pending.tmp",
        "rewind_00000000000000150000.screenshot.raw",
        "rewind_00000000000000150000.cheats",
        "rewind_00000000000000060000.cheats.tmp",
    };
    for (kept ++ removed) |name| try folder.put(name, "S");

    subject.prune(alloc, folder.path());

    for (kept) |name| try testing.expect(folder.has(name));
    for (removed) |name| try testing.expect(!folder.has(name));
}

test "a written state is listed with its preview and cheats and loads back" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const Core = struct {
        var loaded: [6]u8 = undefined;
        fn load(data: [*]const u8, len: usize) bool {
            if (len != loaded.len) return false;
            @memcpy(&loaded, data[0..len]);
            return true;
        }
    };
    var folder: Folder = undefined;
    try folder.init();
    defer folder.deinit();
    const pixels = [_]u8{ 1, 2, 3, 4 };
    const frame = try core_frame.encode(alloc, .{ .width = 2, .height = 1, .format = .rgb565, .pixels = &pixels });
    defer alloc.free(frame);

    try testing.expect(subject.write(alloc, folder.path(), 30_000, "STATE!", frame, "A\n"));

    try testing.expectEqualSlices(u64, &.{30_000}, subject.newest(folder.path()).slice());
    // State, preview and sidecar only: no staged or temporary files stay behind.
    try testing.expectEqual(@as(usize, 3), try folder.count());
    var buf: [std.fs.max_path_bytes + 64]u8 = undefined;
    const fns = savestate.CoreFns{ .retro_unserialize = Core.load };
    try testing.expect(savestate.load(&fns, alloc, subject.statePath(&buf, folder.path(), 30_000).?));
    try testing.expectEqualStrings("STATE!", &Core.loaded);
    var record = try savestate.readFrameRecord(alloc, subject.framePath(&buf, folder.path(), 30_000).?, 8, 8);
    defer record.deinit();
    try testing.expectEqualSlices(u8, &pixels, record.frame.pixels);
    const cheats = try folder.tmp.dir.readFileAlloc(testing.io, "rewind_00000000000000030000.cheats", alloc, .limited(64));
    defer alloc.free(cheats);
    try testing.expectEqualStrings("A\n", cheats);
}

test "the first write creates the game's folder" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var folder: Folder = undefined;
    try folder.init();
    defer folder.deinit();
    var buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const dir = try std.fmt.bufPrintZ(&buf, "{s}/game/", .{folder.path()});
    try testing.expect(subject.write(alloc, dir, 30_000, "STATE!", null, null));
    try testing.expectEqualSlices(u64, &.{30_000}, subject.newest(dir).slice());
}

test "a failed write keeps the older three and lists nothing new" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var folder: Folder = undefined;
    try folder.init();
    defer folder.deinit();
    for ([_]u64{ 30_000, 60_000, 90_000 }) |id| {
        try testing.expect(subject.write(alloc, folder.path(), id, "STATE!", "frame", null));
    }
    // A folder in the staged file's place makes the state write fail, as a full card would.
    try folder.tmp.dir.createDirPath(testing.io, "rewind_00000000000000120000.state.pending.tmp/x");

    try testing.expect(!subject.write(alloc, folder.path(), 120_000, "STATE!", "frame", "A\n"));

    try testing.expectEqualSlices(u64, &.{ 30_000, 60_000, 90_000 }, subject.newest(folder.path()).slice());
    try testing.expect(!folder.has("rewind_00000000000000120000.screenshot.raw"));
    try testing.expect(!folder.has("rewind_00000000000000120000.cheats"));
    try testing.expect(!folder.has("rewind_00000000000000120000.state.pending"));
    for ([_][]const u8{ "030000", "060000", "090000" }) |tail| {
        var name: [64]u8 = undefined;
        try testing.expect(folder.has(try std.fmt.bufPrint(&name, "rewind_00000000000000{s}.state", .{tail})));
        try testing.expect(folder.has(try std.fmt.bufPrint(&name, "rewind_00000000000000{s}.screenshot.raw", .{tail})));
    }
}

test "play time survives a round trip and garbage loads as nothing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var folder: Folder = undefined;
    try folder.init();
    defer folder.deinit();
    try testing.expectEqual(@as(?u64, null), subject.loadPlayMs(folder.path()));
    try testing.expect(subject.savePlayMs(folder.path(), 123_456));
    try testing.expectEqual(@as(?u64, 123_456), subject.loadPlayMs(folder.path()));
    for ([_][]const u8{ "", "12", "garbage", "0000000000000012345x", "+0000000000000012345", "99999999999999999999", "000000000000001234560" }) |bad| {
        try folder.put("rewind.playtime", bad);
        try testing.expectEqual(@as(?u64, null), subject.loadPlayMs(folder.path()));
    }
}
