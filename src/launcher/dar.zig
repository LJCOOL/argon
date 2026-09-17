//! Computes held navigation timing.

const std = @import("std");

/// Delays the first repeated navigation step.
pub const INITIAL_DELAY_NS: i64 = 400_000_000;
/// Sets the fixed interval between repeated navigation steps.
pub const REPEAT_PERIOD_NS: i64 = 80_000_000;

/// Identifies held navigation direction.
pub const NavDir = enum { up, right, down, left };

/// Tracks held input and emitted steps.
pub const RampState = struct {
    held: ?NavDir = null,
    hold_start_ns: i64 = 0,
    steps_fired: u64 = 0,
};

/// Returns fixed-rate repeats due at a timestamp.
pub fn stepsFired(hold_start_ns: i64, now_ns: i64) u64 {
    const first_step = hold_start_ns + INITIAL_DELAY_NS;
    if (now_ns < first_step) return 0;
    return @intCast(@divFloor(now_ns - first_step, REPEAT_PERIOD_NS) + 1);
}

/// Returns the next repeat deadline.
pub fn nextStepDeadlineNs(hold_start_ns: i64, steps_fired: u64) i64 {
    return hold_start_ns + INITIAL_DELAY_NS + REPEAT_PERIOD_NS * @as(i64, @intCast(steps_fired));
}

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
