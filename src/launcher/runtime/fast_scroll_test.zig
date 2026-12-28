//! Exercises fast scroll behavior and regression cases.

const subject = @import("fast_scroll.zig");
const Direction = subject.Direction;
const QUIET_DEBOUNCE_NS = subject.QUIET_DEBOUNCE_NS;
const State = subject.State;
const shouldRequestArt = subject.shouldRequestArt;

const std = @import("std");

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

test "entry records horizontal directions" {
    var state = State{};

    state.enter(1_000, .left);
    try std.testing.expectEqual(Direction.left, state.direction.?);
    state.enter(2_000, .right);
    try std.testing.expectEqual(Direction.right, state.direction.?);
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

test "art loading waits for quiet time unless pixels are cached" {
    var state = State{};
    state.enter(0, .down);

    try std.testing.expect(state.allowsArtLoad(true));
    try std.testing.expect(!state.allowsArtLoad(false));

    try std.testing.expect(state.settle(QUIET_DEBOUNCE_NS));
    try std.testing.expect(state.allowsArtLoad(false));
}

test "art requests defer misses and resume after the quiet deadline" {
    var state = State{};
    state.enter(0, .down);

    try std.testing.expect(!shouldRequestArt(state, false, 10, 4, 10, 3));
    try std.testing.expect(shouldRequestArt(state, true, 10, 4, 10, 3));

    try std.testing.expect(state.settle(QUIET_DEBOUNCE_NS));
    try std.testing.expect(shouldRequestArt(state, false, 10, 4, 10, 3));
    try std.testing.expect(!shouldRequestArt(state, false, 10, 4, 10, 4));
}
