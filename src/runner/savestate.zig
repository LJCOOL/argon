//! Persists core states, SRAM, and slots.
const std = @import("std");
const linux = std.os.linux;
const builtin = @import("builtin");
const libretro = if (builtin.is_test) @import("libretro") else @import("libretro.zig");
const argonrun_log = if (builtin.is_test) @import("log") else @import("log.zig");

/// Prefixes manual state filenames.
pub const manual_slot_prefix: []const u8 = "manual_";
/// Suffixes manual state filenames.
pub const manual_state_suffix: []const u8 = ".state";
/// Suffixes manual screenshot filenames.
pub const manual_screenshot_suffix: []const u8 = ".screenshot.raw";
/// Formats manual state filenames.
pub const manual_slot_fmt: []const u8 = "manual_{d:0>2}.state";
/// Formats manual screenshot filenames.
pub const manual_ss_fmt: []const u8 = "manual_{d:0>2}.screenshot.raw";
/// Names the automatically maintained restore state.
pub const restore_state_filename: []const u8 = "restore.state";
/// Names the automatically maintained restore screenshot.
pub const restore_screenshot_filename: []const u8 = "restore.screenshot.raw";
/// Limits manual slots to ninety-nine.
pub const max_slots: u8 = 99;
/// Reserves the bitmap bit immediately after the manual slots for Restore.
pub const restore_slot_bit: u7 = @intCast(max_slots);

/// Parses valid one-based manual slot names.
pub fn parseSlotFilename(filename: []const u8) ?u8 {
    if (!std.mem.startsWith(u8, filename, manual_slot_prefix)) return null;
    const suffix_start = filename.len - manual_state_suffix.len;
    if (suffix_start <= manual_slot_prefix.len) return null;
    if (!std.mem.eql(u8, filename[suffix_start..], manual_state_suffix)) return null;
    const num_str = filename[manual_slot_prefix.len..suffix_start];
    const slot_num = std.fmt.parseInt(u8, num_str, 10) catch return null;
    if (slot_num < 1 or slot_num > max_slots) return null;
    return slot_num;
}

fn writeAll(fd: i32, buf: []const u8) bool {
    var written: usize = 0;
    while (written < buf.len) {
        const n: isize = @bitCast(linux.write(fd, buf.ptr + written, buf.len - written));
        if (n <= 0) return false;
        written += @intCast(n);
    }
    return true;
}

fn fileSizeWithSeek(fd: i32, seek: anytype) ?u64 {
    var size: u64 = 0;
    const end_raw = seek(fd, &size, 2);
    const end: isize = @bitCast(end_raw);
    if (end < 0) return null;

    var reset_position: u64 = 0;
    const reset_raw = seek(fd, &reset_position, 0);
    const reset: isize = @bitCast(reset_raw);
    if (reset < 0) return null;
    return size;
}

fn fileSize(fd: i32) ?u64 {
    if (comptime @bitSizeOf(usize) == 32) {
        const Seek = struct {
            fn call(seek_fd: i32, result: *u64, whence: usize) usize {
                return linux.llseek(seek_fd, 0, result, whence);
            }
        };
        return fileSizeWithSeek(fd, Seek.call);
    }

    const Seek = struct {
        fn call(seek_fd: i32, result: *u64, whence: usize) usize {
            const raw = linux.lseek(seek_fd, 0, whence);
            const status: isize = @bitCast(raw);
            if (status >= 0) result.* = @intCast(status);
            return raw;
        }
    };
    return fileSizeWithSeek(fd, Seek.call);
}

/// Serializes state and optionally writes.
pub fn saveAndDiscard(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    path_opt: ?[:0]const u8,
) bool {
    const state_size = fns.retro_serialize_size();
    var size_msg_buf: [64]u8 = undefined;
    argonrun_log.info(std.fmt.bufPrint(&size_msg_buf, "savestate: retro_serialize_size returned {d}", .{state_size}) catch "savestate: retro_serialize_size returned (fmt err)");
    if (state_size == 0) return false;

    const buf = allocator.alloc(u8, state_size) catch {
        argonrun_log.err("savestate: alloc failed");
        return false;
    };
    defer allocator.free(buf);

    const ok = fns.retro_serialize(buf.ptr, state_size);
    argonrun_log.info(if (ok) "savestate: retro_serialize returned true" else "savestate: retro_serialize returned false");
    if (!ok) return false;

    const path = path_opt orelse return true;

    argonrun_log.info(std.fmt.bufPrint(&size_msg_buf, "savestate: opening {s}", .{path}) catch "savestate: opening (fmt err)");
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
    if (fd_raw < 0) {
        argonrun_log.err("savestate: open failed");
        return false;
    }
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    if (!writeAll(fd, buf)) {
        argonrun_log.err("savestate: writeAll failed");
        return false;
    }
    argonrun_log.info(std.fmt.bufPrint(&size_msg_buf, "savestate: wrote {d} bytes OK", .{state_size}) catch "savestate: wrote bytes OK (fmt err)");
    return true;
}

/// Loads bounded state data into core.
pub fn load(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    path: [:0]const u8,
) bool {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY }, 0));
    if (fd_raw < 0) return false;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);

    const file_size_u64 = fileSize(fd) orelse return false;
    if (file_size_u64 == 0 or file_size_u64 > 16 * 1024 * 1024) return false;
    const file_size: usize = @intCast(file_size_u64);
    if (file_size == 0 or file_size > 16 * 1024 * 1024) return false;

    const buf = allocator.alloc(u8, file_size) catch return false;
    defer allocator.free(buf);

    var total: usize = 0;
    while (total < file_size) {
        const n: isize = @bitCast(linux.pread(fd, buf.ptr + total, file_size - total, @intCast(total)));
        if (n <= 0) return false;
        total += @intCast(n);
    }
    if (total != file_size) return false;

    if (total >= 6 and buf[0] == 'f' and buf[1] == '8') {
        const lua_size = @as(u32, buf[2]) | (@as(u32, buf[3]) << 8) | (@as(u32, buf[4]) << 16) | (@as(u32, buf[5]) << 24);
        if (lua_size == 0) {
            argonrun_log.info("savestate: lua state size is 0, skipping load (game will start fresh)");
            return false;
        }
    }

    var load_msg_buf: [64]u8 = undefined;
    argonrun_log.info(std.fmt.bufPrint(&load_msg_buf, "savestate: load read {d} bytes, calling retro_unserialize", .{total}) catch "savestate: load read bytes");
    const result = fns.retro_unserialize(buf.ptr, total);
    argonrun_log.info(if (result) "savestate: retro_unserialize returned true" else "savestate: retro_unserialize returned false");
    return result;
}

/// Loads available SRAM bytes into memory.
pub fn loadSram(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    path_opt: ?[:0]const u8,
) void {
    const path = path_opt orelse return;

    const RETRO_MEMORY_SAVE_RAM: c_uint = 0;
    const sram_ptr = fns.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM) orelse return;
    const sram_size = fns.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
    if (sram_size == 0) return;

    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY }, 0));
    if (fd_raw < 0) return;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);

    const file_size_u64 = fileSize(fd) orelse return;
    if (file_size_u64 == 0) return;

    const read_size: usize = @intCast(@min(file_size_u64, sram_size));
    const buf = allocator.alloc(u8, read_size) catch return;
    defer allocator.free(buf);

    var total: usize = 0;
    while (total < read_size) {
        const n: isize = @bitCast(linux.pread(fd, buf.ptr + total, read_size - total, @intCast(total)));
        if (n <= 0) return;
        total += @intCast(n);
    }

    const sram_slice: []u8 = @as([*]u8, @ptrCast(sram_ptr))[0..sram_size];
    @memcpy(sram_slice[0..total], buf[0..total]);
}

/// Writes SRAM bytes to storage.
pub fn writeSram(
    fns: *const libretro.CoreFns,
    path_opt: ?[:0]const u8,
) void {
    const RETRO_MEMORY_SAVE_RAM: c_uint = 0;
    const sram_ptr = fns.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM) orelse return;
    const sram_size = fns.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
    if (sram_size == 0) return;

    const path = path_opt orelse return;

    const sram_slice: []const u8 = @as([*]const u8, @ptrCast(sram_ptr))[0..sram_size];

    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
    if (fd_raw < 0) return;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    _ = writeAll(fd, sram_slice);

    _ = linux.syscall1(.fsync, @intCast(fd));
}

/// Scans and returns manual-slot and Restore occupancy bits.
pub fn enumerateManualSlots(slot_dir_path: [:0]const u8) u128 {
    const fd_raw = linux.open(slot_dir_path.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return 0;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    var bitmap: u128 = 0;
    var dirent_buf: [2048]u8 align(8) = undefined;
    while (true) {
        const ret = linux.syscall3(.getdents64, @intCast(fd), @intFromPtr(&dirent_buf), dirent_buf.len);
        const ret_i: isize = @bitCast(ret);
        if (ret_i <= 0) break;
        var offset: usize = 0;
        const valid_bytes = @as(usize, @intCast(ret_i));
        while (offset < valid_bytes) {
            if (offset + 20 > valid_bytes) break;
            const reclen = std.mem.readInt(u16, dirent_buf[offset + 16 ..][0..2], .little);
            if (reclen < 20 or offset + reclen > valid_bytes) break;
            const name_start = offset + 19;
            const name_slice = dirent_buf[name_start .. offset + reclen];
            const name_end = std.mem.indexOfScalar(u8, name_slice, 0) orelse name_slice.len;
            const name = name_slice[0..name_end];

            if (parseSlotFilename(name)) |slot_num| {
                if (slot_num >= 1 and slot_num <= 128) {
                    const bit_idx: u7 = @intCast(slot_num - 1);
                    bitmap |= @as(u128, 1) << @intCast(bit_idx);
                }
            } else if (std.mem.eql(u8, name, restore_state_filename)) {
                bitmap |= @as(u128, 1) << restore_slot_bit;
            }
            offset += reclen;
        }
    }
    return bitmap;
}

/// Copies state and screenshot into slot.
pub fn copyToManualSlot(
    allocator: std.mem.Allocator,
    src_auto_path: [:0]const u8,
    src_ss_path: [:0]const u8,
    slot_dir_path: [:0]const u8,
    slot_num: u8,
) bool {
    _ = linux.mkdir(slot_dir_path.ptr, 0o755);

    var state_buf: [512]u8 = undefined;
    var ss_buf: [512]u8 = undefined;
    const state_dest = if (slot_num == 0)
        std.fmt.bufPrintZ(&state_buf, "{s}{s}", .{ slot_dir_path, restore_state_filename }) catch return false
    else
        std.fmt.bufPrintZ(&state_buf, "{s}manual_{d:0>2}.state", .{ slot_dir_path, slot_num }) catch return false;
    const ss_dest = if (slot_num == 0)
        std.fmt.bufPrintZ(&ss_buf, "{s}{s}", .{ slot_dir_path, restore_screenshot_filename }) catch return false
    else
        std.fmt.bufPrintZ(&ss_buf, "{s}manual_{d:0>2}.screenshot.raw", .{ slot_dir_path, slot_num }) catch return false;

    const copyFile = struct {
        fn copy(fd_src: i32, fd_dst: i32, copy_alloc: std.mem.Allocator) bool {
            const file_size_u64 = fileSize(fd_src) orelse return false;
            if (file_size_u64 == 0) return false;
            const file_size: usize = @intCast(file_size_u64);

            var arena = std.heap.ArenaAllocator.init(copy_alloc);
            defer arena.deinit();
            const buf = arena.allocator().alloc(u8, file_size) catch return false;

            var total: usize = 0;
            while (total < file_size) {
                const n: isize = @bitCast(linux.pread(fd_src, buf.ptr + total, file_size - total, @intCast(total)));
                if (n <= 0) return false;
                total += @intCast(n);
            }
            if (total != file_size) return false;

            if (!writeAll(fd_dst, buf)) return false;

            _ = linux.syscall1(.fsync, @intCast(fd_dst));
            return true;
        }
    }.copy;

    const src_fd_raw: isize = @bitCast(linux.open(src_auto_path.ptr, .{ .ACCMODE = .RDONLY }, 0));
    if (src_fd_raw < 0) return false;
    const src_fd: i32 = @intCast(src_fd_raw);
    defer _ = linux.close(src_fd);

    const dst_fd_raw: isize = @bitCast(linux.open(state_dest.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
    if (dst_fd_raw < 0) return false;
    const dst_fd: i32 = @intCast(dst_fd_raw);
    defer _ = linux.close(dst_fd);

    if (!copyFile(src_fd, dst_fd, allocator)) return false;

    const ss_src_raw: isize = @bitCast(linux.open(src_ss_path.ptr, .{ .ACCMODE = .RDONLY }, 0));
    if (ss_src_raw < 0) return true;
    const ss_src: i32 = @intCast(ss_src_raw);
    defer _ = linux.close(ss_src);

    const ss_dst_raw: isize = @bitCast(linux.open(ss_dest.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
    if (ss_dst_raw < 0) return true;
    const ss_dst: i32 = @intCast(ss_dst_raw);
    defer _ = linux.close(ss_dst);

    _ = copyFile(ss_src, ss_dst, allocator);
    return true;
}

/// Copies the current autosave and screenshot into Restore.
pub fn copyToRestoreSlot(
    allocator: std.mem.Allocator,
    src_auto_path: [:0]const u8,
    src_ss_path: [:0]const u8,
    slot_dir_path: [:0]const u8,
) bool {
    return copyToManualSlot(allocator, src_auto_path, src_ss_path, slot_dir_path, 0);
}

/// Removes slot state and screenshot files.
pub fn deleteManualSlot(slot_dir_path: [:0]const u8, slot_num: u8) void {
    var state_buf: [512]u8 = undefined;
    var ss_buf: [512]u8 = undefined;
    const state_path = std.fmt.bufPrintZ(&state_buf, "{s}manual_{d:0>2}.state", .{ slot_dir_path, slot_num }) catch return;
    const ss_path = std.fmt.bufPrintZ(&ss_buf, "{s}manual_{d:0>2}.screenshot.raw", .{ slot_dir_path, slot_num }) catch return;

    _ = linux.unlinkat(linux.AT.FDCWD, state_path, 0);
    _ = linux.unlinkat(linux.AT.FDCWD, ss_path, 0);
}

test "manual_slot_prefix constant" {
    try std.testing.expectEqualStrings("manual_", manual_slot_prefix);
}

test "manual_state_suffix and manual_screenshot_suffix constants" {
    try std.testing.expectEqualStrings(".state", manual_state_suffix);
    try std.testing.expectEqualStrings(".screenshot.raw", manual_screenshot_suffix);
}

test "max_slots constant" {
    try std.testing.expectEqual(@as(u8, 99), max_slots);
}

test "format strings compile" {
    try std.testing.expect(std.mem.startsWith(u8, manual_slot_fmt, "manual_"));
    try std.testing.expect(std.mem.indexOf(u8, manual_slot_fmt, "{d:0>2}") != null);
}

test "parseSlotFilename: valid 2-digit slot 03 returns 3" {
    const result = parseSlotFilename("manual_03.state");
    try std.testing.expect(result != null);
    try std.testing.expectEqual(@as(u8, 3), result.?);
}

test "parseSlotFilename: max valid slot 99" {
    const result = parseSlotFilename("manual_99.state");
    try std.testing.expect(result != null);
    try std.testing.expectEqual(@as(u8, 99), result.?);
}

test "parseSlotFilename: slot 00 returns null (1-indexed)" {
    try std.testing.expect(parseSlotFilename("manual_00.state") == null);
}

test "parseSlotFilename: slot 100 exceeds max_slots" {
    try std.testing.expect(parseSlotFilename("manual_100.state") == null);
}

test "parseSlotFilename: non-numeric slot returns null" {
    try std.testing.expect(parseSlotFilename("manual_XX.state") == null);
}

test "parseSlotFilename: wrong suffix returns null" {
    try std.testing.expect(parseSlotFilename("manual_01.screenshot.raw") == null);
}

test "parseSlotFilename: wrong prefix returns null" {
    try std.testing.expect(parseSlotFilename("auto.state") == null);
}

test "parseSlotFilename: non-padded returns slot (no 2-digit enforcement)" {
    const result = parseSlotFilename("manual_1.state");
    try std.testing.expect(result != null);
    try std.testing.expectEqual(@as(u8, 1), result.?);
}

fn testSeek(_: i32, result: *u64, whence: usize) usize {
    result.* = if (whence == 2) 10 else 0;
    return 0;
}

test "fileSize resets a state file position through a result pointer" {
    try std.testing.expectEqual(@as(?u64, 10), fileSizeWithSeek(0, testSeek));
}

fn zeroSerializeSize() u32 {
    return 0;
}

fn unexpectedSerialize(_: [*]u8, _: u32) bool {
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
