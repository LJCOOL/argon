//! Stands in for the shared screen on devices whose displays each map fbdev.

const display = @import("../display/display.zig");
const hand_back = @import("../hand_back.zig");

/// Returns null: displays map the configured framebuffer.
pub fn current() ?display.Fb {
    return null;
}

/// Has no shared screen to enable.
pub fn use() void {}

/// Has no shared screen to hand back.
pub fn close() void {}

/// Asks nothing of the launcher: it draws on fb0, which the power daemon can read.
pub fn take(_: @import("std").os.linux.pid_t, _: hand_back.LogFn) hand_back.HandBack {
    return .not_needed;
}
