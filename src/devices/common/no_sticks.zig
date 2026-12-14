//! Stands in for the stick reader on devices without analog sticks.

const config = @import("../config.zig");

/// Returns null: there are no sticks.
pub fn read() ?config.StickPositions {
    return null;
}

/// Has no gamepad to release.
pub fn close() void {}
