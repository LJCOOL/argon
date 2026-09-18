//! Provides atomic audio performance counters and snapshots.
const std = @import("std");

const AtomicU64 = if (@sizeOf(usize) >= @sizeOf(u64)) std.atomic.Value(u64) else struct {
    raw: u64 = 0,
    lock: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    fn init(value: u64) @This() {
        return .{ .raw = value };
    }

    fn acquireLock(self: *@This()) void {
        while (self.lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }

    fn releaseLock(self: *@This()) void {
        self.lock.store(0, .release);
    }

    fn load(self: *const @This(), comptime _: std.builtin.AtomicOrder) u64 {
        const mutable = @constCast(self);
        mutable.acquireLock();
        defer mutable.releaseLock();
        return mutable.raw;
    }

    fn store(self: *@This(), value: u64, comptime _: std.builtin.AtomicOrder) void {
        self.acquireLock();
        defer self.releaseLock();
        self.raw = value;
    }

    fn fetchAdd(self: *@This(), value: u64, comptime _: std.builtin.AtomicOrder) u64 {
        self.acquireLock();
        defer self.releaseLock();
        const previous = self.raw;
        self.raw +%= value;
        return previous;
    }
};

/// Stores an atomic audio diagnostic snapshot.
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
    dropped_frames: AtomicU64 = AtomicU64.init(0),
    /// Atomically counts writer periods that emitted unintentional silence.
    underrun_periods: AtomicU64 = AtomicU64.init(0),
    /// Atomically counts failed hardware audio sends.
    send_failures: AtomicU64 = AtomicU64.init(0),

    /// Clears all audio diagnostic counters.
    pub fn reset(self: *Counters) void {
        self.dropped_frames.store(0, .release);
        self.underrun_periods.store(0, .release);
        self.send_failures.store(0, .release);
    }

    /// Adds rejected audio frames to the drop counter.
    pub fn noteDroppedFrames(self: *Counters, frames: u64) void {
        _ = self.dropped_frames.fetchAdd(frames, .monotonic);
    }

    /// Records one writer period of unintentional silence.
    pub fn noteUnderrunPeriod(self: *Counters) void {
        _ = self.underrun_periods.fetchAdd(1, .monotonic);
    }

    /// Records one failed hardware audio send.
    pub fn noteSendFailure(self: *Counters) void {
        _ = self.send_failures.fetchAdd(1, .monotonic);
    }

    /// Reads a consistent diagnostic snapshot from the atomic counters.
    pub fn snapshot(self: *const Counters) Snapshot {
        return .{
            .dropped_frames = self.dropped_frames.load(.acquire),
            .underrun_periods = self.underrun_periods.load(.acquire),
            .send_failures = self.send_failures.load(.acquire),
        };
    }
};

test "atomic audio counters record and reset" {
    var counters: Counters = .{};
    counters.noteDroppedFrames(64);
    counters.noteUnderrunPeriod();
    counters.noteSendFailure();
    try std.testing.expectEqual(Snapshot{
        .dropped_frames = 64,
        .underrun_periods = 1,
        .send_failures = 1,
    }, counters.snapshot());
    counters.reset();
    try std.testing.expectEqual(Snapshot{}, counters.snapshot());
}

test "audio counter subtraction saturates after a reset" {
    const before = Snapshot{
        .dropped_frames = 64,
        .underrun_periods = 4,
        .send_failures = 8,
    };
    const after = Snapshot{
        .dropped_frames = 96,
        .underrun_periods = 9,
        .send_failures = 12,
    };
    try std.testing.expectEqual(Snapshot{
        .dropped_frames = 32,
        .underrun_periods = 5,
        .send_failures = 4,
    }, Snapshot.subtract(after, before));
    try std.testing.expectEqual(Snapshot{}, Snapshot.subtract(.{}, before));
}
