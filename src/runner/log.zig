//! Writes runner logs with device fallbacks.
const std = @import("std");
const linux = std.os.linux;
const c = @cImport({
    @cInclude("stdio.h");
});

var log_fd: i32 = -1;

/// Opens an append-only log once.
pub fn open(path: [*:0]const u8) void {
    if (log_fd >= 0) return;
    const fd = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd);
    if (fd_i >= 0) log_fd = @intCast(fd_i);
}

/// Writes one bounded log line.
pub fn write(level: []const u8, msg: []const u8) void {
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

/// Formats core messages through C ABI.
pub fn argonLogCallback(level: c_int, fmt: [*:0]const u8, ...) callconv(.c) void {
    if (log_fd < 0) return;
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    var msg_buf: [512]u8 = undefined;
    const c_ap = switch (@typeInfo(@TypeOf(ap))) {
        .@"struct" => @as(c.va_list, .{ .unnamed_0 = ap.__ap }),
        else => @as(c.va_list, @ptrCast(ap)),
    };
    const n = c.vsnprintf(@ptrCast(&msg_buf), msg_buf.len, fmt, c_ap);
    if (n <= 0) return;
    const msg = msg_buf[0..@intCast(@min(n, msg_buf.len - 1))];
    const prefix: []const u8 = switch (level) {
        2 => "WARN",
        3 => "ERROR",
        else => "INFO",
    };
    write(prefix, msg);
}

/// Closes the active log descriptor.
pub fn close() void {
    if (log_fd >= 0) {
        _ = linux.close(log_fd);
        log_fd = -1;
    }
}
