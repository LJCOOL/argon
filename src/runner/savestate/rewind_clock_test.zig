//! Exercises rewind play-time counting and age text.

const subject = @import("rewind_clock.zig");
const std = @import("std");

const PlayClock = subject.PlayClock;
const ms = std.time.ns_per_ms;
const s = std.time.ns_per_s;

/// A nonzero start, as the monotonic clock never begins at a game's launch.
const t0: u64 = 500 * s;

test "a rewind state is due after 30 seconds of play and again 30 seconds later" {
    var clock = PlayClock.init(null, null);
    try std.testing.expect(!clock.tick(t0));
    try std.testing.expect(!clock.tick(t0 + 29_900 * ms));
    try std.testing.expect(clock.tick(t0 + 30 * s));
    try std.testing.expect(!clock.tick(t0 + 30 * s + 16 * ms));
    try std.testing.expect(!clock.tick(t0 + 59_900 * ms));
    try std.testing.expect(clock.tick(t0 + 60 * s));
    try std.testing.expectEqual(@as(u64, 60_000), clock.playMs());
}

test "paused time adds nothing to play time or the interval" {
    var clock = PlayClock.init(null, null);
    _ = clock.tick(t0);
    _ = clock.tick(t0 + 10 * s);
    clock.pause();
    try std.testing.expect(!clock.tick(t0 + 500 * s));
    try std.testing.expectEqual(@as(u64, 10_000), clock.playMs());
    try std.testing.expect(!clock.tick(t0 + 519 * s));
    try std.testing.expect(clock.tick(t0 + 520 * s));
}

test "restarting the interval delays the next state without changing play time" {
    var clock = PlayClock.init(null, null);
    _ = clock.tick(t0);
    _ = clock.tick(t0 + 25 * s);
    clock.restartInterval();
    try std.testing.expectEqual(@as(u64, 25_000), clock.playMs());
    try std.testing.expect(!clock.tick(t0 + 54 * s));
    try std.testing.expect(clock.tick(t0 + 55 * s));
    try std.testing.expectEqual(@as(u64, 55_000), clock.playMs());
}

test "play time starts at the larger of the saved value and the newest state" {
    try std.testing.expectEqual(@as(u64, 0), PlayClock.init(null, null).playMs());
    try std.testing.expectEqual(@as(u64, 90_000), PlayClock.init(null, 90_000).playMs());
    try std.testing.expectEqual(@as(u64, 90_000), PlayClock.init(10, 90_000).playMs());
    try std.testing.expectEqual(@as(u64, 120_000), PlayClock.init(120_000, 90_000).playMs());
}

test "sub-millisecond frames are not lost from play time" {
    var clock = PlayClock.init(null, null);
    var now: u64 = t0;
    _ = clock.tick(now);
    for (0..1000) |_| {
        now += 1_500_000;
        _ = clock.tick(now);
    }
    try std.testing.expectEqual(@as(u64, 1500), clock.playMs());
}

fn expectAge(expected: []const u8, age_ms: u64) !void {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings(expected, subject.ageText(&buf, age_ms));
}

test "age text rounds down to whole seconds" {
    try expectAge("JUST NOW", 0);
    try expectAge("JUST NOW", 999);
    try expectAge("1 SECOND AGO", 1_000);
    try expectAge("20 SECONDS AGO", 20_900);
    try expectAge("59 SECONDS AGO", 59_999);
    try expectAge("1 MIN 0 SEC AGO", 60_000);
    try expectAge("1 MIN 20 SEC AGO", 80_000);
}

test "age text fits the title buffer at the largest age" {
    var buf: [32]u8 = undefined;
    try std.testing.expect(std.mem.endsWith(u8, subject.ageText(&buf, std.math.maxInt(u64)), " SEC AGO"));
}
