//! Stands in for the shared screen on devices whose displays each map fbdev.

const display = @import("../display/display.zig");

/// Returns null: displays map the configured framebuffer.
pub fn current() ?display.Fb {
    return null;
}

/// Has no shared screen to enable.
pub fn use() void {}

/// Has no shared screen to hand back.
pub fn close() void {}
