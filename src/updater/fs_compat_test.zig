//! Exercises fs compat behavior and regression cases.

const subject = @import("fs_compat.zig");
const copyFile = subject.copyFile;
const createDirPath = subject.createDirPath;
const pathKind = subject.pathKind;
const statAt = subject.statAt;
const std = @import("std");
const syncDirectoryErrno = subject.syncDirectoryErrno;
const syncError = subject.syncError;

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
