//! Computes horizontal offsets for overflowing labels.

const std = @import("std");

/// Sets marquee speed in pixels.
pub const MARQUEE_SPEED: f64 = 120.0;
/// Sets leading and trailing pause duration.
pub const MARQUEE_PAUSE_NS: i64 = 1_000_000_000;

/// Returns offset; fitting text returns zero.
pub fn computeMarqueeOffset(text_width: f64, viewport_width: f64, start_ns: i64, now_ns: i64) f64 {
    return computeMarqueeOffsetScaled(text_width, viewport_width, start_ns, now_ns, 2);
}

/// Uses a constant design-space speed of 60 units per second.
pub fn computeMarqueeOffsetScaled(text_width: f64, viewport_width: f64, start_ns: i64, now_ns: i64, scale: u8) f64 {
    if (text_width <= viewport_width) return 0.0;

    const speed = 60.0 * @as(f64, @floatFromInt(scale));
    const scroll_distance = text_width - viewport_width;
    const scroll_time_ns = @as(i64, @intFromFloat(scroll_distance / speed * 1_000_000_000.0));
    const cycle_ns = scroll_time_ns + 2 * MARQUEE_PAUSE_NS;
    const elapsed = @mod(now_ns - start_ns, cycle_ns);

    if (elapsed < MARQUEE_PAUSE_NS) {
        return 0.0;
    }
    if (elapsed < MARQUEE_PAUSE_NS + scroll_time_ns) {
        const scroll_ns = elapsed - MARQUEE_PAUSE_NS;
        return @as(f64, @floatFromInt(scroll_ns)) / 1_000_000_000.0 * speed;
    }

    return scroll_distance;
}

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
