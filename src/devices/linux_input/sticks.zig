//! Scales raw analog stick axes and decides when a push counts as a direction.

const std = @import("std");
const config = @import("../config.zig");

/// Holds one axis's reported limits; an empty range means the axis has not been read.
pub const AxisRange = struct { min: i32 = 0, max: i32 = 0 };
/// Holds one axis's current value and its range.
pub const AxisState = struct { value: i32 = 0, range: AxisRange = .{} };
/// Names an evdev axis and whether it reports right or down as negative.
pub const Axis = struct { code: u16, invert: bool = false };

/// Names a device's stick axes and the key codes their directions emit.
pub const Layout = struct {
    left_x: Axis,
    left_y: Axis,
    right_x: Axis,
    right_y: Axis,
    keys: config.StickKeys,

    /// Lists the axes in `SourceState.sticks` order: left X, left Y, right X, right Y.
    pub fn axes(self: Layout) [4]Axis {
        return .{ self.left_x, self.left_y, self.right_x, self.right_y };
    }

    /// Returns the up-or-left and down-or-right codes of axis `index` in `axes` order.
    pub fn directionKeys(self: Layout, index: usize) struct { neg: u16, pos: u16 } {
        const stick = if (index < 2) self.keys.left else self.keys.right;
        return if (index % 2 == 0) .{ .neg = stick.left, .pos = stick.right } else .{ .neg = stick.up, .pos = stick.down };
    }
};

/// Full deflection after scaling.
const full = 32767;
/// Positions within 12% of centre read as centred.
const dead_zone = 3932;
/// A direction presses at 50% of travel.
const press = 16384;
/// A held direction releases below 35% of travel.
const release = 11469;

/// Scales `state` to +-32767 with right and down positive, reading 0 inside the dead zone.
pub fn scale(state: AxisState, invert: bool) i16 {
    const min: i64 = state.range.min;
    const max: i64 = state.range.max;
    if (max <= min) return 0;
    const offset = 2 * @as(i64, state.value) - (min + max);
    const scaled = std.math.clamp(@divTrunc(offset * full, max - min), -full, full);
    if (@abs(scaled) < dead_zone) return 0;
    return @intCast(if (invert) -scaled else scaled);
}

/// Returns the direction a scaled position holds (-1, 0 or +1), given the direction it held before.
pub fn direction(position: i16, previous: i2) i2 {
    if (position <= -@as(i16, if (previous < 0) release else press)) return -1;
    if (position >= @as(i16, if (previous > 0) release else press)) return 1;
    return 0;
}
