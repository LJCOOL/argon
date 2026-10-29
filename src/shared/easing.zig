//! Provides unclamped cubic easing curves for animation progress.

/// Maps progress to ease-in using value cubed; assumes a float type and input in [0, 1].
pub inline fn easeInCubic(value: anytype) @TypeOf(value) {
    return value * value * value;
}

/// Maps progress to ease-out as one minus the inverse cubed; assumes a float input in [0, 1].
pub inline fn easeOutCubic(value: anytype) @TypeOf(value) {
    const inverse = 1.0 - value;
    return 1.0 - inverse * inverse * inverse;
}
