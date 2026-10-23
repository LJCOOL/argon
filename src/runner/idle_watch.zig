//! Tracks input inactivity and drives the idle warning and power-off.
const std = @import("std");
const idle = @import("idle");
const osd = @import("osd");
const input = @import("input.zig");
const video = @import("video.zig");
const signal_mod = @import("signal.zig");
const monotonicNs = @import("clock.zig").monotonicNs;

/// Holds the idle timer state for one session.
pub const IdleWatch = struct {
    /// Records the last input activity time in monotonic nanoseconds.
    last_activity_ns: i64,
    /// Reports whether the idle warning is showing.
    warning_active: bool = false,
    /// Records when the warning appeared.
    warning_started_ns: i64 = 0,

    /// Starts the timer with activity at the current time.
    pub fn init() IdleWatch {
        return .{ .last_activity_ns = @as(i64, @intCast(monotonicNs())) };
    }

    /// Refreshes activity from input and advances warning or power-off transitions.
    pub fn update(self: *IdleWatch, input_state: *input.State) void {
        if (input.consumeAnyEventSeen(input_state)) self.last_activity_ns = @as(i64, @intCast(monotonicNs()));
        const idle_now_ns = @as(i64, @intCast(monotonicNs()));
        const idle_action = idle.checkIdleTimerState(self.last_activity_ns, self.warning_active, self.warning_started_ns, idle_now_ns);
        switch (idle_action) {
            .noop => {},
            .enter_warning => {
                self.warning_active = true;
                self.warning_started_ns = idle_now_ns;
                if (osd.get().active_osd == .settings) {} else {
                    video.notifyIdleWarning();
                }
            },
            .cancel_warning => {
                self.warning_active = false;
                self.warning_started_ns = 0;
                video.dismissIdleWarning();
            },
            .power_off => signal_mod.markShutdownRequested(),
        }
    }
};
