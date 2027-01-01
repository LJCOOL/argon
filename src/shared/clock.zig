//! Reads the monotonic clock for pacing, animation, and timing logs.
const std = @import("std");
const linux = std.os.linux;

/// Returns nanoseconds from the monotonic clock as an unsigned value.
pub fn monotonicNs() u64 {
    return @intCast(monotonicNsSigned());
}

/// Returns nanoseconds from the monotonic clock as a signed value.
pub fn monotonicNsSigned() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}
