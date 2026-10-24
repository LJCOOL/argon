//! Provides lock-free audio performance counters and snapshots.
const std = @import("std");

/// Counter cell sized for lock-free atomics on the 32-bit target; wraps at 2^32.
const AtomicCount = std.atomic.Value(u32);

/// Stores audio diagnostic counts widened from the 32-bit counters.
pub const Snapshot = struct {
    /// Counts audio frames rejected by the ring buffer.
    dropped_frames: u64 = 0,
    /// Counts writer periods that emitted unintentional silence.
    underrun_periods: u64 = 0,
    /// Counts failed hardware audio sends.
    send_failures: u64 = 0,

    /// Returns a saturating delta between two counter snapshots.
    pub fn subtract(after: Snapshot, before: Snapshot) Snapshot {
        return .{
            .dropped_frames = after.dropped_frames -| before.dropped_frames,
            .underrun_periods = after.underrun_periods -| before.underrun_periods,
            .send_failures = after.send_failures -| before.send_failures,
        };
    }
};

/// Owns the atomic counters shared by audio producers and diagnostics.
pub const Counters = struct {
    /// Atomically counts audio frames rejected by the ring buffer.
    dropped_frames: AtomicCount = AtomicCount.init(0),
    /// Atomically counts writer periods that emitted unintentional silence.
    underrun_periods: AtomicCount = AtomicCount.init(0),
    /// Atomically counts failed hardware audio sends.
    send_failures: AtomicCount = AtomicCount.init(0),

    /// Clears all audio diagnostic counters.
    pub fn reset(self: *Counters) void {
        self.dropped_frames.store(0, .release);
        self.underrun_periods.store(0, .release);
        self.send_failures.store(0, .release);
    }

    /// Adds rejected audio frames to the drop counter.
    pub fn noteDroppedFrames(self: *Counters, frames: u64) void {
        _ = self.dropped_frames.fetchAdd(@truncate(frames), .monotonic);
    }

    /// Records one writer period of unintentional silence.
    pub fn noteUnderrunPeriod(self: *Counters) void {
        _ = self.underrun_periods.fetchAdd(1, .monotonic);
    }

    /// Records one failed hardware audio send.
    pub fn noteSendFailure(self: *Counters) void {
        _ = self.send_failures.fetchAdd(1, .monotonic);
    }

    /// Reads each counter atomically; the three reads are not one instant and may skew slightly.
    pub fn snapshot(self: *const Counters) Snapshot {
        return .{
            .dropped_frames = self.dropped_frames.load(.acquire),
            .underrun_periods = self.underrun_periods.load(.acquire),
            .send_failures = self.send_failures.load(.acquire),
        };
    }
};
