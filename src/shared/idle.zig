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

/// Owns idle timestamps and warning state; callers perform the side effects of each action.
pub const IdleTimer = struct {
    /// Records the last activity time in monotonic nanoseconds; zero means not yet seeded.
    last_activity_ns: i64,
    /// Reports whether the idle warning is active.
    warning_active: bool = false,
    /// Records when the warning began, or zero when inactive.
    warning_started_ns: i64 = 0,

    /// Starts the timer with activity at the supplied time.
    pub fn init(now_ns: i64) IdleTimer {
        return .{ .last_activity_ns = now_ns };
    }

    /// Records input activity at the supplied time.
    pub fn noteActivity(self: *IdleTimer, now_ns: i64) void {
        self.last_activity_ns = now_ns;
    }

    /// Steps the timer, first counting this call as activity when `keep_awake` is set.
    pub fn stepKeepAwake(self: *IdleTimer, now_ns: i64, keep_awake: bool) IdleAction {
        if (keep_awake) self.noteActivity(now_ns);
        return self.step(now_ns);
    }

    /// Evaluates the timer, applies warning state changes, and returns the action for the caller.
    pub fn step(self: *IdleTimer, now_ns: i64) IdleAction {
        const action = checkIdleTimerState(self.last_activity_ns, self.warning_active, self.warning_started_ns, now_ns);
        switch (action) {
            .enter_warning => {
                self.warning_active = true;
                self.warning_started_ns = now_ns;
            },
            .cancel_warning => {
                self.warning_active = false;
                self.warning_started_ns = 0;
            },
            .noop, .power_off => {},
        }
        return action;
    }
};
