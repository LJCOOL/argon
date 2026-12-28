//! Provides the monotonic video clock with a test override.

const std = @import("std");
const shared_clock = @import("clock");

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

/// One 60 Hz frame period; a recorded menu frame advances UI time by exactly this.
pub const FRAME_NS: u64 = 16_666_667;

/// Simulated UI time while a recording captures an in-game menu; null otherwise. Main thread only.
var menu_record_ns: ?u64 = null;

/// Advances simulated menu time by one fixed frame while `recording_menu`, starting from the
/// monotonic clock; otherwise returns `nowNs` to monotonic time. Call once per runner loop.
pub fn stepMenuRecordClock(recording_menu: bool) void {
    if (!recording_menu) {
        menu_record_ns = null;
        return;
    }
    menu_record_ns = if (menu_record_ns) |t| t + FRAME_NS else shared_clock.monotonicNs();
}

/// Returns monotonic nanoseconds, the simulated menu time while recording a menu, or the
/// test override when one is set.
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
    if (menu_record_ns) |value| return value;
    return shared_clock.monotonicNs();
}
