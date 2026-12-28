//! Exercises device notify behavior and regression cases.

const subject = @import("device_notify.zig");
const consume = subject.consume;
const linux = subject.TestAccess.linux;
const notifyHandler = subject.TestAccess.notifyHandler;
const pending = subject.pending;
const rearm = subject.rearm;
const restore = subject.restore;
const std = @import("std");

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
