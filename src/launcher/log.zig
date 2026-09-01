//! Provides device file logging.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");

var log_fd: i32 = -1;

/// Opens the log for fresh writes.
pub fn open() void {
    var dir_buf: [256]u8 = undefined;
    const dir_z = std.fmt.bufPrintZ(&dir_buf, "{s}", .{device.logs_path}) catch return;
    _ = linux.mkdir(dir_z.ptr, 0o755);

    var path_buf: [256]u8 = undefined;
    const path_z = std.fmt.bufPrintZ(&path_buf, "{s}/argon.log", .{device.logs_path}) catch return;
    const fd = linux.open(path_z.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .APPEND = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd);
    if (fd_i >= 0) log_fd = @intCast(fd_i);
}

/// Writes a levelled message when open.
pub fn write(comptime level: []const u8, msg: []const u8) void {
    if (log_fd < 0) return;
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "[{s}] {s}\n", .{ level, msg }) catch return;
    _ = linux.write(log_fd, line.ptr, line.len);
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
        _ = linux.close(log_fd);
        log_fd = -1;
    }
}
