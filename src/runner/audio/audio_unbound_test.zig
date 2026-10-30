//! Verifies libretro audio callbacks ignore calls made while no state is bound.

const subject = @import("audio.zig");
const std = @import("std");

test "audio callbacks without a bound state leave state untouched" {
    var state: subject.State = .{};
    subject.bind(&state);
    subject.unbind();
    const before = state.performance_counters.snapshot();
    const samples = [_]i16{ 1, 2, 3, 4 };

    subject.audioSampleCallback(1, 2);
    try std.testing.expectEqual(@as(usize, 2), subject.audioSampleBatchCallback(&samples, 2));
    subject.setFastForwardMute(true);
    subject.ffRingFlush();

    try std.testing.expectEqual(@as(usize, 0), state.single_accum_frames);
    try std.testing.expect(!state.ff_mute.load(.acquire));
    try std.testing.expect(!state.ff_flush_requested.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), state.ring_head.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), state.ring_tail.load(.acquire));
    try std.testing.expect(state.writer_thread == null);
    try std.testing.expectEqual(before, state.performance_counters.snapshot());
    try std.testing.expectEqual(before, subject.performanceStats());
}

test "ensurePrimed joins an async prime so no thread stays pending" {
    subject.primeAsync(48000);
    _ = subject.ensurePrimed();
    try std.testing.expect(!subject.primePending());
    _ = subject.ensurePrimed();
    try std.testing.expect(!subject.primePending());
}

test "setSourceRate retargets the bound state and ignores zero" {
    var state: subject.State = .{};
    subject.bind(&state);
    defer subject.unbind();
    subject.setSourceRate(22050);
    try std.testing.expectEqual(@as(u32, 22050), state.source_rate.load(.acquire));
    subject.setSourceRate(0);
    try std.testing.expectEqual(@as(u32, 22050), state.source_rate.load(.acquire));
}
