//! Exercises marquee behavior and regression cases.

const subject = @import("marquee.zig");
const MARQUEE_SPEED = subject.MARQUEE_SPEED;
const computeMarqueeOffset = subject.computeMarqueeOffset;
const computeMarqueeOffsetScaled = subject.computeMarqueeOffsetScaled;

const std = @import("std");

test "computeMarqueeOffset: text fits viewport returns 0" {
    const result = computeMarqueeOffset(100.0, 200.0, 0, 1_000_000_000);
    try std.testing.expectEqual(@as(f64, 0.0), result);
}

test "computeMarqueeOffset: pause at start" {
    const result = computeMarqueeOffset(300.0, 100.0, 0, 500_000_000);
    try std.testing.expectEqual(@as(f64, 0.0), result);
}

test "computeMarqueeOffset: scrolling phase" {
    const scroll_distance = 200.0;
    const scroll_time_ns: i64 = @intFromFloat(scroll_distance / MARQUEE_SPEED * 1_000_000_000.0);
    const elapsed = 1_000_000_000 + scroll_time_ns / 2;
    const result = computeMarqueeOffset(300.0, 100.0, 0, elapsed);
    try std.testing.expect(result > 95.0 and result < 105.0);
}

test "computeMarqueeOffset: pause at end" {
    const scroll_distance = 200.0;
    const scroll_time_ns: i64 = @intFromFloat(scroll_distance / MARQUEE_SPEED * 1_000_000_000.0);
    const elapsed = 1_000_000_000 + scroll_time_ns + 1;
    const result = computeMarqueeOffset(300.0, 100.0, 0, elapsed);
    try std.testing.expectEqual(scroll_distance, result);
}

test "computeMarqueeOffset: wraps after full cycle" {
    const scroll_distance = 200.0;
    const scroll_time_ns: i64 = @intFromFloat(scroll_distance / MARQUEE_SPEED * 1_000_000_000.0);
    const cycle_ns = scroll_time_ns + 2_000_000_000;
    const elapsed = cycle_ns + 1;
    const result = computeMarqueeOffset(300.0, 100.0, 0, elapsed);
    try std.testing.expectEqual(@as(f64, 0.0), result);
}

test "scaled marquee speed follows selected UI scale" {
    const offset = computeMarqueeOffsetScaled(500.0, 100.0, 0, 1_500_000_000, 3);
    try std.testing.expectApproxEqAbs(90.0, offset, 0.001);
}
