//! Resolves idle transitions from monotonic timestamps.

/// Describes the next idle-controller action.
pub const IdleAction = enum {
    /// Keep the current idle state unchanged.
    noop,
    /// Shows the warning and begins countdown.
    enter_warning,
    /// Hide the warning after new activity.
    cancel_warning,
    /// Power off after the warning expires.
    power_off,
};

/// Evaluates supplied timestamps and returns action.
pub fn checkIdleTimerState(
    last_activity_mono_ns: i64,
    idle_warning_active: bool,
    idle_warning_started_mono_ns: i64,
    now_ns: i64,
) IdleAction {
    const idle_threshold_ns: i64 = 120_000_000_000;
    const warning_duration_ns: i64 = 10_000_000_000;

    if (idle_warning_active) {
        if (last_activity_mono_ns > idle_warning_started_mono_ns) return .cancel_warning;
        if (now_ns - idle_warning_started_mono_ns < warning_duration_ns) return .noop;
        return .power_off;
    }
    if (last_activity_mono_ns == 0) return .noop;
    if (now_ns - last_activity_mono_ns < idle_threshold_ns) return .noop;
    return .enter_warning;
}
