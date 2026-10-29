//! Forwards runner logging to the shared log and formats core messages.
const std = @import("std");
const c = @cImport({
    @cInclude("stdio.h");
});

const log = @import("log");

/// Opens the shared log.
pub const open = log.open;
/// Writes a levelled message to the shared log.
pub const write = log.write;
/// Writes an informational message.
pub const info = log.info;
/// Writes a warning message.
pub const warn = log.warn;
/// Writes an error message.
pub const err = log.err;
/// Closes the shared log.
pub const close = log.close;

/// Formats core messages through C ABI.
pub fn argonLogCallback(level: c_int, fmt: [*:0]const u8, ...) callconv(.c) void {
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
