//! Tracks runner shutdown and sleep signals atomically.
const std = @import("std");
const c = std.c;

var g_shutdown_requested: std.atomic.Value(u32) = .init(0);
var g_sleep_signals: std.atomic.Value(u32) = .init(0);
var g_previous_term: c.Sigaction = undefined;
var g_previous_hup: c.Sigaction = undefined;
var g_installed: bool = false;

fn sigtermHandler(sig: c.SIG) callconv(.c) void {
    _ = sig;
    g_shutdown_requested.store(1, .release);
}

// The power daemon sends SIGHUP once to request sleep and again to wake.
fn sighupHandler(sig: c.SIG) callconv(.c) void {
    _ = sig;
    _ = g_sleep_signals.fetchAdd(1, .release);
}

/// Installs the SIGTERM shutdown and SIGHUP sleep handlers and remembers the previous dispositions.
pub fn install() void {
    var sa: c.Sigaction = undefined;
    sa.handler = .{ .handler = sigtermHandler };
    _ = c.sigemptyset(&sa.mask);
    sa.flags = 0;
    var previous: c.Sigaction = undefined;
    if (c.sigaction(c.SIG.TERM, &sa, &previous) != 0) return;
    var hup: c.Sigaction = undefined;
    hup.handler = .{ .handler = sighupHandler };
    _ = c.sigemptyset(&hup.mask);
    hup.flags = 0;
    var previous_hup: c.Sigaction = undefined;
    _ = c.sigaction(c.SIG.HUP, &hup, &previous_hup);
    if (!g_installed) {
        g_previous_term = previous;
        g_previous_hup = previous_hup;
        g_installed = true;
    }
}

/// Restores the SIGTERM disposition saved by install; does nothing when not installed.
pub fn restore() void {
    if (!g_installed) return;
    _ = c.sigaction(c.SIG.TERM, &g_previous_term, null);
    _ = c.sigaction(c.SIG.HUP, &g_previous_hup, null);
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

/// Consumes one pending sleep/wake signal; returns false when none is pending.
pub fn takeSleepSignal() bool {
    var pending = g_sleep_signals.load(.acquire);
    while (pending > 0) {
        pending = g_sleep_signals.cmpxchgWeak(pending, pending - 1, .acq_rel, .acquire) orelse return true;
    }
    return false;
}

/// Classifies pending sleep signals at a frame boundary.
pub const SleepRequest = enum {
    none,
    /// The daemon asked to sleep and waits for the ready marker.
    sleep,
    /// Sleep and wake both arrived before the runner looked: the device already slept without it.
    missed,
};

/// Consumes pending sleep signals; a sleep and wake pair is drained together as missed.
pub fn takeSleepRequest() SleepRequest {
    var pending = g_sleep_signals.load(.acquire);
    while (pending > 0) {
        const taken: u32 = if (pending >= 2) 2 else 1;
        pending = g_sleep_signals.cmpxchgWeak(pending, pending - taken, .acq_rel, .acquire) orelse
            return if (taken == 2) .missed else .sleep;
    }
    return .none;
}
