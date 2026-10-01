//! Exercises dar behavior and regression cases.

const subject = @import("dar.zig");
const NavDir = subject.NavDir;
const nextStepDeadlineNs = subject.nextStepDeadlineNs;
const stepsFired = subject.stepsFired;

const std = @import("std");

test "stepsFired: fixed initial delay and repeat period boundaries" {
    try std.testing.expectEqual(@as(u64, 0), stepsFired(0, 399_999_999));
    try std.testing.expectEqual(@as(u64, 1), stepsFired(0, 400_000_000));
    try std.testing.expectEqual(@as(u64, 2), stepsFired(0, 480_000_000));
    try std.testing.expectEqual(@as(u64, 12), stepsFired(0, 1_280_000_000));
    try std.testing.expectEqual(@as(u64, 11), stepsFired(0, 1_200_000_000));
}

test "nextStepDeadlineNs: fixed-rate deadlines" {
    try std.testing.expectEqual(@as(i64, 400_000_000), nextStepDeadlineNs(0, 0));
    try std.testing.expectEqual(@as(i64, 480_000_000), nextStepDeadlineNs(0, 1));
}

test "NavDir: exactly four navigation variants — VOL/MENU cannot be synthesized" {
    try std.testing.expectEqual(@as(usize, 4), @typeInfo(NavDir).@"enum".fields.len);
}
