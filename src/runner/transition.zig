//! Provides cubic transition timing functions.
const std = @import("std");

/// Maps normalized progress into ease-out.
pub inline fn easeOutCubic(value: f32) f32 {
    return 1.0 - std.math.pow(f32, 1.0 - value, 3.0);
}

/// Maps normalized progress into ease-in.
pub inline fn easeInCubic(value: f32) f32 {
    return std.math.pow(f32, value, 3.0);
}
