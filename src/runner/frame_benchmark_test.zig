//! Exercises frame benchmark behavior and regression cases.

const subject = @import("frame_benchmark.zig");
const Event = subject.Event;
const TimingSummary = subject.TimingSummary;
const Window = subject.Window;
const formatLog = subject.formatLog;
const measured_frames = subject.measured_frames;
const warmup_frames = subject.warmup_frames;
const std = @import("std");

test "fixed benchmark window discards warmup and summarizes measured frames" {
    var window = Window{};
    var warmup_events: usize = 0;
    for (0..warmup_frames) |index| {
        const event = window.record(@intCast(index), 1_000);
        switch (event) {
            .none => {},
            .warmup_complete => warmup_events += 1,
            .complete => return error.UnexpectedCompletion,
        }
    }
    try std.testing.expectEqual(@as(usize, 1), warmup_events);
    try std.testing.expectEqual(@as(?u2, null), window.hashSlotForNextFrame());

    var completed: ?TimingSummary = null;
    for (1..measured_frames + 1) |value| {
        if (window.hashSlotForNextFrame()) |slot| {
            const expected: u2 = switch (value) {
                600 => 0,
                1200 => 1,
                1800 => 2,
                else => return error.UnexpectedHashCheckpoint,
            };
            try std.testing.expectEqual(expected, slot);
        }
        const event = window.record(@intCast(value), 1_000);
        switch (event) {
            .none, .warmup_complete => {},
            .complete => |summary| completed = summary,
        }
    }

    try std.testing.expect(window.finished());
    try std.testing.expectEqual(@as(u32, measured_frames), completed.?.count);
    try std.testing.expectEqual(@as(u64, 900), completed.?.mean_ns);
    try std.testing.expectEqual(@as(u64, 1_710), completed.?.p95_ns);
    try std.testing.expectEqual(@as(u64, 1_782), completed.?.p99_ns);
    try std.testing.expectEqual(@as(u64, 1_800), completed.?.max_ns);
    try std.testing.expectEqual(@as(u32, 800), completed.?.over_budget);
    try std.testing.expectEqual(@as(?u2, null), window.hashSlotForNextFrame());
    try std.testing.expectEqual(Event.none, window.record(99_999, 1));
}

test "benchmark formatter emits bounded machine-readable diagnostics" {
    var buffer: [512]u8 = undefined;
    const line = formatLog(&buffer, "fixture", 16_666_000, .{
        .count = 1_800,
        .mean_ns = 1_000,
        .p95_ns = 2_000,
        .p99_ns = 3_000,
        .max_ns = 4_000,
        .over_budget = 4,
    }, .{
        .hashes = .{ 0x11, 0x22, 0x33 },
        .audio_dropped_frames = 0,
        .audio_underrun_periods = 0,
        .audio_send_failures = 0,
        .raw_captures = 0,
        .raw_capture_ns = 0,
    });
    try std.testing.expectEqualStrings(
        "ds_bench: label=fixture valid=1 frames=1800 mean_us=1 p95_us=2 p99_us=3 max_us=4 budget_us=16666 over_budget=4/1800 hash_600=0000000000000011 hash_1200=0000000000000022 hash_1800=0000000000000033 audio_dropped_frames=0 audio_underrun_periods=0 audio_send_failures=0 raw_captures=0 raw_capture_ns=0",
        line,
    );
}

test "benchmark formatter marks missing hashes and faults invalid" {
    var buffer: [512]u8 = undefined;
    const line = formatLog(&buffer, "fixture", 16_666_000, .{
        .count = 1_800,
        .mean_ns = 1_000,
        .p95_ns = 2_000,
        .p99_ns = 3_000,
        .max_ns = 4_000,
        .over_budget = 0,
    }, .{
        .hashes = .{ 0xabcdef, null, 0x10 },
        .audio_dropped_frames = 1,
        .audio_underrun_periods = 0,
        .audio_send_failures = 0,
        .raw_captures = 0,
        .raw_capture_ns = 0,
    });
    try std.testing.expect(std.mem.indexOf(u8, line, "valid=0") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "hash_600=0000000000abcdef") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "hash_1200=missing") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "hash_1800=0000000000000010") != null);
}
