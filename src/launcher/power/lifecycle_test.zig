//! Exercises lifecycle behavior and regression cases.

const subject = @import("lifecycle.zig");
const WorkerEvent = subject.WorkerEvent;
const backoffSeconds = subject.backoffSeconds;
const classifyExitCode = subject.classifyExitCode;
const classifyWaitStatus = subject.classifyWaitStatus;
const decodeWorkerEvent = subject.decodeWorkerEvent;
const encodeWorkerEvent = subject.encodeWorkerEvent;
const stableRunResets = subject.stableRunResets;

const std = @import("std");

test "classifies launcher exit codes for supervisor policy" {
    try std.testing.expectEqual(.intentional, classifyExitCode(0));
    try std.testing.expectEqual(.already_running, classifyExitCode(75));
    try std.testing.expectEqual(.restartable, classifyExitCode(1));
    try std.testing.expectEqual(.restartable, classifyExitCode(127));
}

test "backoff progression saturates at thirty seconds" {
    const expected = [_]u32{ 1, 2, 4, 8, 16, 30, 30 };
    for (expected, 0..) |seconds, index| {
        try std.testing.expectEqual(seconds, backoffSeconds(@intCast(index)));
    }
}

test "stable run resets rapid failure tracking at one minute" {
    try std.testing.expect(!stableRunResets(59));
    try std.testing.expect(stableRunResets(60));
}

test "worker events round trip through protocol bytes" {
    const events = [_]WorkerEvent{ .ready, .poweroff_started, .poweroff_complete, .stop };
    for (events) |event| {
        try std.testing.expectEqual(event, decodeWorkerEvent(encodeWorkerEvent(event)).?);
    }
    try std.testing.expectEqual(@as(?WorkerEvent, null), decodeWorkerEvent(0xff));
}

test "wait status distinguishes exited and signaled workers" {
    try std.testing.expectEqual(.exited, classifyWaitStatus(0));
    try std.testing.expectEqual(.exited, classifyWaitStatus(7 << 8));
    try std.testing.expectEqual(.signaled, classifyWaitStatus(15));
}
