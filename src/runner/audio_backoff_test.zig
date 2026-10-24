//! Exercises the audio writer retry backoff policy.

const std = @import("std");
const subject = @import("audio_backoff.zig");

test "delay is zero without failures and doubles to a cap" {
    try std.testing.expectEqual(@as(u32, 0), subject.delayUs(0, 10_666));
    try std.testing.expectEqual(@as(u32, 10_666), subject.delayUs(1, 10_666));
    try std.testing.expectEqual(@as(u32, 21_332), subject.delayUs(2, 10_666));
    try std.testing.expectEqual(@as(u32, 10_666 * 16), subject.delayUs(5, 10_666));
    try std.testing.expectEqual(@as(u32, 10_666 * 16), subject.delayUs(std.math.maxInt(u32), 10_666));
}

test "logging is rate limited" {
    try std.testing.expect(!subject.shouldLog(0));
    try std.testing.expect(subject.shouldLog(1));
    try std.testing.expect(!subject.shouldLog(2));
    try std.testing.expect(subject.shouldLog(64));
    try std.testing.expect(!subject.shouldLog(65));
}

test "plan maps outcomes to sleep, counter, and log" {
    try std.testing.expectEqual(subject.Plan{ .failures = 0, .sleep_us = 0, .log = false }, subject.plan(.sent, 7, 100));
    try std.testing.expectEqual(subject.Plan{ .failures = 0, .sleep_us = 100, .log = false }, subject.plan(.muted, 7, 100));
    try std.testing.expectEqual(subject.Plan{ .failures = 1, .sleep_us = 100, .log = true }, subject.plan(.failed, 0, 100));
    try std.testing.expectEqual(subject.Plan{ .failures = 4, .sleep_us = 800, .log = false }, subject.plan(.failed, 3, 100));
    try std.testing.expectEqual(subject.Plan{ .failures = 64, .sleep_us = 1600, .log = true }, subject.plan(.failed, 63, 100));
}
