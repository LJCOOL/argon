const std = @import("std");
const audio_periods = @import("audio_periods.zig");

fn expectPeriods(rate: u32, ms: u32, pt: u32) !void {
    const p = audio_periods.periodsForLatency(rate, ms);
    try std.testing.expectEqual(pt, p.pt_num);
    try std.testing.expectEqual(@as(u32, 4), p.frm_num);
}

test "48 kHz at 43 ms yields 512 by 4" {
    try expectPeriods(48000, 43, 512);
}

test "48 kHz at 41 ms yields 256 by 4" {
    try expectPeriods(48000, 41, 256);
}

test "zero rate or latency clamps to one sample" {
    try expectPeriods(0, 43, 1);
    try expectPeriods(48000, 0, 1);
}

test "large latency stays finite" {
    try expectPeriods(48000, 10_000_000, 67108864);
    try expectPeriods(std.math.maxInt(u32), std.math.maxInt(u32), 1 << 31);
}
