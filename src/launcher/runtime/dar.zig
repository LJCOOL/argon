//! Computes held navigation timing.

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
