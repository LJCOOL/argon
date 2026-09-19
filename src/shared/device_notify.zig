//! Provides the process-wide SIGUSR1 notification latch used by runtime loops.

const std = @import("std");
const linux = std.os.linux;

var g_pending: std.atomic.Value(u32) = .init(0);

fn notifyHandler(sig: linux.SIG) callconv(.c) void {
    _ = sig;
    g_pending.store(1, .release);
}

/// Installs the SIGUSR1 notification handler.
pub fn install() error{SignalInstallFailed}!void {
    const sa: linux.Sigaction = .{
        .handler = .{ .handler = notifyHandler },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    const result = linux.sigaction(linux.SIG.USR1, &sa, null);
    if (@as(isize, @bitCast(result)) < 0) return error.SignalInstallFailed;
}

/// Reports whether a notification is pending.
pub fn pending() bool {
    return g_pending.load(.acquire) != 0;
}

/// Consumes the pending notification, returning whether one existed.
pub fn consume() bool {
    return g_pending.swap(0, .acq_rel) != 0;
}

/// Clears any pending notification.
pub fn rearm() void {
    g_pending.store(0, .release);
}

/// Restores a consumed notification after the associated state read failed.
pub fn restore() void {
    g_pending.store(1, .release);
}

test "notification flag coalesces signals" {
    rearm();
    try std.testing.expect(!pending());
    notifyHandler(linux.SIG.USR1);
    notifyHandler(linux.SIG.USR1);
    try std.testing.expect(pending());
}

test "consume clears one pending notification" {
    rearm();
    notifyHandler(linux.SIG.USR1);
    try std.testing.expect(consume());
    try std.testing.expect(!consume());
}

test "rearm clears a pending notification" {
    notifyHandler(linux.SIG.USR1);
    rearm();
    try std.testing.expect(!pending());
}

test "restore re-pends a consumed notification" {
    rearm();
    restore();
    try std.testing.expect(pending());
}
