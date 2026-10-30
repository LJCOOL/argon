//! Tracks input inactivity and drives the idle warning and power-off.
const std = @import("std");
const idle = @import("idle");
const osd = @import("osd");
const input = @import("runner_input");
const video = @import("video/root.zig");
const signal_mod = @import("signal.zig");
const monotonicNsSigned = @import("clock").monotonicNsSigned;

/// Holds the idle timer state for one session.
pub const IdleWatch = struct {
    /// Tracks activity and warning state.
    timer: idle.IdleTimer,

    /// Starts the timer with activity at the current time.
    pub fn init() IdleWatch {
        return .{ .timer = idle.IdleTimer.init(monotonicNsSigned()) };
    }

    /// Refreshes activity from input and advances warning or power-off transitions.
    pub fn update(self: *IdleWatch, input_state: *input.State) void {
        if (input.consumeAnyEventSeen(input_state)) self.timer.noteActivity(monotonicNsSigned());
        switch (self.timer.step(monotonicNsSigned())) {
            .noop => {},
            .enter_warning => {
                if (osd.get().active_osd == .settings) {} else {
                    video.notifyIdleWarning();
                }
            },
            .cancel_warning => video.dismissIdleWarning(),
            .power_off => signal_mod.markShutdownRequested(),
        }
    }
};
