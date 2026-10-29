//! Verifies the shared monotonic clock helpers.
const std = @import("std");
const clock = @import("clock");

test "monotonicNs never decreases" {
    const a = clock.monotonicNs();
    const b = clock.monotonicNs();
    try std.testing.expect(b >= a);
}

test "signed matches unsigned within one second" {
    const unsigned = clock.monotonicNs();
    const signed = clock.monotonicNsSigned();
    const diff: u64 = @abs(signed - @as(i64, @intCast(unsigned)));
    try std.testing.expect(diff < 1_000_000_000);
}
