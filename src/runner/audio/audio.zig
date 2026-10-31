//! Buffers and outputs libretro audio.
const std = @import("std");
const linux = std.os.linux;
const argonrun_log = @import("runner_log");
const monotonicNs = @import("clock").monotonicNs;
const audio_sink = @import("device").AudioSink;
const audio_periods = @import("audio_periods");
const audio_perf = @import("audio_perf.zig");
const audio_backoff = @import("audio_backoff.zig");
const audio_ctl = @import("audio_ctl.zig");
const audio_ring = @import("audio_ring.zig");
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

fn sinkLog(m: []const u8) void {
    argonrun_log.info(m);
}

/// Holds device parameters chosen while priming.
/// The prime thread writes them; readers rely on the join in `ensurePrimed`.
const Prime = struct {
    thread: ?std.Thread = null,
    ok: bool = false,
    native_rate: u32 = 0,
    native_channels: u32 = 0,
    period_frames: u32 = WRITER_PERIOD_FRAMES,
};

/// Process-lifetime because the launcher primes audio before any game state exists.
var prime: Prime = .{};

/// Owns one game's audio state, bound by the runner for libretro callbacks.
/// Each field names its owning thread.
pub const State = struct {
    /// Main thread only.
    writer_thread: ?std.Thread = null,
    /// Main thread only.
    writer_start_attempted: bool = false,
    /// Main thread only; counts frames staged in `single_accum_buf`.
    single_accum_frames: usize = 0,
    /// Main stores at start and on core rate changes; the writer loads it per batch.
    source_rate: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Writer thread only; resampler phase.
    rs_phase: u64 = 0,
    /// Writer thread only; previous left sample.
    rs_prev_l: i16 = 0,
    /// Writer thread only; previous right sample.
    rs_prev_r: i16 = 0,
    /// Producer index; main stores with release, writer loads with acquire.
    ring_head: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Consumer index; writer stores with release, main loads with acquire.
    ring_tail: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Main starts and stops the writer; the writer polls it with acquire.
    writer_running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Shares fast-forward silence; main stores, writer loads.
    ff_mute: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Shares a transient ring flush request; main sets, writer clears.
    ff_flush_requested: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Counters updated by both threads and read by diagnostics.
    performance_counters: audio_perf.Counters = .{},
};

/// Routes the audio callbacks to the given state until `unbind`.
pub fn bind(state: *State) void {
    bound = state;
}

/// Stops routing audio callbacks to any state.
pub fn unbind() void {
    bound = null;
}

/// Libretro callbacks carry no context, so they reach the runner's state through this pointer.
var bound: ?*State = null;

/// Applies the clamped volume level.
pub fn setVolumeLevel(level: u8) void {
    AudioCtl.setVolumeLevel(level);
}

var mute_failure_logged: bool = false;

/// Persists mute state and logs failures.
pub fn setInternalMute(muted: bool) void {
    _ = trySetInternalMute(muted);
}

/// Applies the speaker mute GPIO and reports whether the hardware accepted it.
pub fn trySetInternalMute(muted: bool) bool {
    AudioCtl.setInternalMute(muted) catch |e| {
        if (!mute_failure_logged) {
            mute_failure_logged = true;
            var b: [96]u8 = undefined;
            const m = std.fmt.bufPrint(&b, "audio: setInternalMute failed ({s})", .{@errorName(e)}) catch "audio: setInternalMute failed";
            argonrun_log.err(m);
        }
        return false;
    };
    mute_failure_logged = false;
    return true;
}

/// Applies the device headphone boost setting.
pub fn setHeadphoneBoost(enabled: bool) void {
    AudioCtl.setHeadphoneBoost(enabled);
}

/// Retargets the resampler when the core changes its sample rate; zero is ignored.
pub fn setSourceRate(rate: u32) void {
    const s = bound orelse return;
    if (rate == 0) return;
    s.source_rate.store(rate, .release);
}

/// Silences or restores fast-forward output.
pub fn setFastForwardMute(muted: bool) void {
    const s = bound orelse return;
    s.ff_mute.store(muted, .release);
}

/// Requests removal of queued fast-forward samples.
pub fn ffRingFlush() void {
    const s = bound orelse return;
    s.ff_flush_requested.store(true, .release);
}

const RING_SAMPLES: usize = 32768;
/// Fixed 64 KiB sample ring shared by one producer (main) and one consumer (writer) through `State` indices.
var ring_buf: [RING_SAMPLES]i16 = undefined;

fn ringPush(s: *State, data: [*]const i16, frames: usize) void {
    const n: u32 = @intCast(frames * 2);
    const head = s.ring_head.load(.monotonic);
    const tail = s.ring_tail.load(.acquire);
    const used = head -% tail;
    if (used + n > RING_SAMPLES) {
        s.performance_counters.noteDroppedFrames(frames);
        return;
    }
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        ring_buf[(head +% i) & (RING_SAMPLES - 1)] = data[i];
    }
    s.ring_head.store(head +% n, .release);
}

const WRITER_PERIOD_FRAMES: u32 = 512;
/// Device latency target that yields 512-frame periods at 48 kHz.
const PRIME_LATENCY_MS: u32 = 43;

comptime {
    std.debug.assert(audio_periods.periodsForLatency(48000, PRIME_LATENCY_MS).pt_num == WRITER_PERIOD_FRAMES);
}

/// Writer-thread scratch for one period pulled from the ring.
var writer_chunk: [4096]i16 = undefined;

const silence_chunk = [_]i16{0} ** 1024;

fn setWriterRealtime(prio: i32) void {
    const param = std.os.linux.sched_param{ .priority = prio };
    const rc: isize = @bitCast(std.os.linux.syscall3(.sched_setscheduler, 0, 1, @intFromPtr(&param)));
    var b: [80]u8 = undefined;
    const m = std.fmt.bufPrint(&b, "audio: writer SCHED_FIFO prio={d} rc={d}", .{ prio, rc }) catch "audio: writer rt";
    argonrun_log.info(m);
}

fn writerLoop(s: *State) void {
    setWriterRealtime(40);

    const src_now = s.source_rate.load(.acquire);
    const src: u64 = if (src_now != 0) src_now else 48000;
    const dst: u64 = if (prime.native_rate != 0) prime.native_rate else 48000;
    const period: u64 = prime.period_frames;
    var target_frames: u32 = @intCast((period * src + dst - 1) / dst);
    if (target_frames * 2 > writer_chunk.len) target_frames = writer_chunk.len / 2;

    var first_real: bool = true;
    var startup_silence_periods: u32 = 0;
    var consecutive_failures: u32 = 0;

    while (s.writer_running.load(.acquire)) {
        if (s.ff_flush_requested.swap(false, .acq_rel)) {
            audio_ring.discardQueued(&s.ring_head, &s.ring_tail);
        }
        const tail = s.ring_tail.load(.monotonic);
        const head = s.ring_head.load(.acquire);
        const avail_frames = (head -% tail) / 2;
        const intentional_mute = s.ff_mute.load(.acquire);
        if (avail_frames < target_frames or intentional_mute) {
            if (!intentional_mute and avail_frames < target_frames) s.performance_counters.noteUnderrunPeriod();
            startup_silence_periods += 1;
            consecutive_failures = react(outputStaged(s, &silence_chunk, prime.period_frames), consecutive_failures);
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
        s.ring_tail.store(tail +% take, .release);
        consecutive_failures = react(writeiFramesNative(s, &writer_chunk, target_frames), consecutive_failures);
    }
}

/// Applies the backoff plan for one output attempt and returns the new failure count.
fn react(outcome: audio_backoff.Outcome, consecutive_failures: u32) u32 {
    const rate: u64 = if (prime.native_rate != 0) prime.native_rate else 48000;
    const period_us: u32 = @intCast(@as(u64, prime.period_frames) * 1_000_000 / rate);
    const p = audio_backoff.plan(outcome, consecutive_failures, period_us);
    if (p.log) {
        var b: [96]u8 = undefined;
        const m = std.fmt.bufPrint(&b, "audio: writer send failing, consecutive={d}", .{p.failures}) catch "audio: writer send failing";
        argonrun_log.warn(m);
    }
    if (p.sleep_us != 0) _ = c.usleep(p.sleep_us);
    return p.failures;
}

/// Audio threads use 1 MiB stacks: room beyond Argon's 256 KiB TLS, unlike the 16 MiB default.
const audio_thread_config: std.Thread.SpawnConfig = .{ .stack_size = 1024 * 1024 };

fn startWriterThread(s: *State) void {
    s.writer_running.store(true, .release);
    s.writer_thread = std.Thread.spawn(audio_thread_config, writerLoop, .{s}) catch |small| blk: {
        var sb: [96]u8 = undefined;
        argonrun_log.warn(std.fmt.bufPrint(&sb, "audio: small-stack writer spawn failed: {s}; retrying", .{@errorName(small)}) catch "audio: small-stack writer spawn failed");
        break :blk std.Thread.spawn(.{}, writerLoop, .{s}) catch |e| {
            var b: [96]u8 = undefined;
            const m = std.fmt.bufPrint(&b, "audio: writer thread spawn failed: {s}", .{@errorName(e)}) catch "audio: writer thread spawn failed";
            argonrun_log.err(m);
            s.writer_running.store(false, .release);
            break :blk null;
        };
    };
    if (s.writer_thread != null) argonrun_log.info("audio: writer thread started");
}

fn stopWriterThread(s: *State) void {
    if (s.writer_thread) |t| {
        s.writer_running.store(false, .release);
        t.join();
        s.writer_thread = null;
    }
}

/// Writer-thread staging for resample, downmix, and volume.
var scratch_buf: [8192]i16 = undefined;

fn resampleStereoLinear(s: *State, src: [*c]const i16, src_frames: usize, out: []i16) usize {
    const src_rate: u64 = s.source_rate.load(.acquire);
    const dst_rate: u64 = prime.native_rate;
    if (src_frames == 0) return 0;
    const max_out = out.len / 2;
    const denom: i64 = @intCast(dst_rate);
    const limit: u64 = @as(u64, src_frames) * dst_rate;
    var phase = s.rs_phase;
    var produced: usize = 0;
    while (phase < limit and produced < max_out) {
        const idx: usize = @intCast(phase / dst_rate);
        const frac: i64 = @intCast(phase % dst_rate);
        const inv_frac: i64 = denom - frac;
        const L0: i64 = if (idx == 0) s.rs_prev_l else src[(idx - 1) * 2];
        const R0: i64 = if (idx == 0) s.rs_prev_r else src[(idx - 1) * 2 + 1];
        const L1: i64 = src[idx * 2];
        const R1: i64 = src[idx * 2 + 1];
        out[produced * 2] = @intCast(@divTrunc(L0 * inv_frac + L1 * frac, denom));
        out[produced * 2 + 1] = @intCast(@divTrunc(R0 * inv_frac + R1 * frac, denom));
        produced += 1;
        phase += src_rate;
    }
    s.rs_phase = if (phase >= limit) phase - limit else 0;
    s.rs_prev_l = src[(src_frames - 1) * 2];
    s.rs_prev_r = src[(src_frames - 1) * 2 + 1];
    return produced;
}

/// Reports whether the output accepted the frames, was muted, or failed.
fn outputStaged(s: *State, buf: [*]const i16, frames: usize) audio_backoff.Outcome {
    switch (audio_ctl.output.load(.acquire)) {
        .sink => {
            if (audio_sink.sendAndLimit(buf, @intCast(frames))) return .sent;
            s.performance_counters.noteSendFailure();
            return .failed;
        },
        .none => return .muted,
    }
}

fn writeiFramesNative(s: *State, data: [*c]const i16, frames: usize) audio_backoff.Outcome {
    if (audio_ctl.output.load(.acquire) == .none) return .muted;

    var staged_frames: usize = frames;
    const src_rate = s.source_rate.load(.acquire);
    if (src_rate != 0 and src_rate != prime.native_rate) {
        staged_frames = resampleStereoLinear(s, data, frames, scratch_buf[0..]);
    } else {
        const cap = scratch_buf.len / 2;
        staged_frames = @min(frames, cap);
        @memcpy(scratch_buf[0 .. staged_frames * 2], data[0 .. staged_frames * 2]);
    }

    if (prime.native_channels == 1) {
        var i: usize = 0;
        while (i < staged_frames) : (i += 1) {
            const L: i32 = scratch_buf[i * 2];
            const R: i32 = scratch_buf[i * 2 + 1];
            scratch_buf[i] = @intCast(@divTrunc(L + R, 2));
        }
    }

    const volume_q = audio_ctl.pcm_volume_q.load(.acquire);
    if (volume_q != 4096) {
        const channels = prime.native_channels;
        const sample_count = staged_frames * channels;
        const vol: i32 = @intCast(volume_q);
        var i: usize = 0;
        while (i < sample_count) : (i += 1) {
            const scaled: i32 = @divTrunc(@as(i32, scratch_buf[i]) * vol, 4096);
            scratch_buf[i] = @intCast(std.math.clamp(scaled, @as(i32, std.math.minInt(i16)), @as(i32, std.math.maxInt(i16))));
        }
    }

    return outputStaged(s, &scratch_buf, staged_frames);
}

/// Primes audio and reports availability.
pub fn primeOnce(sample_rate: u32) bool {
    _ = sample_rate;
    audio_sink.setLogger(sinkLog);
    prime.native_rate = 48000;
    prime.native_channels = 1;
    prime.period_frames = WRITER_PERIOD_FRAMES;
    if (audio_sink.prime(48000, .mono, PRIME_LATENCY_MS)) {
        argonrun_log.info("audio: output primed (background)");
        return true;
    }
    argonrun_log.warn("audio: output prime failed — running silent");
    return false;
}

fn primeThreadFn(sample_rate: u32) void {
    prime.ok = primeOnce(sample_rate);
}

/// Starts asynchronous audio priming with fallback.
pub fn primeAsync(sample_rate: u32) void {
    prime.thread = std.Thread.spawn(audio_thread_config, primeThreadFn, .{sample_rate}) catch {
        prime.ok = primeOnce(sample_rate);
        return;
    };
}

/// Reports whether a priming thread is still unjoined.
pub fn primePending() bool {
    return prime.thread != null;
}

/// Joins priming and reports its result.
pub fn ensurePrimed() bool {
    if (prime.thread) |t| {
        t.join();
        prime.thread = null;
    }
    return prime.ok;
}

/// Resets audio state for a game.
pub fn startGame(s: *State, core_sample_rate: u32) void {
    _ = ensurePrimed();
    s.source_rate.store(core_sample_rate, .release);

    s.rs_phase = 0;
    s.rs_prev_l = 0;
    s.rs_prev_r = 0;

    s.ring_head.store(0, .release);
    s.ring_tail.store(0, .release);
    s.performance_counters.reset();

    s.ff_mute.store(false, .release);

    s.ff_flush_requested.store(false, .release);

    s.writer_start_attempted = false;
    s.single_accum_frames = 0;

    if (audio_sink.isLoaded()) {
        audio_sink.beginSend(48000, .mono, 25);
        audio_ctl.output.store(.sink, .release);
    }
}

/// Returns an atomic snapshot of the current game's audio diagnostics.
pub fn performanceStats() audio_perf.Snapshot {
    const s = bound orelse return .{};
    return s.performance_counters.snapshot();
}

/// Stops writers and releases audio output.
pub fn stopGame(s: *State) void {
    s.writer_start_attempted = false;
    stopWriterThread(s);
    if (audio_ctl.output.load(.acquire) == .sink) audio_sink.stopSend();
    audio_ctl.output.store(.none, .release);
}

/// Main-thread staging that batches single-sample callbacks into ring pushes.
var single_accum_buf: [4096]i16 = undefined;
const SINGLE_FLUSH_FRAMES: usize = 512;

/// Buffers one C ABI sample.
pub fn audioSampleCallback(left: i16, right: i16) callconv(.c) void {
    const s = bound orelse return;
    if (audio_ctl.output.load(.acquire) == .none) return;
    if (s.writer_thread != null) {
        const frame = [2]i16{ left, right };
        ringPush(s, &frame, 1);
        return;
    }

    if (s.single_accum_frames * 2 + 1 < single_accum_buf.len) {
        single_accum_buf[s.single_accum_frames * 2] = left;
        single_accum_buf[s.single_accum_frames * 2 + 1] = right;
        s.single_accum_frames += 1;
    }
    if (s.single_accum_frames >= SINGLE_FLUSH_FRAMES) {
        ringPush(s, &single_accum_buf, s.single_accum_frames);
        s.single_accum_frames = 0;
        if (!s.writer_start_attempted) {
            s.writer_start_attempted = true;
            startWriterThread(s);
        }
    }
}

/// Buffers C ABI frames; returns acceptance.
pub fn audioSampleBatchCallback(data: [*c]const i16, frames: usize) callconv(.c) usize {
    const s = bound orelse return frames;
    if (audio_ctl.output.load(.acquire) == .none) return frames;
    ringPush(s, data, frames);
    if (s.writer_thread == null and !s.writer_start_attempted) {
        s.writer_start_attempted = true;
        startWriterThread(s);
    }
    return frames;
}
