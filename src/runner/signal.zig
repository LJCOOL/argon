//! Tracks runner shutdown signals atomically.
const std = @import("std");
const linux = std.os.linux;

var g_shutdown_requested: std.atomic.Value(u32) = .init(0);

fn sigtermHandler(sig: linux.SIG) callconv(.c) void {
    _ = sig;
    g_shutdown_requested.store(1, .release);
}

/// Installs the SIGTERM shutdown handler.
pub fn install() void {
    var sa: linux.Sigaction = .{
        .handler = .{ .handler = sigtermHandler },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(linux.SIG.TERM, &sa, null);
}

/// Reports whether shutdown was requested.
pub fn isShutdownRequested() bool {
    return g_shutdown_requested.load(.acquire) != 0;
}

/// Marks shutdown requested atomically.
pub fn markShutdownRequested() void {
    g_shutdown_requested.store(1, .release);
}

/// Clears the shutdown request.
pub fn resetShutdown() void {
    g_shutdown_requested.store(0, .release);
}

test "isShutdownRequested returns false after resetShutdown" {
    resetShutdown();
    try std.testing.expect(!isShutdownRequested());
}

test "resetShutdown clears a set shutdown flag" {
    markShutdownRequested();
    resetShutdown();
    try std.testing.expect(!isShutdownRequested());
}
