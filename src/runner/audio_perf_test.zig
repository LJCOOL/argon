//! Exercises audio perf behavior and regression cases.

const subject = @import("audio_perf.zig");
const Counters = subject.Counters;
const Snapshot = subject.Snapshot;
const std = @import("std");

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

test "counters wrap at 32 bits without spinning" {
    var counters: Counters = .{};
    counters.noteDroppedFrames(std.math.maxInt(u32));
    counters.noteDroppedFrames(2);
    try std.testing.expectEqual(@as(u64, 1), counters.snapshot().dropped_frames);
}

test "counters accumulate across threads" {
    var counters: Counters = .{};
    const Worker = struct {
        fn run(c: *Counters) void {
            for (0..1000) |_| c.noteUnderrunPeriod();
        }
    };
    var threads: [4]std.Thread = undefined;
    for (&threads) |*t| t.* = try std.Thread.spawn(.{}, Worker.run, .{&counters});
    for (threads) |t| t.join();
    try std.testing.expectEqual(@as(u64, 4000), counters.snapshot().underrun_periods);
}
