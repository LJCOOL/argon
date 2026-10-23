//! Tracks runner shutdown signals atomically.
const std = @import("std");
const c = std.c;

var g_shutdown_requested: std.atomic.Value(u32) = .init(0);
var g_previous_term: c.Sigaction = undefined;
var g_installed: bool = false;

fn sigtermHandler(sig: c.SIG) callconv(.c) void {
    _ = sig;
    g_shutdown_requested.store(1, .release);
}

/// Installs the SIGTERM shutdown handler and remembers the previous disposition.
pub fn install() void {
    var sa: c.Sigaction = undefined;
    sa.handler = .{ .handler = sigtermHandler };
    _ = c.sigemptyset(&sa.mask);
    sa.flags = 0;
    var previous: c.Sigaction = undefined;
    if (c.sigaction(c.SIG.TERM, &sa, &previous) != 0) return;
    if (!g_installed) {
        g_previous_term = previous;
        g_installed = true;
    }
}

/// Restores the SIGTERM disposition saved by install; does nothing when not installed.
pub fn restore() void {
    if (!g_installed) return;
    _ = c.sigaction(c.SIG.TERM, &g_previous_term, null);
    g_installed = false;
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
