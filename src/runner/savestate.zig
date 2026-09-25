//! Persists core states, SRAM, and save-state history.
const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const builtin = @import("builtin");
const libretro = if (builtin.is_test) @import("libretro") else @import("libretro.zig");
const argonrun_log = if (builtin.is_test) @import("log") else @import("log.zig");
const core_frame = @import("core_frame");

/// Exposes the active libretro callback shape to the in-runner Save States menu.
pub const CoreFns = libretro.CoreFns;

/// Identifies one committed manual state in the growable save history.
pub const StateId = u64;

/// Owns the newest-first IDs discovered in a game's state directory.
pub const SavedStates = struct {
    allocator: std.mem.Allocator,
    ids: []StateId,
    restore_exists: bool,

    pub fn deinit(self: *SavedStates) void {
        self.allocator.free(self.ids);
    }
};

/// Reports whether a state and its optional raw-frame preview were committed.
pub const SavedStateResult = union(enum) {
    failed,
    saved: StateId,
    saved_without_preview: StateId,
};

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
/// Defines the number of manual slots exposed by the runner menu.
pub const visible_manual_slot_count: u8 = 10;
/// Limits manual slots to ninety-nine.
pub const max_slots: u8 = 99;
/// Reserves the bitmap bit immediately after the manual slots for Restore.
pub const restore_slot_bit: u7 = @intCast(max_slots);

/// Reports the outcome of saving the live core into a manual slot.
pub const ManualSaveResult = enum {
    failed,
    saved,
    saved_without_preview,
};

/// Owns a complete frame-record buffer while exposing its validated borrowed pixels.
pub const FrameRecord = struct {
    allocator: std.mem.Allocator,
    bytes: []u8,
    frame: core_frame.FrameView,

    /// Releases the frame record that backs `frame.pixels`.
    pub fn deinit(self: *FrameRecord) void {
        self.allocator.free(self.bytes);
    }
};

fn pathWithName(buf: []u8, slot_dir: []const u8, name: []const u8) ?[:0]const u8 {
    const separator: []const u8 = if (slot_dir.len > 0 and slot_dir[slot_dir.len - 1] == '/') "" else "/";
    return std.fmt.bufPrintZ(buf, "{s}{s}{s}", .{ slot_dir, separator, name }) catch null;
}

/// Formats a committed save-state path for a sequence ID.
pub fn savedStatePath(buf: []u8, dir: []const u8, id: StateId) ?[:0]const u8 {
    if (id == 0) return null;
    var name_buf: [40]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "state_{d:0>20}.state", .{id}) catch return null;
    return pathWithName(buf, dir, name);
}

/// Formats a committed save-state raw-frame path for a sequence ID.
pub fn savedFramePath(buf: []u8, dir: []const u8, id: StateId) ?[:0]const u8 {
    if (id == 0) return null;
    var name_buf: [56]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "state_{d:0>20}.screenshot.raw", .{id}) catch return null;
    return pathWithName(buf, dir, name);
}

fn parseStateFilename(filename: []const u8) ?StateId {
    const prefix = "state_";
    const suffix = ".state";
    if (filename.len != prefix.len + 20 + suffix.len) return null;
    if (!std.mem.startsWith(u8, filename, prefix) or !std.mem.endsWith(u8, filename, suffix)) return null;

    const digits = filename[prefix.len .. filename.len - suffix.len];
    for (digits) |digit| {
        if (digit < '0' or digit > '9') return null;
    }
    const id = std.fmt.parseInt(StateId, digits, 10) catch return null;
    if (id == 0) return null;
    return id;
}

/// Formats a manual state path for slots 01 through 10.
pub fn manualStatePath(buf: []u8, slot_dir: []const u8, slot_num: u8) ?[:0]const u8 {
    if (slot_num == 0 or slot_num > visible_manual_slot_count) return null;
    var name_buf: [32]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "manual_{d:0>2}.state", .{slot_num}) catch return null;
    return pathWithName(buf, slot_dir, name);
}

/// Formats a manual native-frame path for slots 01 through 10.
pub fn manualScreenshotPath(buf: []u8, slot_dir: []const u8, slot_num: u8) ?[:0]const u8 {
    if (slot_num == 0 or slot_num > visible_manual_slot_count) return null;
    var name_buf: [48]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "manual_{d:0>2}.screenshot.raw", .{slot_num}) catch return null;
    return pathWithName(buf, slot_dir, name);
}

/// Formats the Restore state path.
pub fn restoreStatePath(buf: []u8, slot_dir: []const u8) ?[:0]const u8 {
    return pathWithName(buf, slot_dir, restore_state_filename);
}

/// Formats the Restore native-frame path.
pub fn restoreScreenshotPath(buf: []u8, slot_dir: []const u8) ?[:0]const u8 {
    return pathWithName(buf, slot_dir, restore_screenshot_filename);
}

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

fn writeBytesAtomically(path: [:0]const u8, bytes: []const u8) bool {
    var temp_buf: [1024]u8 = undefined;
    const temp_path = std.fmt.bufPrintZ(&temp_buf, "{s}.tmp", .{path}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);

    const fd_raw: isize = @bitCast(linux.open(temp_path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644));
    if (fd_raw < 0) return false;
    const fd: i32 = @intCast(fd_raw);
    const wrote = writeAll(fd, bytes);
    const sync_result: isize = if (wrote) @bitCast(linux.syscall1(.fsync, @intCast(fd))) else -1;
    _ = linux.close(fd);
    if (!wrote or sync_result < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);
        return false;
    }

    const rename_result: isize = @bitCast(linux.renameat(linux.AT.FDCWD, temp_path.ptr, linux.AT.FDCWD, path.ptr));
    if (rename_result < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);
        return false;
    }
    return true;
}

fn copyValidFrameRecord(allocator: std.mem.Allocator, source_fd: i32, destination: [:0]const u8) bool {
    const max_width: u32 = @as(u32, device.config.screen_width) * 4;
    const max_height: u32 = @as(u32, device.config.screen_height) * 4;
    const max_pixels = std.math.mul(usize, @as(usize, max_width), @as(usize, max_height)) catch return false;
    const max_payload = std.math.mul(usize, max_pixels, 4) catch return false;
    const max_record_size = std.math.add(usize, core_frame.header_size, max_payload) catch return false;
    const file_size_u64 = fileSize(source_fd) orelse return false;
    if (file_size_u64 < @as(u64, @intCast(core_frame.header_size)) or
        file_size_u64 > @as(u64, @intCast(max_record_size)) or
        file_size_u64 > @as(u64, std.math.maxInt(usize))) return false;
    const file_size: usize = @intCast(file_size_u64);

    const bytes = allocator.alloc(u8, file_size) catch return false;
    defer allocator.free(bytes);
    var total: usize = 0;
    while (total < file_size) {
        const n: isize = @bitCast(linux.pread(source_fd, bytes.ptr + total, file_size - total, @intCast(total)));
        if (n <= 0) return false;
        total += @intCast(n);
    }
    if (total != file_size) return false;
    _ = core_frame.decodeView(bytes, max_width, max_height) catch return false;
    return writeBytesAtomically(destination, bytes);
}

/// Reads and validates a bounded native frame record without making a second full-frame copy.
pub fn readFrameRecord(
    allocator: std.mem.Allocator,
    path: [:0]const u8,
    max_width: u32,
    max_height: u32,
) !FrameRecord {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return error.FrameRecordOpenFailed;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);

    const max_pixels = try std.math.mul(usize, @as(usize, max_width), @as(usize, max_height));
    const max_payload = try std.math.mul(usize, max_pixels, 4);
    const max_bytes = try std.math.add(usize, core_frame.header_size, max_payload);
    const file_size_u64 = fileSize(fd) orelse return error.FrameRecordStatFailed;
    if (file_size_u64 < @as(u64, @intCast(core_frame.header_size)) or
        file_size_u64 > @as(u64, @intCast(max_bytes)) or
        file_size_u64 > @as(u64, std.math.maxInt(usize))) return error.FrameRecordSizeInvalid;
    const file_size: usize = @intCast(file_size_u64);
    const bytes = try allocator.alloc(u8, file_size);
    errdefer allocator.free(bytes);

    var total: usize = 0;
    while (total < file_size) {
        const n: isize = @bitCast(linux.pread(fd, bytes.ptr + total, file_size - total, @intCast(total)));
        if (n <= 0) return error.FrameRecordReadFailed;
        total += @intCast(n);
    }
    if (total != file_size) return error.FrameRecordReadFailed;
    const frame = try core_frame.decodeView(bytes, max_width, max_height);
    return .{ .allocator = allocator, .bytes = bytes, .frame = frame };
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

/// Enumerates committed history IDs in descending numeric order.
/// A directory that cannot be opened yields an empty history.
pub fn enumerateSavedStates(allocator: std.mem.Allocator, dir_path: [:0]const u8) !SavedStates {
    var ids: std.ArrayList(StateId) = .empty;
    errdefer ids.deinit(allocator);

    const fd_raw = linux.open(dir_path.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        return .{
            .allocator = allocator,
            .ids = try allocator.dupe(StateId, &.{}),
            .restore_exists = false,
        };
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    var restore_exists = false;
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

            if (std.mem.eql(u8, name, restore_state_filename)) {
                restore_exists = true;
            } else if (parseStateFilename(name)) |id| {
                try ids.append(allocator, id);
            }
            offset += reclen;
        }
    }

    std.mem.sort(StateId, ids.items, {}, struct {
        fn lessThan(_: void, a: StateId, b: StateId) bool {
            return a > b;
        }
    }.lessThan);

    return .{
        .allocator = allocator,
        .ids = try ids.toOwnedSlice(allocator),
        .restore_exists = restore_exists,
    };
}

const PathPresence = enum { absent, present, inaccessible };

fn pathPresence(path: [:0]const u8) PathPresence {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw >= 0) {
        _ = linux.close(@intCast(fd_raw));
        return .present;
    }
    if (-fd_raw == @as(isize, @intFromEnum(linux.E.NOENT))) return .absent;
    return .inaccessible;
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
    const sync_result: isize = @bitCast(linux.syscall1(.fsync, @intCast(fd)));
    if (sync_result < 0) {
        argonrun_log.err("savestate: fsync failed");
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

/// Saves the paused live core and its retained native frame into one manual slot.
pub fn saveManualFromCore(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    slot_dir: [:0]const u8,
    slot_num: u8,
    frame: ?core_frame.FrameView,
) ManualSaveResult {
    if (slot_num == 0 or slot_num > visible_manual_slot_count) return .failed;
    _ = linux.mkdir(slot_dir.ptr, 0o755);

    var state_buf: [1024]u8 = undefined;
    var screenshot_buf: [1024]u8 = undefined;
    const state_path = manualStatePath(&state_buf, slot_dir, slot_num) orelse return .failed;
    const screenshot_path = manualScreenshotPath(&screenshot_buf, slot_dir, slot_num) orelse return .failed;
    var temp_state_buf: [1056]u8 = undefined;
    const temp_state_path = std.fmt.bufPrintZ(&temp_state_buf, "{s}.tmp", .{state_path}) catch return .failed;
    _ = linux.unlinkat(linux.AT.FDCWD, temp_state_path.ptr, 0);

    if (!saveAndDiscard(fns, allocator, temp_state_path)) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_state_path.ptr, 0);
        return .failed;
    }

    const rename_result: isize = @bitCast(linux.renameat(linux.AT.FDCWD, temp_state_path.ptr, linux.AT.FDCWD, state_path.ptr));
    if (rename_result < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_state_path.ptr, 0);
        return .failed;
    }

    const preview_saved = if (frame) |frame_view| blk: {
        const encoded = core_frame.encode(allocator, frame_view) catch break :blk false;
        defer allocator.free(encoded);
        break :blk writeBytesAtomically(screenshot_path, encoded);
    } else false;

    if (!preview_saved) {
        _ = linux.unlinkat(linux.AT.FDCWD, screenshot_path.ptr, 0);
        return .saved_without_preview;
    }
    return .saved;
}

/// Saves the paused live core as the next committed history entry.
pub fn saveNewStateFromCore(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    dir_path: [:0]const u8,
    frame: ?core_frame.FrameView,
) SavedStateResult {
    _ = linux.mkdir(dir_path.ptr, 0o755);

    var states = enumerateSavedStates(allocator, dir_path) catch return .failed;
    defer states.deinit();
    const id: StateId = if (states.ids.len == 0) 1 else std.math.add(StateId, states.ids[0], 1) catch return .failed;

    var state_buf: [1024]u8 = undefined;
    var frame_buf: [1024]u8 = undefined;
    const state_path = savedStatePath(&state_buf, dir_path, id) orelse return .failed;
    const frame_path = savedFramePath(&frame_buf, dir_path, id) orelse return .failed;
    if (pathPresence(state_path) != .absent or pathPresence(frame_path) != .absent) return .failed;

    var temp_state_buf: [1056]u8 = undefined;
    const temp_state_path = std.fmt.bufPrintZ(&temp_state_buf, "{s}.tmp", .{state_path}) catch return .failed;
    _ = linux.unlinkat(linux.AT.FDCWD, temp_state_path.ptr, 0);
    if (!saveAndDiscard(fns, allocator, temp_state_path)) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_state_path.ptr, 0);
        return .failed;
    }

    const rename_result: isize = @bitCast(linux.renameat(linux.AT.FDCWD, temp_state_path.ptr, linux.AT.FDCWD, state_path.ptr));
    if (rename_result < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_state_path.ptr, 0);
        return .failed;
    }

    const preview_saved = if (frame) |frame_view| blk: {
        const encoded = core_frame.encode(allocator, frame_view) catch break :blk false;
        defer allocator.free(encoded);
        break :blk writeBytesAtomically(frame_path, encoded);
    } else false;

    if (!preview_saved) {
        _ = linux.unlinkat(linux.AT.FDCWD, frame_path.ptr, 0);
        return .{ .saved_without_preview = id };
    }
    return .{ .saved = id };
}

/// Removes a committed state and its optional raw-frame preview.
pub fn deleteSavedState(dir_path: [:0]const u8, id: StateId) void {
    var state_buf: [1024]u8 = undefined;
    var frame_buf: [1024]u8 = undefined;
    const state_path = savedStatePath(&state_buf, dir_path, id) orelse return;
    const frame_path = savedFramePath(&frame_buf, dir_path, id) orelse return;
    _ = linux.unlinkat(linux.AT.FDCWD, state_path.ptr, 0);
    _ = linux.unlinkat(linux.AT.FDCWD, frame_path.ptr, 0);
}

fn copyFileAtomically(allocator: std.mem.Allocator, source_path: [:0]const u8, destination_path: [:0]const u8) bool {
    const source_fd_raw: isize = @bitCast(linux.open(source_path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (source_fd_raw < 0) return false;
    const source_fd: i32 = @intCast(source_fd_raw);
    defer _ = linux.close(source_fd);

    const file_size_u64 = fileSize(source_fd) orelse return false;
    if (file_size_u64 == 0 or file_size_u64 > @as(u64, std.math.maxInt(usize))) return false;
    const file_size: usize = @intCast(file_size_u64);
    const bytes = allocator.alloc(u8, file_size) catch return false;
    defer allocator.free(bytes);

    var total: usize = 0;
    while (total < file_size) {
        const n: isize = @bitCast(linux.pread(source_fd, bytes.ptr + total, file_size - total, @intCast(total)));
        if (n <= 0) return false;
        total += @intCast(n);
    }
    if (total != file_size) return false;
    return writeBytesAtomically(destination_path, bytes);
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

            const sync_result: isize = @bitCast(linux.syscall1(.fsync, @intCast(fd_dst)));
            return sync_result >= 0;
        }
    }.copy;

    const src_fd_raw: isize = @bitCast(linux.open(src_auto_path.ptr, .{ .ACCMODE = .RDONLY }, 0));
    if (src_fd_raw < 0) return false;
    const src_fd: i32 = @intCast(src_fd_raw);
    defer _ = linux.close(src_fd);

    var state_temp_buf: [1024]u8 = undefined;
    const state_temp = std.fmt.bufPrintZ(&state_temp_buf, "{s}.tmp", .{state_dest}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, state_temp.ptr, 0);
    const dst_fd_raw: isize = @bitCast(linux.open(state_temp.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
    if (dst_fd_raw < 0) return false;
    const dst_fd: i32 = @intCast(dst_fd_raw);
    const state_copied = copyFile(src_fd, dst_fd, allocator);
    _ = linux.close(dst_fd);
    if (!state_copied) {
        _ = linux.unlinkat(linux.AT.FDCWD, state_temp.ptr, 0);
        return false;
    }
    const state_rename: isize = @bitCast(linux.renameat(linux.AT.FDCWD, state_temp.ptr, linux.AT.FDCWD, state_dest.ptr));
    if (state_rename < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, state_temp.ptr, 0);
        return false;
    }

    const ss_src_raw: isize = @bitCast(linux.open(src_ss_path.ptr, .{ .ACCMODE = .RDONLY }, 0));
    if (ss_src_raw < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, ss_dest.ptr, 0);
        return true;
    }
    const ss_src: i32 = @intCast(ss_src_raw);
    defer _ = linux.close(ss_src);

    if (!copyValidFrameRecord(allocator, ss_src, ss_dest)) {
        _ = linux.unlinkat(linux.AT.FDCWD, ss_dest.ptr, 0);
    }
    return true;
}

/// Copies the current autosave and screenshot into Restore.
pub fn copyToRestoreSlot(
    allocator: std.mem.Allocator,
    src_auto_path: [:0]const u8,
    src_ss_path: [:0]const u8,
    slot_dir_path: [:0]const u8,
) bool {
    _ = linux.mkdir(slot_dir_path.ptr, 0o755);

    var state_buf: [512]u8 = undefined;
    var frame_buf: [512]u8 = undefined;
    const state_path = restoreStatePath(&state_buf, slot_dir_path) orelse return false;
    const frame_path = restoreScreenshotPath(&frame_buf, slot_dir_path) orelse return false;
    if (!copyFileAtomically(allocator, src_auto_path, state_path)) return false;

    const source_frame_fd_raw: isize = @bitCast(linux.open(src_ss_path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (source_frame_fd_raw < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, frame_path.ptr, 0);
        return true;
    }
    const source_frame_fd: i32 = @intCast(source_frame_fd_raw);
    defer _ = linux.close(source_frame_fd);

    if (!copyValidFrameRecord(allocator, source_frame_fd, frame_path)) {
        _ = linux.unlinkat(linux.AT.FDCWD, frame_path.ptr, 0);
    }
    return true;
}

/// Removes slot state and screenshot files.
pub fn deleteManualSlot(slot_dir_path: [:0]const u8, slot_num: u8) void {
    if (slot_num == 0 or slot_num > visible_manual_slot_count) return;
    var state_buf: [512]u8 = undefined;
    var ss_buf: [512]u8 = undefined;
    const state_path = manualStatePath(&state_buf, slot_dir_path, slot_num) orelse return;
    const ss_path = manualScreenshotPath(&ss_buf, slot_dir_path, slot_num) orelse return;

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
