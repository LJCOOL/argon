//! Reads the monotonic clock for runner pacing and timing logs.
const std = @import("std");
const linux = std.os.linux;

/// Returns nanoseconds from the monotonic clock.
pub fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}
