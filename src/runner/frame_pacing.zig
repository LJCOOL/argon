//! Sleeps and spins until a frame deadline and advances it.
const std = @import("std");
const linux = std.os.linux;
const monotonicNs = @import("clock.zig").monotonicNs;

const SPIN_NS: u64 = 2_000_000;

/// Waits for the deadline, advances it by one step, and resynchronises when more than a step late.
pub fn pace(deadline_ns: *u64, step_ns: u64) void {
    if (monotonicNs() < deadline_ns.*) {
        const remain_ns = deadline_ns.* -| monotonicNs();
        if (remain_ns > SPIN_NS) {
            const sleep_ns = remain_ns - SPIN_NS;
            const sleep_ts: linux.timespec = .{
                .sec = @intCast(sleep_ns / 1_000_000_000),
                .nsec = @intCast(sleep_ns % 1_000_000_000),
            };
            _ = linux.clock_nanosleep(.MONOTONIC, .{ .ABSTIME = false }, &sleep_ts, null);
        }
        while (monotonicNs() < deadline_ns.*) std.atomic.spinLoopHint();
    }
    deadline_ns.* += step_ns;
    const after_ns = monotonicNs();
    if (after_ns > deadline_ns.* + step_ns) deadline_ns.* = after_ns + step_ns;
}
