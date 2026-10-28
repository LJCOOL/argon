//! Formats the periodic frame performance log line.

const std = @import("std");

/// Carries a 600-frame performance log window.
pub const FramePerformanceLog = struct {
    /// Gives mean frame time in microseconds.
    avg_us: u64,
    /// Gives the slowest frame in microseconds.
    max_us: u64,
    /// Gives the frame budget in microseconds.
    budget_us: u64,
    /// Counts frames over budget.
    over_budget: u32,
    /// Counts skipped frames.
    skip_frames: u32,
    /// Gives mean blit time in microseconds.
    blit_avg_us: u64,
    /// Gives mean scaling time in microseconds.
    scale_avg_us: u64,
    /// Gives mean page-pan time in microseconds.
    pan_avg_us: u64,
    /// Counts panned frames.
    pan_frames: u32,
    /// Gives mean frame period in microseconds.
    period_avg_us: u64,
    /// Selects the profiling log format.
    profile_enabled: bool,
    /// Counts successful raw snapshots in this performance-log window.
    raw_captures: u64 = 0,
    /// Gives mean raw capture time in microseconds.
    raw_capture_avg_us: u64 = 0,
    /// Gives mean submission time in microseconds.
    submission_avg_us: u64 = 0,
    /// Gives mean GPU job time per pan in microseconds.
    gpu_avg_us: u64 = 0,
    /// Gives mean page-flip call time per pan in microseconds.
    flip_avg_us: u64 = 0,
    /// Gives mean frame lease acquisition time in microseconds.
    lease_avg_us: u64 = 0,
};

/// Formats one 600-frame performance log line.
pub fn formatFramePerformanceLog(buffer: []u8, stats: FramePerformanceLog) []const u8 {
    if (stats.profile_enabled) {
        return std.fmt.bufPrint(buffer, "frame: avg_us={d} max_us={d} budget_us={d} over_budget={d}/600 skip_frames={d}/600 blit_avg_us={d} scale_avg_us={d} pan_avg_us={d} pan_frames={d} period_avg_us={d} raw_captures={d} raw_capture_avg_us={d} submission_avg_us={d} gpu_avg_us={d} flip_avg_us={d} lease_avg_us={d}", .{ stats.avg_us, stats.max_us, stats.budget_us, stats.over_budget, stats.skip_frames, stats.blit_avg_us, stats.scale_avg_us, stats.pan_avg_us, stats.pan_frames, stats.period_avg_us, stats.raw_captures, stats.raw_capture_avg_us, stats.submission_avg_us, stats.gpu_avg_us, stats.flip_avg_us, stats.lease_avg_us }) catch "frame: stats";
    }
    return std.fmt.bufPrint(buffer, "frame: avg_us={d} max_us={d} budget_us={d} over_budget={d}/600 skip_frames={d}/600 blit_avg_us={d} scale_avg_us={d} pan_avg_us={d} pan_frames={d} period_avg_us={d} raw_captures={d} raw_capture_avg_us={d} gpu_avg_us={d} flip_avg_us={d} lease_avg_us={d}", .{ stats.avg_us, stats.max_us, stats.budget_us, stats.over_budget, stats.skip_frames, stats.blit_avg_us, stats.scale_avg_us, stats.pan_avg_us, stats.pan_frames, stats.period_avg_us, stats.raw_captures, stats.raw_capture_avg_us, stats.gpu_avg_us, stats.flip_avg_us, stats.lease_avg_us }) catch "frame: stats";
}
