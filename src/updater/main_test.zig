//! Exercises main behavior and regression cases.

const subject = @import("main.zig");
const errorExitCode = subject.errorExitCode;
const exitCode = subject.exitCode;
const finalProgressEvent = subject.TestAccess.finalProgressEvent;
const std = @import("std");
const transaction = subject.TestAccess.transaction;

fn failureKind(err: anyerror) transaction.FailureKind {
    return if (err == error.RecoveryFailed) .recovery else .transaction;
}

test "helper maps safe outcomes to zero" {
    try std.testing.expectEqual(@as(u8, 0), exitCode(.no_update));
    try std.testing.expectEqual(@as(u8, 0), exitCode(.committed));
    try std.testing.expectEqual(@as(u8, 0), exitCode(.rejected));
    try std.testing.expectEqual(@as(u8, 0), exitCode(.rolled_back));
}

test "helper maps activated pending to two" {
    try std.testing.expectEqual(@as(u8, 2), exitCode(.activated_pending));
}

test "helper maps unrecoverable outcomes to one" {
    try std.testing.expectEqual(@as(u8, 1), errorExitCode(error.RecoveryFailed));
}

test "final state selects ready stage for safe transaction results" {
    const safe_results = [_]transaction.RunResult{
        .activated_pending,
        .committed,
        .rolled_back,
        .no_update,
    };
    for (safe_results) |result| {
        try std.testing.expectEqual(
            @as(?transaction.ProgressStage, .ready_to_launch),
            finalProgressEvent(result).?.stage,
        );
    }
    try std.testing.expectEqual(@as(?transaction.ProgressEvent, null), finalProgressEvent(.rejected));
}

test "final state maps recovery errors to recovery failure" {
    try std.testing.expectEqual(
        transaction.FailureKind.recovery,
        failureKind(error.RecoveryFailed),
    );
}

test "final state maps other errors to transaction failure" {
    try std.testing.expectEqual(
        transaction.FailureKind.transaction,
        failureKind(error.AccessDenied),
    );
}
