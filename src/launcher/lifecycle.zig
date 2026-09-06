//! Defines launcher exit and worker protocol policy.

const std = @import("std");

/// Classifies how the bootstrap should handle an Argon exit code.
pub const ExitKind = enum {
    /// Stops supervision without starting another launcher.
    intentional,
    /// Stops supervision because another launcher owns the lock.
    already_running,
    /// Requests bounded retry after an unexpected failure.
    restartable,
};

/// Identifies messages exchanged with the power worker.
pub const WorkerEvent = enum(u8) {
    /// Confirms that the worker initialized its control loop.
    ready = 'R',
    /// Announces that poweroff coordination has started.
    poweroff_started = 'P',
    /// Announces that poweroff returned control unexpectedly.
    poweroff_complete = 'D',
    /// Requests cooperative worker termination.
    stop = 'S',
};

/// Classifies the low bits of a Linux wait status.
pub const WaitKind = enum {
    /// The child exited through an exit status.
    exited,
    /// The child terminated because of a signal.
    signaled,
};

/// Maps an Argon exit code to supervisor policy.
pub fn classifyExitCode(code: u8) ExitKind {
    return switch (code) {
        0 => .intentional,
        75 => .already_running,
        else => .restartable,
    };
}

/// Returns bounded exponential retry delay for a failure number.
pub fn backoffSeconds(failure_count: u32) u32 {
    const delays = [_]u32{ 1, 2, 4, 8, 16, 30 };
    const index = @min(failure_count, @as(u32, delays.len - 1));
    return delays[index];
}

/// Reports whether a run lasted long enough to clear rapid-failure tracking.
pub fn stableRunResets(run_seconds: u32) bool {
    return run_seconds >= 60;
}

/// Encodes one worker event for a pipe byte.
pub fn encodeWorkerEvent(event: WorkerEvent) u8 {
    return @intFromEnum(event);
}

/// Decodes a worker event byte, or null for unknown data.
pub fn decodeWorkerEvent(byte: u8) ?WorkerEvent {
    return switch (byte) {
        'R' => .ready,
        'P' => .poweroff_started,
        'D' => .poweroff_complete,
        'S' => .stop,
        else => null,
    };
}

/// Classifies a Linux wait status without interpreting its exit value.
pub fn classifyWaitStatus(status: u32) WaitKind {
    return if (status & 0x7f == 0) .exited else .signaled;
}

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
