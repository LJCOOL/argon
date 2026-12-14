//! Stores the volume and brightness levels: a live copy in tmpfs and a saved copy on the card.

const std = @import("std");
const linux = std.os.linux;

/// Names one level's two files.
pub const Paths = struct {
    /// Receives the live level for other processes to read.
    tmpfs: [:0]const u8,
    /// Keeps the level across reboots.
    persist: [:0]const u8,
};

/// Returns the file operations for one level; `Sys` supplies the Linux calls, so tests can fake them.
pub fn LevelStore(comptime Sys: type, comptime paths: Paths) type {
    return struct {
        /// Publishes `value`; open failures return `error.IO`, write failures are ignored.
        pub fn writeTmpfs(value: u32) error{IO}!void {
            try writeNumber(Sys, paths.tmpfs, value);
        }

        /// Reads the saved bytes; tells a level never saved (`FileNotFound`) from an unreadable one.
        pub fn readPersist(buf: []u8) error{ FileNotFound, IO }!usize {
            const rc: isize = @bitCast(Sys.open(paths.persist, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
            if (rc < 0) {
                if (-rc == @as(isize, @intFromEnum(linux.E.NOENT))) return error.FileNotFound;
                return error.IO;
            }
            const fd: i32 = @intCast(rc);
            defer _ = Sys.close(fd);
            const n: isize = @bitCast(Sys.read(fd, buf.ptr, buf.len));
            if (n <= 0) return 0;
            return @intCast(n);
        }

        /// Saves `bytes`; open failures return `error.IO`, write failures are ignored.
        pub fn writePersist(bytes: []const u8) error{IO}!void {
            try writeFile(Sys, paths.persist, bytes);
        }
    };
}

/// Replaces the content of `path`; open failures return `error.IO`, write failures are ignored.
pub fn writeFile(comptime Sys: type, path: [*:0]const u8, bytes: []const u8) error{IO}!void {
    const rc: isize = @bitCast(Sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644));
    if (rc < 0) return error.IO;
    const fd: i32 = @intCast(rc);
    _ = Sys.write(fd, bytes.ptr, bytes.len);
    _ = Sys.close(fd);
}

/// Writes `value` to `path` as a decimal line.
pub fn writeNumber(comptime Sys: type, path: [*:0]const u8, value: u32) error{IO}!void {
    var buf: [12]u8 = undefined;
    const content = std.fmt.bufPrint(&buf, "{d}\n", .{value}) catch return error.IO;
    try writeFile(Sys, path, content);
}
