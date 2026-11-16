//! Exercises savestate behavior and regression cases.

const subject = @import("savestate.zig");
const StateId = subject.StateId;
const builtin = subject.TestAccess.builtin;
const core_frame = subject.TestAccess.core_frame;
const fileSizeWithSeek = subject.TestAccess.fileSizeWithSeek;
const libretro = subject.TestAccess.libretro;
const load = subject.load;
const loadWithRestore = subject.loadWithRestore;
const parseStateFilename = subject.TestAccess.parseStateFilename;
const readFrameRecord = subject.readFrameRecord;
const restoreStatePath = subject.restoreStatePath;
const stateSizeLoadable = subject.TestAccess.stateSizeLoadable;
const saveAndDiscard = subject.saveAndDiscard;
const saveNewStateFromCore = subject.saveNewStateFromCore;
const savedFramePath = subject.savedFramePath;
const savedStatePath = subject.savedStatePath;
const std = @import("std");

test "saved state path formats a padded sequence ID" {
    var buf: [128]u8 = undefined;
    const path = savedStatePath(&buf, "/saves", 3) orelse return error.PathTooLong;
    try std.testing.expectEqualStrings("/saves/state_00000000000000000003.state", path);
}

test "saved frame path formats a padded sequence ID" {
    var buf: [128]u8 = undefined;
    const path = savedFramePath(&buf, "/saves", 3) orelse return error.PathTooLong;
    try std.testing.expectEqualStrings("/saves/state_00000000000000000003.screenshot.raw", path);
}

test "saved state paths reject sequence ID zero" {
    var state_buf: [128]u8 = undefined;
    var frame_buf: [128]u8 = undefined;
    try std.testing.expect(savedStatePath(&state_buf, "/saves", 0) == null);
    try std.testing.expect(savedFramePath(&frame_buf, "/saves", 0) == null);
}

test "state filename parser accepts a regular padded ID" {
    try std.testing.expectEqual(@as(?StateId, 42), parseStateFilename("state_00000000000000000042.state"));
}

test "state filename parser accepts the maximum u64 ID" {
    try std.testing.expectEqual(@as(?StateId, std.math.maxInt(StateId)), parseStateFilename("state_18446744073709551615.state"));
}

test "state filename parser rejects zero ID" {
    try std.testing.expect(parseStateFilename("state_00000000000000000000.state") == null);
}

test "state filename parser rejects non-numeric IDs" {
    try std.testing.expect(parseStateFilename("state_0000000000000000000X.state") == null);
}

test "state filename parser rejects wrong suffix" {
    try std.testing.expect(parseStateFilename("state_00000000000000000001.screenshot.raw") == null);
}

test "state filename parser rejects wrong prefix" {
    try std.testing.expect(parseStateFilename("other_00000000000000000001.state") == null);
}

test "state filename parser rejects IDs with fewer than twenty digits" {
    try std.testing.expect(parseStateFilename("state_1.state") == null);
}

test "state filename parser rejects IDs with more than twenty digits" {
    try std.testing.expect(parseStateFilename("state_000000000000000000001.state") == null);
}

test "state filename parser ignores legacy manual files" {
    try std.testing.expect(parseStateFilename("manual_01.state") == null);
}

fn testSeek(_: i32, result: *u64, whence: usize) usize {
    result.* = if (whence == 2) 10 else 0;
    return 0;
}

test "fileSize resets a state file position through a result pointer" {
    try std.testing.expectEqual(@as(?u64, 10), fileSizeWithSeek(0, testSeek));
}

fn zeroSerializeSize() usize {
    return 0;
}

fn unexpectedSerialize(_: [*]u8, _: usize) bool {
    @panic("retro_serialize must not run for zero-size state");
}

test "saveAndDiscard rejects cores with no serializable state" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var state_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const state_path = try std.fmt.bufPrintZ(&state_path_buf, "{s}/state.auto", .{root_buf[0..root_len]});
    const fns = libretro.CoreFns{
        .retro_serialize_size = zeroSerializeSize,
        .retro_serialize = unexpectedSerialize,
    };

    try std.testing.expect(!saveAndDiscard(&fns, std.testing.allocator, state_path));

    const state = std.Io.Dir.openFileAbsolute(std.testing.io, state_path, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (state) |file| {
        file.close(std.testing.io);
        return error.TestUnexpectedResult;
    }
}

fn testSerializeSize() usize {
    return 4;
}

fn testSerialize(data: [*]u8, size: usize) bool {
    if (size != 4) return false;
    @memcpy(data[0..4], &[_]u8{ 0x53, 0x54, 0x41, 0x54 });
    return true;
}

test "new save writes the unmodified native core-frame record" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var slot_dir_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const slot_dir = try std.fmt.bufPrintZ(&slot_dir_buf, "{s}/slots", .{root_buf[0..root_len]});

    const fns = libretro.CoreFns{
        .retro_serialize_size = testSerializeSize,
        .retro_serialize = testSerialize,
        .retro_unserialize = undefined,
        .retro_get_memory_data = undefined,
        .retro_get_memory_size = undefined,
    };
    const frame_pixels = [_]u8{ 0x34, 0x12, 0xcd, 0xab };
    const frame = core_frame.FrameView{
        .width = 2,
        .height = 1,
        .format = .rgb565,
        .pixels = &frame_pixels,
    };

    const save_result = saveNewStateFromCore(&fns, std.testing.allocator, slot_dir, frame);
    switch (save_result) {
        .saved => |id| try std.testing.expectEqual(@as(StateId, 1), id),
        .failed, .saved_without_preview => return error.TestUnexpectedResult,
    }

    var screenshot_path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const screenshot_path = savedFramePath(&screenshot_path_buf, slot_dir, 1) orelse return error.PathTooLong;
    var record = try readFrameRecord(std.testing.allocator, screenshot_path, 8, 8);
    defer record.deinit();
    try std.testing.expectEqual(@as(u32, 2), record.frame.width);
    try std.testing.expectEqual(@as(u32, 1), record.frame.height);
    try std.testing.expectEqual(core_frame.PixelFormat.rgb565, record.frame.format);
    try std.testing.expectEqualSlices(u8, &frame_pixels, record.frame.pixels);
}

test "loading a saved state makes the displaced state restorable" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const Fake = struct {
        var state: [4]u8 = .{ 'O', 'L', 'D', '!' };

        fn size() usize {
            return state.len;
        }

        fn save(data: [*]u8, len: usize) bool {
            if (len != state.len) return false;
            @memcpy(data[0..len], &state);
            return true;
        }

        fn loadState(data: [*]const u8, len: usize) bool {
            if (len != state.len) return false;
            @memcpy(&state, data[0..len]);
            return true;
        }
    };
    Fake.state = .{ 'O', 'L', 'D', '!' };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "saved.state", .data = "NEW!" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var dir_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const dir = try std.fmt.bufPrintZ(&dir_buf, "{s}", .{root_buf[0..root_len]});
    var saved_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const saved = try std.fmt.bufPrintZ(&saved_buf, "{s}/saved.state", .{dir});
    const fns = libretro.CoreFns{
        .retro_serialize_size = Fake.size,
        .retro_serialize = Fake.save,
        .retro_unserialize = Fake.loadState,
        .retro_get_memory_data = undefined,
        .retro_get_memory_size = undefined,
    };

    try std.testing.expect(loadWithRestore(&fns, std.testing.allocator, saved, dir, null));
    try std.testing.expectEqualStrings("NEW!", &Fake.state);
    var restore_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const restore = restoreStatePath(&restore_buf, dir) orelse return error.PathTooLong;
    try std.testing.expect(load(&fns, std.testing.allocator, restore));
    try std.testing.expectEqualStrings("OLD!", &Fake.state);
    try std.testing.expect(loadWithRestore(&fns, std.testing.allocator, saved, dir, null));
    try std.testing.expectEqualStrings("NEW!", &Fake.state);
    try std.testing.expect(loadWithRestore(&fns, std.testing.allocator, restore, dir, null));
    try std.testing.expectEqualStrings("OLD!", &Fake.state);
    try std.testing.expect(load(&fns, std.testing.allocator, restore));
    try std.testing.expectEqualStrings("NEW!", &Fake.state);
}

test "loading accepts an N64-sized state over 16 MiB" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const n64_state_len = 16_790_786;
    const Fake = struct {
        var loaded_len: usize = 0;

        fn loadState(_: [*]const u8, len: usize) bool {
            loaded_len = len;
            return true;
        }
    };
    Fake.loaded_len = 0;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = try std.testing.allocator.alloc(u8, n64_state_len);
    defer std.testing.allocator.free(data);
    @memset(data, 0x5a);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "n64.state", .data = data });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buf, "{s}/n64.state", .{root_buf[0..root_len]});
    const fns = libretro.CoreFns{
        .retro_serialize_size = undefined,
        .retro_serialize = undefined,
        .retro_unserialize = Fake.loadState,
        .retro_get_memory_data = undefined,
        .retro_get_memory_size = undefined,
    };

    try std.testing.expect(load(&fns, std.testing.allocator, path));
    try std.testing.expectEqual(@as(usize, n64_state_len), Fake.loaded_len);
}

test "state size check accepts N64 states and rejects empty or oversized files" {
    try std.testing.expect(stateSizeLoadable(16_790_786));
    try std.testing.expect(!stateSizeLoadable(0));
    try std.testing.expect(!stateSizeLoadable(64 * 1024 * 1024 + 1));
}

test "sparse states skip zero pages and round-trip exactly" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const Fake = struct {
        var state: [3 * 4096 + 100]u8 = undefined;
        var loaded: [3 * 4096 + 100]u8 = undefined;

        fn size() usize {
            return state.len;
        }

        fn save(data: [*]u8, len: usize) bool {
            @memcpy(data[0..len], &state);
            return true;
        }

        fn loadState(data: [*]const u8, len: usize) bool {
            if (len != loaded.len) return false;
            @memcpy(&loaded, data[0..len]);
            return true;
        }
    };
    @memset(&Fake.state, 0);
    Fake.state[10] = 1;
    Fake.state[Fake.state.len - 1] = 2;
    @memset(&Fake.loaded, 0xff);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const path = try std.fmt.bufPrintZ(&path_buf, "{s}/sparse.state", .{root_buf[0..root_len]});
    const fns = libretro.CoreFns{
        .retro_serialize_size = Fake.size,
        .retro_serialize = Fake.save,
        .retro_unserialize = Fake.loadState,
        .retro_get_memory_data = undefined,
        .retro_get_memory_size = undefined,
    };

    try std.testing.expect(saveAndDiscard(&fns, std.testing.allocator, path));
    const fd: i32 = @intCast(@as(isize, @bitCast(std.os.linux.open(path.ptr, .{ .ACCMODE = .RDONLY }, 0))));
    defer _ = std.os.linux.close(fd);
    const end: isize = @bitCast(std.os.linux.lseek(fd, 0, std.os.linux.SEEK.END));
    try std.testing.expectEqual(@as(isize, 16 + 1 + 4096 + 100), end);
    try std.testing.expect(load(&fns, std.testing.allocator, path));
    try std.testing.expectEqualSlices(u8, &Fake.state, &Fake.loaded);
}

test "savestate: preview sized for 1024x768 loads under 752x560 cap" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var slot_dir_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const slot_dir = try std.fmt.bufPrintZ(&slot_dir_buf, "{s}/slots", .{root_buf[0..root_len]});

    const fns = libretro.CoreFns{
        .retro_serialize_size = testSerializeSize,
        .retro_serialize = testSerialize,
        .retro_unserialize = undefined,
        .retro_get_memory_data = undefined,
        .retro_get_memory_size = undefined,
    };
    // Previews are native core frames; one as large as the Brick screen must load under
    // the Flip's cap (4x 752x560), and one from the Flip under the Brick's (4x 1024x768).
    const sizes = [_][2]u32{ .{ 1024, 768 }, .{ 752, 560 } };
    const caps = [_][2]u32{ .{ 752 * 4, 560 * 4 }, .{ 1024 * 4, 768 * 4 } };
    for (sizes, caps, 1..) |size, cap, id| {
        const pixels = try std.testing.allocator.alloc(u8, size[0] * size[1] * 2);
        defer std.testing.allocator.free(pixels);
        @memset(pixels, 0x5a);
        const frame = core_frame.FrameView{ .width = size[0], .height = size[1], .format = .rgb565, .pixels = pixels };
        switch (saveNewStateFromCore(&fns, std.testing.allocator, slot_dir, frame)) {
            .saved => {},
            .failed, .saved_without_preview => return error.TestUnexpectedResult,
        }
        var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
        const path = savedFramePath(&path_buf, slot_dir, @intCast(id)) orelse return error.PathTooLong;
        var record = try readFrameRecord(std.testing.allocator, path, cap[0], cap[1]);
        defer record.deinit();
        try std.testing.expectEqual(size[0], record.frame.width);
        try std.testing.expectEqual(size[1], record.frame.height);
    }
}
