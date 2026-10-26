//! Converts a latency target into audio device period sizing.

const std = @import("std");

/// Fixed count of periods the device ring holds.
pub const ring_periods: u32 = 4;

/// Period sizing: samples per period and ring period count.
pub const Periods = struct { pt_num: u32, frm_num: u32 };

/// Maps latency to four periods, each a power-of-two floor of latency / 4 samples.
pub fn periodsForLatency(sample_rate: u32, latency_ms: u32) Periods {
    const total: u64 = @as(u64, sample_rate) * latency_ms / 1000;
    const per_period: u32 = @intCast(@min(@max(total / ring_periods, 1), std.math.maxInt(u32)));
    return .{ .pt_num = std.math.floorPowerOfTwo(u32, per_period), .frm_num = ring_periods };
}

/// Returns microseconds that `bytes` span at `byte_rate`, capped at 100 ms; zero without a rate.
pub fn pacingUs(bytes: u64, byte_rate: u64) u64 {
    if (byte_rate == 0) return 0;
    return @min(bytes * 1_000_000 / byte_rate, 100_000);
}
