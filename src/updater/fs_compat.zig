//! Provides legacy filesystem metadata and safe updater file operations.

const std = @import("std");

const ShimStat = extern struct {
    size: i64,
    mode: u32,
};

extern fn argon_fstatat(dir_fd: std.posix.fd_t, path: [*:0]const u8, follow_symlinks: c_int, result: *ShimStat) c_int;
extern fn argon_fstat(file_fd: std.posix.fd_t, result: *ShimStat) c_int;
extern fn argon_fsync(file_fd: std.posix.fd_t) c_int;

/// Contains the file kind, byte size, and permission bits returned by the shim.
pub const Stat = struct {
    /// Identifies the filesystem object kind.
    kind: std.Io.File.Kind,
    /// Stores the regular file size in bytes.
    size: u64,
    /// Stores portable permission bits.
    permissions: std.Io.File.Permissions,
};

/// Stats a directory-relative path, optionally following its final symlink.
pub fn statAt(dir: std.Io.Dir, path: []const u8, follow_symlinks: bool) !Stat {
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_z = try pathZ(&path_buffer, path);
    var shim_stat: ShimStat = undefined;
    const result = argon_fstatat(dir.handle, path_z, @intFromBool(follow_symlinks), &shim_stat);
    if (result != 0) return mapErrno(result);
    return convertStat(shim_stat);
}

/// Stats an open file descriptor without following any path.
pub fn statFile(file: std.Io.File) !Stat {
    var shim_stat: ShimStat = undefined;
    const result = argon_fstat(file.handle, &shim_stat);
    if (result != 0) return mapErrno(result);
    return convertStat(shim_stat);
}

/// Runs `fsync` on an open directory and returns its raw errno, or zero on success.
pub fn syncDirectoryErrno(directory: std.Io.Dir) c_int {
    return argon_fsync(directory.handle);
}

/// Maps a raw `fsync` errno to the updater's durable-write error policy.
pub fn syncError(errno: c_int) ?anyerror {
    return switch (errno) {
        0, @intFromEnum(std.posix.E.NOSYS) => null,
        @intFromEnum(std.posix.E.IO) => error.InputOutput,
        @intFromEnum(std.posix.E.NOSPC) => error.NoSpaceLeft,
        @intFromEnum(std.posix.E.DQUOT) => error.DiskQuota,
        @intFromEnum(std.posix.E.ACCES), @intFromEnum(std.posix.E.PERM) => error.AccessDenied,
        else => error.Unexpected,
    };
}

/// Runs `fsync` on an open regular file using the updater compatibility shim.
pub fn syncFile(file: std.Io.File) !void {
    if (syncError(argon_fsync(file.handle))) |err| return err;
}

/// Inspects every component, rejecting symlinks and non-directory intermediates.
pub fn pathKind(io: std.Io, dir: std.Io.Dir, path: []const u8) !?std.Io.File.Kind {
    _ = io;
    try validateRelativePath(path);
    var start: usize = 0;
    while (true) {
        var end = start;
        while (end < path.len and path[end] != '/') : (end += 1) {}
        if (end == start) return error.BadPathName;
        const item = statAt(dir, path[0..end], false) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        if (item.kind == .sym_link) return error.UnsafePath;
        if (end == path.len) return item.kind;
        if (item.kind != .directory) return error.NotDir;
        start = end + 1;
    }
}

/// Creates missing directory components while rejecting unsafe existing paths.
pub fn createDirPath(io: std.Io, dir: std.Io.Dir, path: []const u8) !void {
    try validateRelativePath(path);
    var start: usize = 0;
    while (true) {
        var end = start;
        while (end < path.len and path[end] != '/') : (end += 1) {}
        if (end == start) return error.BadPathName;
        const component = path[0..end];
        if (try pathKind(io, dir, component)) |kind| {
            if (kind != .directory) return error.NotDir;
        } else {
            dir.createDir(io, component, .default_dir) catch |err| switch (err) {
                error.PathAlreadyExists => {
                    if ((try pathKind(io, dir, component)) != .directory) return error.NotDir;
                },
                else => return err,
            };
        }
        if (end == path.len) return;
        start = end + 1;
    }
}

/// Streams a source file into an atomic destination and preserves source permissions.
pub fn copyFile(
    io: std.Io,
    source_dir: std.Io.Dir,
    source_path: []const u8,
    destination_dir: std.Io.Dir,
    destination_path: []const u8,
) !void {
    if (std.fs.path.dirname(destination_path)) |parent| try createDirPath(io, destination_dir, parent);

    var source = try source_dir.openFile(io, source_path, .{ .allow_directory = true });
    defer source.close(io);
    const source_stat = try statFile(source);
    if (source_stat.kind != .file) return error.IsDir;

    var atomic = try destination_dir.createFileAtomic(io, destination_path, .{
        .permissions = source_stat.permissions,
        .replace = true,
    });
    defer atomic.deinit(io);
    try atomic.file.setPermissions(io, source_stat.permissions);

    var buffer: [1024]u8 = undefined;
    var writer = atomic.file.writer(io, &buffer);
    var reader = std.Io.File.Reader.initSize(source, io, &.{}, source_stat.size);
    _ = writer.interface.sendFileAll(&reader, .unlimited) catch |err| switch (err) {
        error.ReadFailed => return reader.err.?,
        error.WriteFailed => return writer.err.?,
    };
    try writer.flush();
    try atomic.replace(io);
}

fn pathZ(buffer: []u8, path: []const u8) ![*:0]const u8 {
    if (path.len >= buffer.len) return error.NameTooLong;
    @memcpy(buffer[0..path.len], path);
    buffer[path.len] = 0;
    return @ptrCast(buffer.ptr);
}

fn validateRelativePath(path: []const u8) !void {
    if (path.len == 0 or path[0] == '/') return error.BadPathName;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| {
        if (component.len == 0 or std.mem.eql(u8, component, ".") or std.mem.eql(u8, component, "..")) {
            return error.BadPathName;
        }
    }
}

fn convertStat(stat: ShimStat) !Stat {
    if (stat.size < 0) return error.Unexpected;
    const file_type = stat.mode & 0o170000;
    const kind: std.Io.File.Kind = switch (file_type) {
        0o0100000 => .file,
        0o0040000 => .directory,
        0o0120000 => .sym_link,
        0o0020000 => .character_device,
        0o0060000 => .block_device,
        0o0010000 => .named_pipe,
        0o0140000 => .unix_domain_socket,
        else => .unknown,
    };
    return .{
        .kind = kind,
        .size = @intCast(stat.size),
        .permissions = .fromMode(@intCast(stat.mode & 0o7777)),
    };
}

fn mapErrno(errno: c_int) anyerror {
    return switch (errno) {
        @intFromEnum(std.posix.E.NOENT) => error.FileNotFound,
        @intFromEnum(std.posix.E.NOTDIR) => error.NotDir,
        @intFromEnum(std.posix.E.ACCES) => error.AccessDenied,
        @intFromEnum(std.posix.E.PERM) => error.PermissionDenied,
        @intFromEnum(std.posix.E.NAMETOOLONG) => error.NameTooLong,
        else => error.Unexpected,
    };
}

test "statAt reports regular file metadata and does not follow symlinks" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "file",
        .data = "legacy filesystem",
        .flags = .{ .permissions = .fromMode(0o640) },
    });
    var file_handle = try tmp.dir.openFile(std.testing.io, "file", .{ .mode = .read_write });
    defer file_handle.close(std.testing.io);
    try file_handle.setPermissions(std.testing.io, .fromMode(0o640));
    try tmp.dir.symLink(std.testing.io, "file", "link", .{});

    const file = try statAt(tmp.dir, "file", false);
    try std.testing.expectEqual(std.Io.File.Kind.file, file.kind);
    try std.testing.expectEqual(@as(u64, 17), file.size);
    try std.testing.expectEqual(std.Io.File.Permissions.fromMode(0o640), file.permissions);

    const link = try statAt(tmp.dir, "link", false);
    try std.testing.expectEqual(std.Io.File.Kind.sym_link, link.kind);
}

test "pathKind rejects symlinked components" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "real/child");
    try tmp.dir.symLink(std.testing.io, "real", "alias", .{ .is_directory = true });

    try std.testing.expectError(error.UnsafePath, pathKind(std.testing.io, tmp.dir, "alias/child"));
}

test "pathKind rejects absolute, empty, dot, and traversal components" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.testing.expectError(error.BadPathName, pathKind(std.testing.io, tmp.dir, "/absolute"));
    try std.testing.expectError(error.BadPathName, pathKind(std.testing.io, tmp.dir, "repeated//component"));
    try std.testing.expectError(error.BadPathName, pathKind(std.testing.io, tmp.dir, "dot/./component"));
    try std.testing.expectError(error.BadPathName, pathKind(std.testing.io, tmp.dir, "traversal/../component"));
}

test "createDirPath creates missing parents and accepts existing directories" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try createDirPath(std.testing.io, tmp.dir, "one/two/three");
    try createDirPath(std.testing.io, tmp.dir, "one/two");
    try std.testing.expectEqual(std.Io.File.Kind.directory, (try pathKind(std.testing.io, tmp.dir, "one/two/three")).?);
}

test "createDirPath rejects absolute, empty, dot, and traversal components" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.testing.expectError(error.BadPathName, createDirPath(std.testing.io, tmp.dir, "/absolute"));
    try std.testing.expectError(error.BadPathName, createDirPath(std.testing.io, tmp.dir, "repeated//component"));
    try std.testing.expectError(error.BadPathName, createDirPath(std.testing.io, tmp.dir, "dot/./component"));
    try std.testing.expectError(error.BadPathName, createDirPath(std.testing.io, tmp.dir, "traversal/../component"));
}

test "copyFile replaces destination while preserving contents and permissions" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "source",
        .data = "replacement contents",
        .flags = .{ .permissions = .fromMode(0o751) },
    });
    var source = try tmp.dir.openFile(std.testing.io, "source", .{ .mode = .read_write });
    defer source.close(std.testing.io);
    try source.setPermissions(std.testing.io, .fromMode(0o751));
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "destination", .data = "old" });

    try copyFile(std.testing.io, tmp.dir, "source", tmp.dir, "destination");

    const contents = try tmp.dir.readFileAlloc(std.testing.io, "destination", std.testing.allocator, std.Io.Limit.limited(128));
    defer std.testing.allocator.free(contents);
    try std.testing.expectEqualStrings("replacement contents", contents);
    const stat = try statAt(tmp.dir, "destination", true);
    try std.testing.expectEqual(std.Io.File.Permissions.fromMode(0o751), stat.permissions);
}

test "syncDirectoryErrno reports a successful directory fsync" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.testing.expectEqual(@as(c_int, 0), syncDirectoryErrno(tmp.dir));
}

test "syncError maps fsync errno values" {
    try std.testing.expectEqual(@as(?anyerror, null), syncError(0));
    try std.testing.expectEqual(@as(?anyerror, null), syncError(@intFromEnum(std.posix.E.NOSYS)));
    try std.testing.expectEqual(@as(?anyerror, error.InputOutput), syncError(@intFromEnum(std.posix.E.IO)));
    try std.testing.expectEqual(@as(?anyerror, error.NoSpaceLeft), syncError(@intFromEnum(std.posix.E.NOSPC)));
    try std.testing.expectEqual(@as(?anyerror, error.DiskQuota), syncError(@intFromEnum(std.posix.E.DQUOT)));
    try std.testing.expectEqual(@as(?anyerror, error.AccessDenied), syncError(@intFromEnum(std.posix.E.ACCES)));
    try std.testing.expectEqual(@as(?anyerror, error.AccessDenied), syncError(@intFromEnum(std.posix.E.PERM)));
    try std.testing.expectEqual(@as(?anyerror, error.Unexpected), syncError(0x7fff));
}
