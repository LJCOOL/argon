//! Exercises signal behavior and regression cases.

const subject = @import("signal.zig");
const install = subject.install;
const isShutdownRequested = subject.isShutdownRequested;
const markShutdownRequested = subject.markShutdownRequested;
const resetShutdown = subject.resetShutdown;
const std = @import("std");

const c = std.c;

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
    // The C library may add flags such as SA_RESTORER, so compare against the stored action.
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.USR1, null, &known));

    install();
    defer subject.restore();

    var observed: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.USR1, null, &observed));
    try std.testing.expectEqual(known.handler.handler, observed.handler.handler);
    try std.testing.expectEqual(known.flags, observed.flags);
    const signal_limit: u32 = if (@import("builtin").os.tag == .linux) 65 else 32;
    for (1..signal_limit) |number| {
        const signal: c.SIG = @enumFromInt(number);
        try std.testing.expectEqual(c.sigismember(&known.mask, signal), c.sigismember(&observed.mask, signal));
    }
}

test "restore returns SIGTERM to its previous disposition" {
    var original: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.TERM, null, &original));
    defer _ = c.sigaction(c.SIG.TERM, &original, null);

    install();
    var installed: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.TERM, null, &installed));
    try std.testing.expect(installed.handler.handler != original.handler.handler);

    subject.restore();
    var observed: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.TERM, null, &observed));
    try std.testing.expectEqual(original.handler.handler, observed.handler.handler);
}

test "repeated install keeps the first saved disposition" {
    var original: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.TERM, null, &original));
    defer _ = c.sigaction(c.SIG.TERM, &original, null);

    install();
    install();
    subject.restore();
    var observed: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.TERM, null, &observed));
    try std.testing.expectEqual(original.handler.handler, observed.handler.handler);
}

test "restore without install leaves SIGTERM unchanged" {
    var before: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.TERM, null, &before));
    subject.restore();
    var after: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.TERM, null, &after));
    try std.testing.expectEqual(before.handler.handler, after.handler.handler);
}

test "SIGHUP after install is taken once as a sleep signal" {
    var original: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.HUP, null, &original));
    defer _ = c.sigaction(c.SIG.HUP, &original, null);

    install();
    defer subject.restore();
    while (subject.takeSleepSignal()) {}

    try std.testing.expectEqual(@as(c_int, 0), c.raise(c.SIG.HUP));
    try std.testing.expect(subject.takeSleepSignal());
    try std.testing.expect(!subject.takeSleepSignal());
}

test "restore returns SIGHUP to its previous disposition" {
    var original: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.HUP, null, &original));
    defer _ = c.sigaction(c.SIG.HUP, &original, null);

    install();
    subject.restore();
    var observed: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.HUP, null, &observed));
    try std.testing.expectEqual(original.handler.handler, observed.handler.handler);
}

test "a sleep and wake pair taken late is reported as missed" {
    var original: c.Sigaction = undefined;
    try std.testing.expectEqual(@as(c_int, 0), c.sigaction(c.SIG.HUP, null, &original));
    defer _ = c.sigaction(c.SIG.HUP, &original, null);

    install();
    defer subject.restore();
    while (subject.takeSleepSignal()) {}

    try std.testing.expectEqual(@as(c_int, 0), c.raise(c.SIG.HUP));
    try std.testing.expectEqual(@as(c_int, 0), c.raise(c.SIG.HUP));
    try std.testing.expectEqual(subject.SleepRequest.missed, subject.takeSleepRequest());
    try std.testing.expectEqual(subject.SleepRequest.none, subject.takeSleepRequest());

    try std.testing.expectEqual(@as(c_int, 0), c.raise(c.SIG.HUP));
    try std.testing.expectEqual(subject.SleepRequest.sleep, subject.takeSleepRequest());
}
