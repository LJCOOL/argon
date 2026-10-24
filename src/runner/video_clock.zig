//! Provides the monotonic video clock with a test override.

const std = @import("std");
const linux = std.os.linux;

/// Overrides the clock for tests; production leaves it unset. Main thread only.
pub const TestClock = struct {
    /// Fixed value returned when set.
    now_ns: ?u64 = null,
    /// Counts overridden reads.
    calls: u32 = 0,
    /// Values returned in order when set.
    sequence: ?[]const u64 = null,
    /// Next sequence position.
    sequence_index: usize = 0,
};

/// Process singleton read by `nowNs`; tests set it.
pub var test_clock: TestClock = .{};

/// Returns monotonic nanoseconds, or the test override when one is set.
pub fn nowNs() u64 {
    if (test_clock.sequence) |sequence| {
        std.debug.assert(test_clock.sequence_index < sequence.len);
        const value = sequence[test_clock.sequence_index];
        test_clock.sequence_index += 1;
        test_clock.calls += 1;
        return value;
    }
    if (test_clock.now_ns) |value| {
        test_clock.calls += 1;
        return value;
    }
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}
