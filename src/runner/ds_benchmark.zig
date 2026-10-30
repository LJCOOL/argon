//! Runs the DS benchmark mode: measured frames, hash capture, and the final log line.
const std = @import("std");
const audio = @import("audio/root.zig");
const video = @import("video/root.zig");
const argonrun_log = @import("runner_log");
const frame_benchmark = @import("frame_benchmark.zig");
const control_iteration = @import("menu/root.zig").control_iteration;
const libretro = @import("libretro");
const invokeCore = libretro.invokeCore;
const monotonicNs = @import("clock").monotonicNs;

/// Holds benchmark progress for one session.
pub const Benchmark = struct {
    /// Reports whether benchmark mode is active.
    enabled: bool,
    /// Collects warm-up and measured frame durations.
    window: frame_benchmark.Window = .{},
    /// Snapshots audio counters when warm-up ends.
    audio_baseline: @TypeOf(audio.performanceStats()) = .{},
    /// Snapshots raw capture counters when warm-up ends.
    raw_baseline: video.RawCaptureStats = .{ .count = 0, .total_ns = 0 },
    /// Reports whether the measurement window finished.
    complete: bool = false,

    /// Enables benchmark mode for dsperate or parallel_n64 when ARGON_DS_BENCHMARK is 1.
    pub fn init(core_name: []const u8) Benchmark {
        return .{ .enabled = benchmarkCore(core_name) and envEquals("ARGON_DS_BENCHMARK", "1") };
    }

    /// Runs one core frame with hash capture and returns its measured duration.
    pub fn runFrame(self: *Benchmark, retro_run: *const fn () callconv(.c) void, control_ops: anytype) u64 {
        if (self.window.hashSlotForNextFrame()) |slot| video.requestBenchmarkFrameHash(slot);
        const core_start_ns = monotonicNs();
        invokeCore(retro_run, .require_video);
        control_iteration.runSteadyStateControls(control_ops, false);
        return (monotonicNs() -| core_start_ns) -| video.takeBenchmarkHashCostNs();
    }

    /// Records a measured frame and logs the summary when the window completes.
    pub fn record(self: *Benchmark, elapsed_ns: ?u64, frame_target_ns: u64) void {
        if (self.enabled) {
            if (elapsed_ns) |elapsed| {
                switch (self.window.record(elapsed, frame_target_ns)) {
                    .none => {},
                    .warmup_complete => {
                        self.audio_baseline = audio.performanceStats();
                        self.raw_baseline = video.rawCaptureStats();
                    },
                    .complete => |summary| {
                        const audio_delta = audio.performanceStats().subtract(self.audio_baseline);
                        const raw_delta = video.rawCaptureStats().subtract(self.raw_baseline);
                        const label = if (std.c.getenv("ARGON_DS_BENCHMARK_LABEL")) |value| std.mem.span(value) else "unlabelled";
                        var bench_buf: [768]u8 = undefined;
                        const bench_line = frame_benchmark.formatLog(&bench_buf, label, frame_target_ns, summary, .{
                            .hashes = video.benchmarkFrameHashes(),
                            .audio_dropped_frames = audio_delta.dropped_frames,
                            .audio_underrun_periods = audio_delta.underrun_periods,
                            .audio_send_failures = audio_delta.send_failures,
                            .raw_captures = raw_delta.count,
                            .raw_capture_ns = raw_delta.total_ns,
                        });
                        argonrun_log.info(bench_line);
                        self.complete = true;
                    },
                }
            }
        }
    }
};

fn benchmarkCore(core: []const u8) bool {
    return std.mem.eql(u8, core, "dsperate") or std.mem.eql(u8, core, "parallel_n64");
}

fn envEquals(name: [*:0]const u8, expected: []const u8) bool {
    const value = std.c.getenv(name) orelse return false;
    return std.mem.eql(u8, std.mem.span(value), expected);
}
