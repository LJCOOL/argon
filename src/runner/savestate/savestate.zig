//! Persists core states, SRAM, and save-state history.
const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const builtin = @import("builtin");
const libretro = @import("libretro");
const argonrun_log = if (builtin.is_test) @import("log") else @import("runner_log");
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

    /// Frees saved-state entries and their owned storage.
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

/// Names the automatically maintained restore state.
pub const restore_state_filename: []const u8 = "restore.state";
/// Names the automatically maintained restore screenshot.
pub const restore_screenshot_filename: []const u8 = "restore.screenshot.raw";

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

/// Joins a file name to a state directory that may end in a slash.
pub fn pathWithName(buf: []u8, slot_dir: []const u8, name: []const u8) ?[:0]const u8 {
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

/// Formats the Restore state path.
pub fn restoreStatePath(buf: []u8, slot_dir: []const u8) ?[:0]const u8 {
    return pathWithName(buf, slot_dir, restore_state_filename);
}

/// Formats the Restore native-frame path.
pub fn restoreScreenshotPath(buf: []u8, slot_dir: []const u8) ?[:0]const u8 {
    return pathWithName(buf, slot_dir, restore_screenshot_filename);
}

/// Maps `x.state` to its cheat sidecar `x.cheats`, otherwise appends `.cheats`.
pub fn sidecarPath(buf: []u8, state_path: []const u8) ?[:0]const u8 {
    const stem = if (std.mem.endsWith(u8, state_path, ".state")) state_path[0 .. state_path.len - ".state".len] else state_path;
    return std.fmt.bufPrintZ(buf, "{s}.cheats", .{stem}) catch null;
}

/// Unlinks `path`; true when it is gone afterwards (absent counts as gone).
fn unlinkGone(path: [:0]const u8) bool {
    const rc: isize = @bitCast(linux.unlinkat(linux.AT.FDCWD, path.ptr, 0));
    return rc >= 0 or -rc == @as(isize, @intFromEnum(linux.E.NOENT));
}

/// Commits a staged state at `state_path` with its cheat sidecar: removes the old
/// sidecar, writes `sidecar` (null leaves none), then renames the staged state.
/// On failure no new sidecar remains beside `state_path`; the caller removes `staged`.
pub fn commitWithSidecar(staged: [:0]const u8, state_path: [:0]const u8, sidecar: ?[]const u8) bool {
    var sidecar_buf: [1056]u8 = undefined;
    const sidecar_path = sidecarPath(&sidecar_buf, state_path) orelse return false;
    if (!unlinkGone(sidecar_path)) return false;
    if (sidecar) |bytes| {
        if (!writeBytesAtomically(sidecar_path, bytes)) {
            _ = linux.unlinkat(linux.AT.FDCWD, sidecar_path.ptr, 0);
            return false;
        }
    }
    const renamed: isize = @bitCast(linux.renameat(linux.AT.FDCWD, staged.ptr, linux.AT.FDCWD, state_path.ptr));
    if (renamed < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, sidecar_path.ptr, 0);
        return false;
    }
    return true;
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

/// Writes `bytes` to `path` through a synced temp file and rename.
pub fn writeBytesAtomically(path: [:0]const u8, bytes: []const u8) bool {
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
    return enumerateSavedStatesImpl(allocator, dir_path, false);
}

/// Enumerates committed history IDs and fails if the directory cannot be read completely.
fn enumerateSavedStatesComplete(allocator: std.mem.Allocator, dir_path: [:0]const u8) !SavedStates {
    return enumerateSavedStatesImpl(allocator, dir_path, true);
}

/// Passes every name in a directory to `visitor.visit`; fails if the directory cannot be read completely.
/// Names passed before a failure stay passed, and a name is only valid during its call.
pub fn scanDirectory(dir_path: [:0]const u8, visitor: anytype) !void {
    const fd_raw: isize = @bitCast(linux.open(dir_path.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return error.DirectoryOpenFailed;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);

    var dirent_buf: [2048]u8 align(8) = undefined;
    while (true) {
        const read: isize = @bitCast(linux.syscall3(.getdents64, @intCast(fd), @intFromPtr(&dirent_buf), dirent_buf.len));
        if (read == 0) return;
        if (read < 0) return error.DirectoryReadFailed;

        const valid_bytes: usize = @intCast(read);
        var offset: usize = 0;
        while (offset < valid_bytes) {
            if (offset + 20 > valid_bytes) return error.MalformedDirectoryEntry;
            const reclen = std.mem.readInt(u16, dirent_buf[offset + 16 ..][0..2], .little);
            if (reclen < 20 or offset + reclen > valid_bytes) return error.MalformedDirectoryEntry;
            const name_slice = dirent_buf[offset + 19 .. offset + reclen];
            const name_end = std.mem.indexOfScalar(u8, name_slice, 0) orelse return error.MalformedDirectoryEntry;
            try visitor.visit(name_slice[0..name_end]);
            offset += reclen;
        }
    }
}

fn enumerateSavedStatesImpl(allocator: std.mem.Allocator, dir_path: [:0]const u8, require_complete: bool) !SavedStates {
    var ids: std.ArrayList(StateId) = .empty;
    errdefer ids.deinit(allocator);

    var restore_buf: [1024]u8 = undefined;
    const restore_exists = if (restoreStatePath(&restore_buf, dir_path)) |restore_path|
        pathPresence(restore_path) == .present
    else
        false;

    const Collector = struct {
        allocator: std.mem.Allocator,
        ids: *std.ArrayList(StateId),

        /// Keeps the ID of a committed state's name.
        pub fn visit(self: @This(), name: []const u8) !void {
            if (parseStateFilename(name)) |id| try self.ids.append(self.allocator, id);
        }
    };
    scanDirectory(dir_path, Collector{ .allocator = allocator, .ids = &ids }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |scan_err| if (require_complete) return scan_err,
    };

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

    const buf = mapAnonymous(state_size) orelse {
        argonrun_log.err("savestate: alloc failed");
        return false;
    };
    defer _ = linux.munmap(buf.ptr, buf.len);

    const ok = fns.retro_serialize(buf.ptr, state_size);
    argonrun_log.info(if (ok) "savestate: retro_serialize returned true" else "savestate: retro_serialize returned false");
    if (!ok) return false;

    const path = path_opt orelse return true;
    if (!writeSparse(allocator, path, buf)) {
        argonrun_log.err("savestate: write failed");
        return false;
    }
    argonrun_log.info(std.fmt.bufPrint(&size_msg_buf, "savestate: wrote {d} bytes OK", .{state_size}) catch "savestate: wrote bytes OK (fmt err)");
    return true;
}

/// Serializes state to `path` with its cheat sidecar (null leaves none); a sidecar
/// failure fails the save and leaves the previous state in place.
pub fn saveWithSidecar(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    path: [:0]const u8,
    cheat_sidecar: ?[]const u8,
) bool {
    var staged_buf: [1056]u8 = undefined;
    const staged = std.fmt.bufPrintZ(&staged_buf, "{s}.pending", .{path}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, staged.ptr, 0);
    defer _ = linux.unlinkat(linux.AT.FDCWD, staged.ptr, 0);
    if (!saveAndDiscard(fns, allocator, staged)) return false;
    if (!commitWithSidecar(staged, path, cheat_sidecar)) {
        argonrun_log.err("savestate: cheat sidecar or commit failed");
        return false;
    }
    return true;
}

/// Sparse state files store a header, a nonzero-page bitmap, then only nonzero pages.
const sparse_magic = "ARGNSPS1";
const sparse_page: usize = 4096;
const sparse_header_len: usize = 16;

fn mmapFailed(raw: usize) bool {
    return raw >= (@as(usize, 0) -% 4095);
}

/// Untouched anonymous pages read as zero and cost no memory until written.
fn mapAnonymous(len: usize) ?[]align(std.heap.page_size_min) u8 {
    const raw = linux.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    if (mmapFailed(raw)) return null;
    const ptr: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(raw);
    return ptr[0..len];
}

fn pageCount(size: usize) usize {
    return (size + sparse_page - 1) / sparse_page;
}

fn pageIsZero(page: []const u8) bool {
    const words = page.len / @sizeOf(usize);
    const head: []align(1) const usize = std.mem.bytesAsSlice(usize, page[0 .. words * @sizeOf(usize)]);
    for (head) |w| if (w != 0) return false;
    for (page[words * @sizeOf(usize) ..]) |byte| if (byte != 0) return false;
    return true;
}

fn pageSlice(state: []const u8, index: usize) []const u8 {
    const start = index * sparse_page;
    return state[start..@min(start + sparse_page, state.len)];
}

fn bitSet(bitmap: []const u8, index: usize) bool {
    return bitmap[index / 8] & (@as(u8, 1) << @intCast(index % 8)) != 0;
}

/// Writes `state` to `path` in the sparse format through a synced temp file and rename.
pub fn writeSparse(allocator: std.mem.Allocator, path: [:0]const u8, state: []const u8) bool {
    const pages = pageCount(state.len);
    const head = allocator.alloc(u8, sparse_header_len + (pages + 7) / 8) catch return false;
    defer allocator.free(head);
    @memset(head, 0);
    @memcpy(head[0..8], sparse_magic);
    std.mem.writeInt(u64, head[8..16], state.len, .little);
    const bitmap = head[sparse_header_len..];
    for (0..pages) |i| {
        if (!pageIsZero(pageSlice(state, i))) bitmap[i / 8] |= @as(u8, 1) << @intCast(i % 8);
    }

    var temp_buf: [1024]u8 = undefined;
    const temp_path = std.fmt.bufPrintZ(&temp_buf, "{s}.tmp", .{path}) catch return false;
    const fd_raw: isize = @bitCast(linux.open(temp_path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644));
    if (fd_raw < 0) return false;
    const fd: i32 = @intCast(fd_raw);
    var wrote = writeAll(fd, head);
    // Coalesce runs of nonzero pages into single writes.
    var i: usize = 0;
    while (wrote and i < pages) {
        if (!bitSet(bitmap, i)) {
            i += 1;
            continue;
        }
        var end = i + 1;
        while (end < pages and bitSet(bitmap, end)) end += 1;
        wrote = writeAll(fd, state[i * sparse_page .. @min(end * sparse_page, state.len)]);
        i = end;
    }
    const synced = wrote and @as(isize, @bitCast(linux.syscall1(.fsync, @intCast(fd)))) >= 0;
    _ = linux.close(fd);
    if (!synced or @as(isize, @bitCast(linux.rename(temp_path.ptr, path.ptr))) < 0) {
        _ = linux.unlink(temp_path.ptr);
        return false;
    }
    return true;
}

fn preadAll(fd: i32, buf: []u8, offset: u64) bool {
    var total: usize = 0;
    while (total < buf.len) {
        const n: isize = @bitCast(linux.pread(fd, buf.ptr + total, buf.len - total, @intCast(offset + total)));
        if (n <= 0) return false;
        total += @intCast(n);
    }
    return true;
}

/// Expands a sparse state into zero-filled anonymous memory and loads it.
fn loadSparse(fns: *const libretro.CoreFns, allocator: std.mem.Allocator, fd: i32, file_size: u64, raw_size: u64) bool {
    if (!stateSizeLoadable(raw_size)) return false;
    const size: usize = @intCast(raw_size);
    const pages = pageCount(size);
    const bitmap = allocator.alloc(u8, (pages + 7) / 8) catch return false;
    defer allocator.free(bitmap);
    if (!preadAll(fd, bitmap, sparse_header_len)) return false;

    const state = mapAnonymous(size) orelse return false;
    defer _ = linux.munmap(state.ptr, state.len);
    var offset: u64 = sparse_header_len + bitmap.len;
    var i: usize = 0;
    while (i < pages) {
        if (!bitSet(bitmap, i)) {
            i += 1;
            continue;
        }
        var end = i + 1;
        while (end < pages and bitSet(bitmap, end)) end += 1;
        const run = state[i * sparse_page .. @min(end * sparse_page, size)];
        if (!preadAll(fd, run, offset)) return false;
        offset += run.len;
        i = end;
    }
    if (offset != file_size) return false;
    return unserializeState(fns, state);
}

/// Loads bounded state data into core.
/// Accepts non-empty states up to 64 MiB; N64 states run just over 16 MiB.
fn stateSizeLoadable(size: u64) bool {
    return size != 0 and size <= 64 * 1024 * 1024;
}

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
    if (!stateSizeLoadable(file_size_u64)) return false;
    var head: [sparse_header_len]u8 = undefined;
    if (file_size_u64 >= sparse_header_len and preadAll(fd, &head, 0) and std.mem.eql(u8, head[0..8], sparse_magic))
        return loadSparse(fns, allocator, fd, file_size_u64, std.mem.readInt(u64, head[8..16], .little));
    const file_size: usize = @intCast(file_size_u64);

    // A read-only private map reads the state from page cache without an anonymous copy.
    const raw = linux.mmap(null, file_size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    if (!mmapFailed(raw)) {
        const mapped: [*]const u8 = @ptrFromInt(raw);
        defer _ = linux.munmap(mapped, file_size);
        return unserializeState(fns, mapped[0..file_size]);
    }

    const buf = allocator.alloc(u8, file_size) catch return false;
    defer allocator.free(buf);

    var total: usize = 0;
    while (total < file_size) {
        const n: isize = @bitCast(linux.pread(fd, buf.ptr + total, file_size - total, @intCast(total)));
        if (n <= 0) return false;
        total += @intCast(n);
    }
    if (total != file_size) return false;
    return unserializeState(fns, buf);
}

fn unserializeState(fns: *const libretro.CoreFns, buf: []const u8) bool {
    const total = buf.len;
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

/// Loads a state and replaces Restore with the live core state it displaced.
pub fn loadWithRestore(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    path: [:0]const u8,
    slot_dir: [:0]const u8,
    frame: ?core_frame.FrameView,
    cheat_sidecar: ?[]const u8,
) bool {
    var restore_buf: [1024]u8 = undefined;
    var frame_buf: [1024]u8 = undefined;
    var staged_buf: [1056]u8 = undefined;
    const restore_path = restoreStatePath(&restore_buf, slot_dir) orelse return false;
    const frame_path = restoreScreenshotPath(&frame_buf, slot_dir) orelse return false;
    const staged_path = std.fmt.bufPrintZ(&staged_buf, "{s}.pending", .{restore_path}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, staged_path.ptr, 0);
    if (!saveAndDiscard(fns, allocator, staged_path)) {
        _ = linux.unlinkat(linux.AT.FDCWD, staged_path.ptr, 0);
        return false;
    }
    defer _ = linux.unlinkat(linux.AT.FDCWD, staged_path.ptr, 0);

    if (!load(fns, allocator, path)) {
        // A core can reject a damaged state after overwriting part of the game.
        _ = load(fns, allocator, staged_path);
        return false;
    }
    // `cheat_sidecar` is the set that was on before this load, so it belongs to Restore.
    if (!commitWithSidecar(staged_path, restore_path, cheat_sidecar)) {
        _ = load(fns, allocator, staged_path);
        return false;
    }
    writeRestorePreview(allocator, frame_path, frame);
    return true;
}

fn writeRestorePreview(allocator: std.mem.Allocator, frame_path: [:0]const u8, frame: ?core_frame.FrameView) void {
    const preview_saved = if (frame) |view| blk: {
        const encoded = core_frame.encode(allocator, view) catch break :blk false;
        defer allocator.free(encoded);
        break :blk writeBytesAtomically(frame_path, encoded);
    } else false;
    if (!preview_saved) _ = linux.unlinkat(linux.AT.FDCWD, frame_path.ptr, 0);
}

/// Serializes the live game into Restore (state, preview and cheat sidecar) without loading anything.
pub fn writeRestoreSlot(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    slot_dir: [:0]const u8,
    frame: ?core_frame.FrameView,
    cheat_sidecar: ?[]const u8,
) bool {
    _ = linux.mkdir(slot_dir.ptr, 0o755);
    var restore_buf: [1024]u8 = undefined;
    var frame_buf: [1024]u8 = undefined;
    var staged_buf: [1056]u8 = undefined;
    const restore_path = restoreStatePath(&restore_buf, slot_dir) orelse return false;
    const frame_path = restoreScreenshotPath(&frame_buf, slot_dir) orelse return false;
    const staged_path = std.fmt.bufPrintZ(&staged_buf, "{s}.pending", .{restore_path}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, staged_path.ptr, 0);
    defer _ = linux.unlinkat(linux.AT.FDCWD, staged_path.ptr, 0);
    if (!saveAndDiscard(fns, allocator, staged_path)) return false;
    if (!commitWithSidecar(staged_path, restore_path, cheat_sidecar)) return false;
    writeRestorePreview(allocator, frame_path, frame);
    return true;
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

/// Saves the paused live core as the next committed history entry.
pub fn saveNewStateFromCore(
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    dir_path: [:0]const u8,
    frame: ?core_frame.FrameView,
    cheat_sidecar: ?[]const u8,
) SavedStateResult {
    _ = linux.mkdir(dir_path.ptr, 0o755);

    const dir_fd_raw: isize = @bitCast(linux.open(dir_path.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0));
    if (dir_fd_raw < 0) return .failed;
    _ = linux.close(@intCast(dir_fd_raw));

    var states = enumerateSavedStatesComplete(allocator, dir_path) catch return .failed;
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

    if (!commitWithSidecar(temp_state_path, state_path, cheat_sidecar)) {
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
    var sidecar_buf: [1056]u8 = undefined;
    if (sidecarPath(&sidecar_buf, state_path)) |sidecar| _ = linux.unlinkat(linux.AT.FDCWD, sidecar.ptr, 0);
}

fn copyFileAtomically(allocator: std.mem.Allocator, source_path: [:0]const u8, destination_path: [:0]const u8, allow_empty: bool) bool {
    const source_fd_raw: isize = @bitCast(linux.open(source_path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (source_fd_raw < 0) return false;
    const source_fd: i32 = @intCast(source_fd_raw);
    defer _ = linux.close(source_fd);

    const file_size_u64 = fileSize(source_fd) orelse return false;
    if ((file_size_u64 == 0 and !allow_empty) or file_size_u64 > @as(u64, std.math.maxInt(usize))) return false;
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

/// Matches the cheat module's sidecar read limit.
const max_sidecar_bytes = 64 * 1024;

/// Reads a whole small file; null when absent, an error when unreadable or oversized.
fn readSmallFile(allocator: std.mem.Allocator, path: [:0]const u8) error{Unreadable}!?[]u8 {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw < 0) {
        if (-fd_raw == @as(isize, @intFromEnum(linux.E.NOENT))) return null;
        return error.Unreadable;
    }
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    const size_u64 = fileSize(fd) orelse return error.Unreadable;
    if (size_u64 > max_sidecar_bytes) return error.Unreadable;
    const size: usize = @intCast(size_u64);
    const bytes = allocator.alloc(u8, size) catch return error.Unreadable;
    errdefer allocator.free(bytes);
    if (size > 0 and !preadAll(fd, bytes, 0)) return error.Unreadable;
    return bytes;
}

/// Copies the current autosave, its cheat sidecar and screenshot into Restore.
pub fn copyToRestoreSlot(
    allocator: std.mem.Allocator,
    src_auto_path: [:0]const u8,
    src_ss_path: [:0]const u8,
    slot_dir_path: [:0]const u8,
) bool {
    _ = linux.mkdir(slot_dir_path.ptr, 0o755);

    var state_buf: [512]u8 = undefined;
    var frame_buf: [512]u8 = undefined;
    var staged_buf: [544]u8 = undefined;
    const state_path = restoreStatePath(&state_buf, slot_dir_path) orelse return false;
    const frame_path = restoreScreenshotPath(&frame_buf, slot_dir_path) orelse return false;
    const staged_path = std.fmt.bufPrintZ(&staged_buf, "{s}.pending", .{state_path}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, staged_path.ptr, 0);
    defer _ = linux.unlinkat(linux.AT.FDCWD, staged_path.ptr, 0);
    if (!copyFileAtomically(allocator, src_auto_path, staged_path, false)) return false;

    // The autosave's sidecar moves with it; none means Restore loads with all cheats off.
    var src_sidecar_buf: [1056]u8 = undefined;
    const src_sidecar_path = sidecarPath(&src_sidecar_buf, src_auto_path) orelse return false;
    const src_sidecar = readSmallFile(allocator, src_sidecar_path) catch return false;
    defer if (src_sidecar) |bytes| allocator.free(bytes);
    if (!commitWithSidecar(staged_path, state_path, src_sidecar)) return false;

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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const builtin = ModuleTestOwner.builtin;
    /// Provides the original declaration for regression tests.
    pub const core_frame = ModuleTestOwner.core_frame;
    /// Provides the original declaration for regression tests.
    pub const fileSizeWithSeek = ModuleTestOwner.fileSizeWithSeek;
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
    /// Provides the original declaration for regression tests.
    pub const parseStateFilename = ModuleTestOwner.parseStateFilename;
    /// Provides the original declaration for regression tests.
    pub const stateSizeLoadable = ModuleTestOwner.stateSizeLoadable;
} else struct {};
