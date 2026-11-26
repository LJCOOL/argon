//! Runs the DS benchmark mode: measured frames, hash capture, and the final log line.
const std = @import("std");
const audio = @import("audio/root.zig");
const video = @import("video/root.zig");
const argonrun_log = @import("runner_log");
const device = @import("device");
const shared_log = @import("log");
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
    /// Reads /proc/self/status when the window completes.
    io: std.Io,
    /// Holds the label copied from the switch file or environment.
    label_buf: [frame_benchmark.label_capacity]u8 = undefined,
    /// Gives the active label length within label_buf, or the static fallback.
    label: []const u8 = "unlabelled",

    /// Enables benchmark mode for dsperate or parallel_n64 when ARGON_DS_BENCHMARK is 1
    /// or the card switch file exists; the file's trimmed contents are the label.
    pub fn init(self: *Benchmark, io: std.Io, core_name: []const u8, switch_path: []const u8) void {
        self.* = .{ .enabled = false, .io = io };
        if (!benchmarkCore(core_name)) return;
        var file_buf: [256]u8 = undefined;
        const switch_contents: ?[]const u8 = std.Io.Dir.cwd().readFile(io, switch_path, &file_buf) catch null;
        const env_label = if (std.c.getenv("ARGON_DS_BENCHMARK_LABEL")) |value| std.mem.span(value) else null;
        const label = frame_benchmark.resolveLabel(&self.label_buf, switch_contents, envEquals("ARGON_DS_BENCHMARK", "1"), env_label) orelse return;
        self.enabled = true;
        // resolveLabel returns either a static string or a slice of label_buf; both outlive init.
        self.label = label;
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
                        var status_buf: [4096]u8 = undefined;
                        const status = std.Io.Dir.cwd().readFile(self.io, "/proc/self/status", &status_buf) catch "";
                        var bench_buf: [768]u8 = undefined;
                        const bench_line = frame_benchmark.formatLog(&bench_buf, self.label, frame_target_ns, summary, .{
                            .hashes = video.benchmarkFrameHashes(),
                            .audio_dropped_frames = audio_delta.dropped_frames,
                            .audio_underrun_periods = audio_delta.underrun_periods,
                            .audio_send_failures = audio_delta.send_failures,
                            .raw_captures = raw_delta.count,
                            .raw_capture_ns = raw_delta.total_ns,
                            .peak_rss_kb = frame_benchmark.parseVmHwmKb(status),
                        });
                        argonrun_log.info(bench_line);
                        // The session log rotates per launch; results accumulate here across runs.
                        if (!shared_log.appendLine(results_path, bench_line)) argonrun_log.warn("ds_bench: cannot append to " ++ results_path);
                        self.complete = true;
                    },
                }
            }
        }
    }
};

/// Collects every completed benchmark line; never rotated.
const results_path = device.logs_path ++ "/ds_bench.log";

fn benchmarkCore(core: []const u8) bool {
    return std.mem.eql(u8, core, "dsperate") or std.mem.eql(u8, core, "parallel_n64");
}

fn envEquals(name: [*:0]const u8, expected: []const u8) bool {
    const value = std.c.getenv(name) orelse return false;
    return std.mem.eql(u8, std.mem.span(value), expected);
}
