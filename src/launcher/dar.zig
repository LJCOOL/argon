//! Computes held navigation timing.

const std = @import("std");

/// Delays the first repeated navigation step.
pub const RAMP_INITIAL_DELAY_NS: i64 = 400_000_000;
/// Sets the initial repeat rate.
pub const RAMP_BASE_RATE: f64 = 8.0;
/// Sets the peak repeat rate.
pub const RAMP_PEAK_RATE: f64 = 30.0;
/// Sets the acceleration interval.
pub const RAMP_DURATION_NS: i64 = 1_000_000_000;

/// Identifies held navigation direction.
pub const NavDir = enum { up, down };

/// Tracks held input and emitted steps.
pub const RampState = struct {
    held: ?NavDir = null,
    hold_start_ns: i64 = 0,
    steps_fired: u64 = 0,
};

/// Returns repeats due at a timestamp.
pub fn stepsFired(hold_start_ns: i64, now_ns: i64) u64 {
    const elapsed_ns = now_ns - hold_start_ns - RAMP_INITIAL_DELAY_NS;
    if (elapsed_ns <= 0) return 0;
    const t = @as(f64, @floatFromInt(elapsed_ns)) / 1_000_000_000.0;
    const integral = if (t <= 1.0)
        8.0 * t + 11.0 * t * t
    else
        19.0 + 30.0 * (t - 1.0);
    return @intFromFloat(@floor(integral));
}

/// Returns the next repeat deadline.
pub fn nextStepDeadlineNs(hold_start_ns: i64, steps_fired: u64) i64 {
    const k: f64 = @floatFromInt(steps_fired + 1);
    const t_sec: f64 = if (k <= 19.0)
        (-8.0 + @sqrt(64.0 + 44.0 * k)) / 22.0
    else
        (k + 11.0) / 30.0;
    return hold_start_ns + RAMP_INITIAL_DELAY_NS + @as(i64, @intFromFloat(t_sec * 1_000_000_000.0));
}

test "stepsFired: reference-table crossings (k = 1, 2, 10, 19, 20, 30)" {
    const ms: i64 = 1_000_000;
    const table_ns = [_]i64{ 508_700_000, 596_800_000, 1_056_800_000, 1_400_000_000, 1_433_300_000, 1_766_700_000 };
    const steps = [_]u64{ 1, 2, 10, 19, 20, 30 };
    for (table_ns, steps) |table_val, k| {
        const t_k = nextStepDeadlineNs(0, k - 1);

        try std.testing.expect(@abs(t_k - table_val) <= ms);

        try std.testing.expectEqual(k - 1, stepsFired(0, t_k - ms));
        try std.testing.expectEqual(k, stepsFired(0, t_k + ms));
    }
}

test "stepsFired: zero before and at the 400ms delay boundary" {
    try std.testing.expectEqual(@as(u64, 0), stepsFired(0, 0));
    try std.testing.expectEqual(@as(u64, 0), stepsFired(0, 100_000_000));
    try std.testing.expectEqual(@as(u64, 0), stepsFired(0, 399_999_999));

    try std.testing.expectEqual(@as(u64, 0), stepsFired(0, RAMP_INITIAL_DELAY_NS));

    try std.testing.expectEqual(@as(u64, 0), stepsFired(1_000_000_000, 1_399_999_999));
    try std.testing.expectEqual(@as(u64, 0), stepsFired(1_000_000_000, 1_400_000_000));
}

test "stepsFired: rate caps at 30 steps/sec for t >= 1s (peak)" {
    try std.testing.expectEqual(@as(u64, 49), stepsFired(0, RAMP_INITIAL_DELAY_NS + 2_000_000_000));

    const t20 = nextStepDeadlineNs(0, 19);
    const t30 = nextStepDeadlineNs(0, 29);
    try std.testing.expectEqual(@as(i64, 333_333_333), t30 - t20);
}

test "stepsFired/nextStepDeadlineNs: mutually inverse within ±1ms (k = 1..30)" {
    const ms: i64 = 1_000_000;
    var k: u64 = 1;
    while (k <= 30) : (k += 1) {
        const deadline = nextStepDeadlineNs(0, k - 1);

        const kf: f64 = @floatFromInt(k);
        const t_sec: f64 = if (k <= 19)
            (-8.0 + @sqrt(64.0 + 44.0 * kf)) / 22.0
        else
            (kf + 11.0) / 30.0;
        const exact = RAMP_INITIAL_DELAY_NS + @as(i64, @intFromFloat(t_sec * 1_000_000_000.0));
        try std.testing.expect(@abs(deadline - exact) <= ms);

        try std.testing.expectEqual(k - 1, stepsFired(0, deadline - ms));
        try std.testing.expect(stepsFired(0, deadline) == k - 1 or stepsFired(0, deadline) == k);
        try std.testing.expectEqual(k, stepsFired(0, deadline + ms));
    }
}

test "NavDir: exactly two variants (up/down) — VOL/MENU cannot be synthesized" {
    try std.testing.expectEqual(@as(usize, 2), @typeInfo(NavDir).@"enum".fields.len);
}
