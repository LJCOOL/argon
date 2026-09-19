//! Tracks runner shutdown signals atomically.
const std = @import("std");
const linux = std.os.linux;
const c = std.c;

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

test "install leaves SIGUSR1 action unchanged" {
    const sentinel = struct {
        fn handler(sig: c.SIG) callconv(.c) void {
            _ = sig;
        }
    }.handler;
    var known: c.Sigaction = undefined;
    known.handler = .{ .handler = sentinel };
    _ = c.sigemptyset(&known.mask);
    known.flags = 0;

    var original: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.USR1, &known, &original));
    defer _ = c.sigaction(c.SIG.USR1, &original, null);

    install();

    var observed: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.USR1, null, &observed));
    try std.testing.expectEqual(known.handler.handler, observed.handler.handler);
    try std.testing.expectEqual(known.flags, observed.flags);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&known.mask), std.mem.asBytes(&observed.mask));
}
