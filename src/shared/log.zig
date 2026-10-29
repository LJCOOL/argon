//! Provides shared device file logging for launcher and runner.

const std = @import("std");
const c = std.c;

var log_fd: c_int = -1;

/// Selects whether opening discards existing log content.
pub const OpenMode = enum { truncate, append };

/// Opens the log at path, creating its parent directory; does nothing if already open.
pub fn open(path: [*:0]const u8, mode: OpenMode) void {
    if (log_fd >= 0) return;

    var dir_buf: [256]u8 = undefined;
    if (std.fs.path.dirname(std.mem.span(path))) |dir| {
        if (std.fmt.bufPrintZ(&dir_buf, "{s}", .{dir})) |dir_z| {
            _ = c.mkdir(dir_z.ptr, 0o755);
        } else |_| {}
    }

    const fd = c.open(path, .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .TRUNC = mode == .truncate,
        .APPEND = true,
        .CLOEXEC = true,
    }, @as(c.mode_t, 0o644));
    if (fd >= 0) log_fd = fd;
}

/// Writes one bounded line tagged with level; no-op when closed.
pub fn write(level: []const u8, msg: []const u8) void {
    if (log_fd < 0) return;
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "[{s}] {s}\n", .{ level, msg }) catch return;
    _ = c.write(log_fd, line.ptr, line.len);
}

/// Writes an informational message.
pub fn info(msg: []const u8) void {
    write("INFO", msg);
}

/// Writes a warning message.
pub fn warn(msg: []const u8) void {
    write("WARN", msg);
}

/// Writes an error message.
pub fn err(msg: []const u8) void {
    write("ERROR", msg);
}

/// Closes the log; later writes no-op.
pub fn close() void {
    if (log_fd >= 0) {
        _ = c.close(log_fd);
        log_fd = -1;
    }
}
