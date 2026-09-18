//! Buffers and outputs libretro audio.
const std = @import("std");
const linux = std.os.linux;
const argonrun_log = @import("log.zig");
const mi_ao = @import("mi_ao.zig");
const audio_perf = @import("audio_perf.zig");
const audio_ctl = @import("audio_ctl.zig");
const AudioCtl = audio_ctl.module(@import("backend"));

const c = @cImport({
    @cInclude("stdlib.h");
    @cInclude("fcntl.h");
    @cInclude("unistd.h");
    @cInclude("errno.h");
    @cInclude("signal.h");
    @cInclude("dirent.h");
    @cInclude("string.h");
    @cInclude("sys/ioctl.h");
    @cInclude("sys/wait.h");
});

fn miaoLog(m: []const u8) void {
    argonrun_log.info(m);
}

/// Stores the active device sample rate.
pub var pcm_native_rate: u32 = 0;
/// Stores the active device channel count.
pub var pcm_native_channels: u32 = 0;

/// Stores the current core sample rate.
pub var pcm_source_rate: u32 = 0;

/// Applies the clamped volume level.
pub fn setVolumeLevel(level: u8) void {
    AudioCtl.setVolumeLevel(level);
}

var mute_failure_logged: bool = false;

/// Persists mute state and logs failures.
pub fn setInternalMute(muted: bool) void {
    AudioCtl.setInternalMute(muted) catch |e| {
        if (!mute_failure_logged) {
            mute_failure_logged = true;
            var b: [96]u8 = undefined;
            const m = std.fmt.bufPrint(&b, "audio: setInternalMute failed ({s})", .{@errorName(e)}) catch "audio: setInternalMute failed";
            argonrun_log.err(m);
        }
        return;
    };
    mute_failure_logged = false;
}

/// Applies the device headphone boost setting.
pub fn setHeadphoneBoost(enabled: bool) void {
    AudioCtl.setHeadphoneBoost(enabled);
}

/// Silences or restores fast-forward output.
pub fn setFastForwardMute(muted: bool) void {
    ff_mute.store(muted, .release);
}

/// Requests removal of queued fast-forward samples.
pub fn ffRingFlush() void {
    ff_flush_requested.store(true, .release);
}

const RING_SAMPLES: usize = 32768;
var ring_buf: [RING_SAMPLES]i16 = undefined;

var ring_head: std.atomic.Value(u32) = std.atomic.Value(u32).init(0);
var ring_tail: std.atomic.Value(u32) = std.atomic.Value(u32).init(0);
var performance_counters: audio_perf.Counters = .{};

var writer_thread: ?std.Thread = null;
var writer_running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

/// Shares fast-forward silence with the writer.
pub var ff_mute: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

/// Shares a transient ring flush request.
pub var ff_flush_requested: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

var writer_start_attempted: bool = false;

fn ringPush(data: [*]const i16, frames: usize) void {
    const n: u32 = @intCast(frames * 2);
    const head = ring_head.load(.monotonic);
    const tail = ring_tail.load(.acquire);
    const used = head -% tail;
    if (used + n > RING_SAMPLES) {
        performance_counters.noteDroppedFrames(frames);
        return;
    }
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        ring_buf[(head +% i) & (RING_SAMPLES - 1)] = data[i];
    }
    ring_head.store(head +% n, .release);
}

const WRITER_PERIOD_FRAMES: u32 = 512;

var pcm_period_frames: u32 = WRITER_PERIOD_FRAMES;
var writer_chunk: [4096]i16 = undefined;

const silence_chunk = [_]i16{0} ** 1024;

fn pinThreadToCpu(cpu: usize) void {
    var set: std.os.linux.cpu_set_t = [_]usize{0} ** (std.os.linux.CPU_SETSIZE / @sizeOf(usize));
    set[cpu / @bitSizeOf(usize)] = @as(usize, 1) << @intCast(cpu % @bitSizeOf(usize));
    std.os.linux.sched_setaffinity(0, &set) catch |e| {
        var b: [80]u8 = undefined;
        const m = std.fmt.bufPrint(&b, "audio: writer affinity cpu{d} failed: {s}", .{ cpu, @errorName(e) }) catch "audio: affinity failed";
        argonrun_log.warn(m);
        return;
    };
    var b: [64]u8 = undefined;
    const m = std.fmt.bufPrint(&b, "audio: writer pinned to cpu{d}", .{cpu}) catch "audio: writer pinned";
    argonrun_log.info(m);
}

fn setWriterRealtime(prio: i32) void {
    const param = std.os.linux.sched_param{ .priority = prio };
    const rc: isize = @bitCast(std.os.linux.syscall3(.sched_setscheduler, 0, 1, @intFromPtr(&param)));
    var b: [80]u8 = undefined;
    const m = std.fmt.bufPrint(&b, "audio: writer SCHED_FIFO prio={d} rc={d}", .{ prio, rc }) catch "audio: writer rt";
    argonrun_log.info(m);
}

fn writerLoop() void {
    pinThreadToCpu(1);
    setWriterRealtime(40);

    const src: u64 = if (pcm_source_rate != 0) pcm_source_rate else 48000;
    const dst: u64 = if (pcm_native_rate != 0) pcm_native_rate else 48000;
    const period: u64 = pcm_period_frames;
    var target_frames: u32 = @intCast((period * src + dst - 1) / dst);
    if (target_frames * 2 > writer_chunk.len) target_frames = writer_chunk.len / 2;

    var first_real: bool = true;
    var startup_silence_periods: u32 = 0;

    while (writer_running.load(.acquire)) {
        if (ff_flush_requested.swap(false, .acq_rel)) {
            ring_head.store(0, .release);
            ring_tail.store(0, .release);
        }
        const tail = ring_tail.load(.monotonic);
        const head = ring_head.load(.acquire);
        const avail_frames = (head -% tail) / 2;
        if (avail_frames > stat_ring_peak_frames) stat_ring_peak_frames = avail_frames;
        const intentional_mute = ff_mute.load(.acquire);
        if (avail_frames < target_frames or intentional_mute) {
            if (!intentional_mute and avail_frames < target_frames) performance_counters.noteUnderrunPeriod();
            startup_silence_periods += 1;
            outputStaged(&silence_chunk, pcm_period_frames);
            continue;
        }

        if (first_real) {
            first_real = false;
            const d = if (dst != 0) dst else 48000;
            const period_ms: u64 = (period * 1000 + d - 1) / d;
            const sil_ms: u64 = @as(u64, startup_silence_periods) * period_ms;
            const now_ms = monotonicNs() / 1_000_000;
            var lb: [192]u8 = undefined;
            const lm = std.fmt.bufPrint(&lb, "audio: writer startup lag {d} silence periods (~{d} ms); " ++
                "period_frames={d} target_frames={d} src_rate={d} dst_rate={d} t={d}", .{ startup_silence_periods, sil_ms, period, target_frames, src, dst, now_ms }) catch "audio: writer startup lag (log overflow)";
            argonrun_log.info(lm);
        }
        const take: u32 = target_frames * 2;
        var i: u32 = 0;
        while (i < take) : (i += 1) {
            writer_chunk[i] = ring_buf[(tail +% i) & (RING_SAMPLES - 1)];
        }
        ring_tail.store(tail +% take, .release);
        writeiFramesNative(&writer_chunk, target_frames);
    }
}

fn startWriterThread() void {
    writer_running.store(true, .release);
    writer_thread = std.Thread.spawn(.{}, writerLoop, .{}) catch |e| blk: {
        var b: [96]u8 = undefined;
        const m = std.fmt.bufPrint(&b, "audio: writer thread spawn failed: {s}", .{@errorName(e)}) catch "audio: writer thread spawn failed";
        argonrun_log.err(m);
        writer_running.store(false, .release);
        break :blk null;
    };
    if (writer_thread != null) argonrun_log.info("audio: writer thread started");
}

fn stopWriterThread() void {
    if (writer_thread) |t| {
        writer_running.store(false, .release);
        t.join();
        writer_thread = null;
    }
}

var scratch_buf: [8192]i16 = undefined;

var rs_phase: u64 = 0;
var rs_prev_l: i16 = 0;
var rs_prev_r: i16 = 0;

fn resampleStereoLinear(src: [*c]const i16, src_frames: usize, out: []i16) usize {
    const src_rate: u64 = pcm_source_rate;
    const dst_rate: u64 = pcm_native_rate;
    if (src_frames == 0) return 0;
    const max_out = out.len / 2;
    const denom: i64 = @intCast(dst_rate);
    const limit: u64 = @as(u64, src_frames) * dst_rate;
    var phase = rs_phase;
    var produced: usize = 0;
    while (phase < limit and produced < max_out) {
        const idx: usize = @intCast(phase / dst_rate);
        const frac: i64 = @intCast(phase % dst_rate);
        const inv_frac: i64 = denom - frac;
        const L0: i64 = if (idx == 0) rs_prev_l else src[(idx - 1) * 2];
        const R0: i64 = if (idx == 0) rs_prev_r else src[(idx - 1) * 2 + 1];
        const L1: i64 = src[idx * 2];
        const R1: i64 = src[idx * 2 + 1];
        out[produced * 2] = @intCast(@divTrunc(L0 * inv_frac + L1 * frac, denom));
        out[produced * 2 + 1] = @intCast(@divTrunc(R0 * inv_frac + R1 * frac, denom));
        produced += 1;
        phase += src_rate;
    }
    rs_phase = if (phase >= limit) phase - limit else 0;
    rs_prev_l = src[(src_frames - 1) * 2];
    rs_prev_r = src[(src_frames - 1) * 2 + 1];
    return produced;
}

fn monotonicNs() u64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

var stat_ring_peak_frames: u32 = 0;
var stat_frames_in: u64 = 0;

fn outputStaged(buf: [*]const i16, frames: usize) void {
    switch (audio_ctl.output) {
        .mi_ao => if (!mi_ao.sendAndLimit(buf, @intCast(frames))) performance_counters.noteSendFailure(),
        .none => {},
    }
}

fn writeiFramesNative(data: [*c]const i16, frames: usize) void {
    if (audio_ctl.output == .none) return;
    stat_frames_in += frames;

    var staged_frames: usize = frames;
    if (pcm_source_rate != 0 and pcm_source_rate != pcm_native_rate) {
        staged_frames = resampleStereoLinear(data, frames, scratch_buf[0..]);
    } else {
        const cap = scratch_buf.len / 2;
        staged_frames = @min(frames, cap);
        @memcpy(scratch_buf[0 .. staged_frames * 2], data[0 .. staged_frames * 2]);
    }

    if (pcm_native_channels == 1) {
        var i: usize = 0;
        while (i < staged_frames) : (i += 1) {
            const L: i32 = scratch_buf[i * 2];
            const R: i32 = scratch_buf[i * 2 + 1];
            scratch_buf[i] = @intCast(@divTrunc(L + R, 2));
        }
    }

    if (audio_ctl.pcm_volume_q != 4096) {
        const channels = pcm_native_channels;
        const sample_count = staged_frames * channels;
        const vol: i32 = @intCast(audio_ctl.pcm_volume_q);
        var i: usize = 0;
        while (i < sample_count) : (i += 1) {
            const scaled: i32 = @divTrunc(@as(i32, scratch_buf[i]) * vol, 4096);
            scratch_buf[i] = @intCast(std.math.clamp(scaled, @as(i32, std.math.minInt(i16)), @as(i32, std.math.maxInt(i16))));
        }
    }

    outputStaged(&scratch_buf, staged_frames);
}

/// Primes audio and reports availability.
pub fn primeOnce(sample_rate: u32) bool {
    _ = sample_rate;
    mi_ao.logFn = miaoLog;
    pcm_native_rate = 48000;
    pcm_native_channels = 1;
    pcm_period_frames = WRITER_PERIOD_FRAMES;
    if (mi_ao.prime(48000, true, WRITER_PERIOD_FRAMES, 4)) {
        argonrun_log.info("audio: MI_AO primed (background)");
        return true;
    }
    argonrun_log.warn("audio: MI_AO prime failed — running silent");
    return false;
}

var prime_thread: ?std.Thread = null;
var primed_ok: bool = false;

fn primeThreadFn(sample_rate: u32) void {
    primed_ok = primeOnce(sample_rate);
}

/// Starts asynchronous audio priming with fallback.
pub fn primeAsync(sample_rate: u32) void {
    prime_thread = std.Thread.spawn(.{}, primeThreadFn, .{sample_rate}) catch {
        primed_ok = primeOnce(sample_rate);
        return;
    };
}

/// Joins priming and reports its result.
pub fn ensurePrimed() bool {
    if (prime_thread) |t| {
        t.join();
        prime_thread = null;
    }
    return primed_ok;
}

/// Resets audio state for a game.
pub fn startGame(core_sample_rate: u32) void {
    _ = ensurePrimed();
    pcm_source_rate = core_sample_rate;

    rs_phase = 0;
    rs_prev_l = 0;
    rs_prev_r = 0;

    ring_head.store(0, .release);
    ring_tail.store(0, .release);
    performance_counters.reset();

    ff_mute.store(false, .release);

    ff_flush_requested.store(false, .release);

    writer_start_attempted = false;
    single_accum_frames = 0;
    stat_ring_peak_frames = 0;
    stat_frames_in = 0;

    if (mi_ao.isLoaded()) {
        mi_ao.beginSend(48000, true, 25);
        audio_ctl.output = .mi_ao;
    }
}

/// Returns an atomic snapshot of the current game's audio diagnostics.
pub fn performanceStats() audio_perf.Snapshot {
    return performance_counters.snapshot();
}

/// Stops writers and releases audio output.
pub fn stopGame() void {
    writer_start_attempted = false;
    stopWriterThread();
    if (audio_ctl.output == .mi_ao) mi_ao.stopSend();
    audio_ctl.output = .none;
}

var single_accum_buf: [4096]i16 = undefined;
var single_accum_frames: usize = 0;
const SINGLE_FLUSH_FRAMES: usize = 512;

/// Buffers one C ABI sample.
pub fn audioSampleCallback(left: i16, right: i16) callconv(.c) void {
    if (audio_ctl.output == .none) return;
    if (writer_thread != null) {
        const frame = [2]i16{ left, right };
        ringPush(&frame, 1);
        return;
    }

    if (single_accum_frames * 2 + 1 < single_accum_buf.len) {
        single_accum_buf[single_accum_frames * 2] = left;
        single_accum_buf[single_accum_frames * 2 + 1] = right;
        single_accum_frames += 1;
    }
    if (single_accum_frames >= SINGLE_FLUSH_FRAMES) {
        ringPush(&single_accum_buf, single_accum_frames);
        single_accum_frames = 0;
        if (!writer_start_attempted) {
            writer_start_attempted = true;
            startWriterThread();
        }
    }
}

/// Buffers C ABI frames; returns acceptance.
pub fn audioSampleBatchCallback(data: [*c]const i16, frames: usize) callconv(.c) usize {
    if (audio_ctl.output == .none) return frames;
    ringPush(data, frames);
    if (writer_thread == null and !writer_start_attempted) {
        writer_start_attempted = true;
        startWriterThread();
    }
    return frames;
}
