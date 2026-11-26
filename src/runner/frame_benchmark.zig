//! Provides fixed-window frame benchmark accounting and formatting.
const std = @import("std");

/// Counts frames discarded before measurement begins.
pub const warmup_frames: usize = 600;
/// Counts core frames included in one benchmark result.
pub const measured_frames: usize = 1800;
/// Selects measured frames whose native output is hashed.
pub const hash_checkpoint_frames = [_]usize{ 600, 1200, 1800 };

/// Summarizes the measured core-frame duration distribution.
pub const TimingSummary = struct {
    /// Gives the number of measured core frames.
    count: u32,
    /// Gives integer mean core time in nanoseconds.
    mean_ns: u64,
    /// Gives nearest-rank p95 core time in nanoseconds.
    p95_ns: u64,
    /// Gives nearest-rank p99 core time in nanoseconds.
    p99_ns: u64,
    /// Gives maximum core time in nanoseconds.
    max_ns: u64,
    /// Counts samples above the core frame budget.
    over_budget: u32,
};

/// Collects non-timing diagnostics for one benchmark window.
pub const Diagnostics = struct {
    /// Stores native-frame hashes at the three fixed checkpoints.
    hashes: [3]?u64,
    /// Counts audio frames rejected by the ring during measurement.
    audio_dropped_frames: u64,
    /// Counts unintentional silence periods during measurement.
    audio_underrun_periods: u64,
    /// Counts failed hardware audio sends during measurement.
    audio_send_failures: u64,
    /// Counts raw settings snapshots during measurement.
    raw_captures: u64,
    /// Accumulates raw snapshot copy time during measurement.
    raw_capture_ns: u64,
    /// Gives peak resident memory (VmHWM) in KiB, or 0 when unavailable.
    peak_rss_kb: u64,
};

/// Reports a boundary reached by the fixed benchmark window.
pub const Event = union(enum) {
    /// Reports that the window has not reached a boundary.
    none,
    /// Reports that the next frame begins measurement.
    warmup_complete,
    /// Returns the completed measured distribution.
    complete: TimingSummary,
};

/// Owns the fixed-size warm-up and measured timing samples.
pub const Window = struct {
    /// Stores the measured frame durations in nanoseconds.
    durations: [measured_frames]u64 = undefined,
    /// Counts discarded warm-up frames.
    warmup_count: usize = 0,
    /// Counts accepted measured frame durations.
    sample_count: usize = 0,
    /// Counts measured durations above the supplied budget.
    over_budget: u32 = 0,
    /// Reports that the fixed warm-up and measurement window is complete.
    completed: bool = false,

    /// Returns a hash checkpoint slot for the next measured frame, if any.
    pub fn hashSlotForNextFrame(self: *const Window) ?u2 {
        if (self.completed or self.warmup_count < warmup_frames or self.sample_count >= measured_frames) return null;
        const next_frame = self.sample_count + 1;
        for (hash_checkpoint_frames, 0..) |checkpoint, slot| {
            if (next_frame == checkpoint) return @intCast(slot);
        }
        return null;
    }

    /// Records one frame and reports a warm-up or completion boundary.
    pub fn record(self: *Window, elapsed_ns: u64, budget_ns: u64) Event {
        if (self.completed) return .none;
        if (self.warmup_count < warmup_frames) {
            self.warmup_count += 1;
            return if (self.warmup_count == warmup_frames) .warmup_complete else .none;
        }
        if (self.sample_count >= measured_frames) {
            self.completed = true;
            return .none;
        }

        self.durations[self.sample_count] = elapsed_ns;
        self.sample_count += 1;
        if (elapsed_ns > budget_ns) self.over_budget += 1;
        if (self.sample_count != measured_frames) return .none;

        self.completed = true;
        return .{ .complete = self.summary() };
    }

    /// Reports whether all warm-up and measured frames have been recorded.
    pub fn finished(self: *const Window) bool {
        return self.completed;
    }

    fn summary(self: *const Window) TimingSummary {
        var sorted: [measured_frames]u64 = undefined;
        @memcpy(sorted[0..self.sample_count], self.durations[0..self.sample_count]);
        std.mem.sort(u64, sorted[0..self.sample_count], {}, struct {
            fn lessThan(_: void, a: u64, b: u64) bool {
                return a < b;
            }
        }.lessThan);

        var total: u64 = 0;
        for (self.durations[0..self.sample_count]) |duration| total += duration;
        const count: u32 = @intCast(self.sample_count);
        const p95_index = (95 * count + 99) / 100 - 1;
        const p99_index = (99 * count + 99) / 100 - 1;
        return .{
            .count = count,
            .mean_ns = total / count,
            .p95_ns = sorted[p95_index],
            .p99_ns = sorted[p99_index],
            .max_ns = sorted[self.sample_count - 1],
            .over_budget = self.over_budget,
        };
    }
};

/// Formats one bounded benchmark result line into the supplied buffer.
pub fn formatLog(
    buffer: []u8,
    label: []const u8,
    budget_ns: u64,
    timing: TimingSummary,
    diagnostics: Diagnostics,
) []const u8 {
    var hash_600: [16]u8 = undefined;
    var hash_1200: [16]u8 = undefined;
    var hash_1800: [16]u8 = undefined;
    const h600 = formatHash(&hash_600, diagnostics.hashes[0]);
    const h1200 = formatHash(&hash_1200, diagnostics.hashes[1]);
    const h1800 = formatHash(&hash_1800, diagnostics.hashes[2]);
    const valid = timing.count == measured_frames and diagnostics.hashes[0] != null and diagnostics.hashes[1] != null and diagnostics.hashes[2] != null and
        diagnostics.audio_dropped_frames == 0 and diagnostics.audio_underrun_periods == 0 and
        diagnostics.audio_send_failures == 0 and diagnostics.raw_captures == 0;
    return std.fmt.bufPrint(
        buffer,
        "ds_bench: label={s} valid={d} frames={d} mean_us={d} p95_us={d} p99_us={d} max_us={d} budget_us={d} over_budget={d}/{d} " ++
            "hash_600={s} hash_1200={s} hash_1800={s} audio_dropped_frames={d} audio_underrun_periods={d} audio_send_failures={d} raw_captures={d} raw_capture_ns={d} peak_rss_kb={d}",
        .{
            label,
            @intFromBool(valid),
            timing.count,
            timing.mean_ns / 1_000,
            timing.p95_ns / 1_000,
            timing.p99_ns / 1_000,
            timing.max_ns / 1_000,
            budget_ns / 1_000,
            timing.over_budget,
            timing.count,
            h600,
            h1200,
            h1800,
            diagnostics.audio_dropped_frames,
            diagnostics.audio_underrun_periods,
            diagnostics.audio_send_failures,
            diagnostics.raw_captures,
            diagnostics.raw_capture_ns,
            diagnostics.peak_rss_kb,
        },
    ) catch buffer[0..0];
}

/// Bounds the benchmark label length.
pub const label_capacity: usize = 64;

/// Returns the VmHWM value in KiB from /proc/self/status text, or 0 when absent.
pub fn parseVmHwmKb(status: []const u8) u64 {
    var lines = std.mem.splitScalar(u8, status, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "VmHWM:")) continue;
        var fields = std.mem.tokenizeAny(u8, line["VmHWM:".len..], " \t");
        const value = fields.next() orelse return 0;
        return std.fmt.parseInt(u64, value, 10) catch 0;
    }
    return 0;
}

/// Resolves benchmark enablement and label; null means benchmark mode is off.
/// A present switch file enables it and its trimmed contents override the env label.
pub fn resolveLabel(buf: *[label_capacity]u8, switch_contents: ?[]const u8, env_enabled: bool, env_label: ?[]const u8) ?[]const u8 {
    const raw = if (switch_contents) |contents|
        std.mem.trim(u8, contents, " \t\r\n")
    else if (env_enabled)
        env_label orelse ""
    else
        return null;
    if (raw.len == 0) return "unlabelled";
    const len = @min(raw.len, label_capacity);
    for (raw[0..len], buf[0..len]) |c, *out| out.* = if (std.ascii.isWhitespace(c)) '_' else c;
    return buf[0..len];
}

fn formatHash(buffer: *[16]u8, hash: ?u64) []const u8 {
    if (hash) |value| return std.fmt.bufPrint(buffer, "{x:0>16}", .{value}) catch unreachable;
    return "missing";
}
