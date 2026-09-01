//! Tracks quiet debounce for rapid launcher navigation.

const std = @import("std");

/// Sets the quiet interval used to leave rapid-navigation mode.
pub const QUIET_DEBOUNCE_NS: i64 = 200_000_000;

/// Identifies the most recent rapid-navigation direction.
pub const Direction = enum { up, down };

/// Owns fast-mode state without clocks, allocation, or event dispatch.
pub const State = struct {
    active: bool = false,
    quiet_deadline_ns: i64 = 0,
    direction: ?Direction = null,

    /// Enters or rearms fast mode at a monotonic timestamp.
    pub fn enter(self: *State, now_ns: i64, direction: Direction) void {
        self.active = true;
        self.quiet_deadline_ns = now_ns + QUIET_DEBOUNCE_NS;
        self.direction = direction;
    }

    /// Returns true once, when quiet time has elapsed.
    pub fn settle(self: *State, now_ns: i64) bool {
        if (!self.active or now_ns < self.quiet_deadline_ns) return false;
        self.active = false;
        self.direction = null;
        return true;
    }

    /// Clears rapid-navigation state after screen or input transitions.
    pub fn reset(self: *State) void {
        self.* = .{};
    }
};

test "idle navigation does not settle or enter" {
    var state = State{};

    try std.testing.expect(!state.settle(0));
    try std.testing.expect(!state.active);
}

test "entry records direction and establishes one quiet deadline" {
    var state = State{};

    state.enter(1_000, .up);

    try std.testing.expect(state.active);
    try std.testing.expectEqual(@as(i64, 1_000 + QUIET_DEBOUNCE_NS), state.quiet_deadline_ns);
    try std.testing.expectEqual(Direction.up, state.direction.?);
}

test "repeated entry rearms the same deadline" {
    var state = State{};

    state.enter(0, .down);
    state.enter(100_000_000, .down);

    try std.testing.expectEqual(@as(i64, 100_000_000 + QUIET_DEBOUNCE_NS), state.quiet_deadline_ns);
    try std.testing.expectEqual(Direction.down, state.direction.?);
}

test "exactly before the deadline remains active" {
    var state = State{};
    state.enter(0, .up);

    try std.testing.expect(!state.settle(QUIET_DEBOUNCE_NS - 1));
    try std.testing.expect(state.active);
}

test "exactly at the deadline settles once" {
    var state = State{};
    state.enter(0, .up);

    try std.testing.expect(state.settle(QUIET_DEBOUNCE_NS));
    try std.testing.expect(!state.active);
    try std.testing.expect(state.direction == null);
    try std.testing.expect(!state.settle(QUIET_DEBOUNCE_NS + 1));
}

test "after the deadline settles once" {
    var state = State{};
    state.enter(10, .down);

    try std.testing.expect(state.settle(10 + QUIET_DEBOUNCE_NS + 1));
    try std.testing.expect(!state.settle(10 + QUIET_DEBOUNCE_NS + 2));
}

test "release followed by quiet settling keeps one transition" {
    var state = State{};
    state.enter(0, .down);
    state.reset();

    try std.testing.expect(!state.settle(QUIET_DEBOUNCE_NS));
    state.enter(1, .down);
    try std.testing.expect(state.settle(1 + QUIET_DEBOUNCE_NS));
}

test "direction reversal rearms and records the new direction" {
    var state = State{};
    state.enter(0, .down);
    state.enter(50, .up);

    try std.testing.expectEqual(Direction.up, state.direction.?);
    try std.testing.expect(!state.settle(50 + QUIET_DEBOUNCE_NS - 1));
    try std.testing.expect(state.settle(50 + QUIET_DEBOUNCE_NS));
}

test "reset clears active deadline and direction" {
    var state = State{};
    state.enter(0, .up);
    state.reset();

    try std.testing.expect(!state.active);
    try std.testing.expectEqual(@as(i64, 0), state.quiet_deadline_ns);
    try std.testing.expect(state.direction == null);
}
