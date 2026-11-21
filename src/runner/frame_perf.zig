//! Accounts per-frame work time, frame skipping, and periodic performance logging.
const std = @import("std");
const video = @import("video/root.zig");
const argonrun_log = @import("runner_log");
const monotonicNs = @import("clock").monotonicNs;

const SKIP_CAP: u32 = 1;

/// Returns whether an over-budget frame starts a skip; never while fast-forward paces or recording.
pub fn startsSkip(elapsed_ns: u64, frame_target_ns: u64, ff_pace_active: bool, recording: bool) bool {
    return !ff_pace_active and !recording and elapsed_ns > frame_target_ns;
}

/// Holds counters for the current 600-frame window and the skip streak.
pub const FramePerf = struct {
    /// Enables periodic performance log lines.
    log_enabled: bool,
    /// Sums frame work time in the window.
    work_ns: u64 = 0,
    /// Records the slowest frame in the window.
    max_ns: u64 = 0,
    /// Counts frames over budget in the window.
    over: u32 = 0,
    /// Counts frames in the window.
    frames: u32 = 0,
    /// Counts skipped frames in the window.
    skips: u32 = 0,
    /// Counts consecutive skipped frames.
    skip_count: u32 = 0,
    /// Records the first frame start of the window, or zero.
    window_start_ns: u64 = 0,

    /// Marks the window start on its first frame.
    pub fn beginFrame(self: *FramePerf, frame_start_ns: u64) void {
        if (self.window_start_ns == 0) self.window_start_ns = frame_start_ns;
    }

    /// Cancels any pending frame skip and its streak.
    pub fn clearSkip(self: *FramePerf, vs: *video.State) void {
        vs.flags.skip_frame = false;
        self.skip_count = 0;
    }

    /// Records frame work time, updates frame skipping, and returns the work end time.
    /// No skip starts while recording, since every core tick must be presented.
    pub fn endFrame(self: *FramePerf, vs: *video.State, frame_start_ns: u64, frame_target_ns: u64, deadline_ns: u64, ff_pace_active: bool, recording: bool) u64 {
        const work_end_ns = monotonicNs();
        const elapsed_ns = work_end_ns -| frame_start_ns;
        self.work_ns += elapsed_ns;
        if (elapsed_ns > self.max_ns) self.max_ns = elapsed_ns;
        if (elapsed_ns > frame_target_ns) self.over += 1;
        self.frames += 1;

        if (vs.flags.skip_frame) {
            self.skips += 1;
            if (monotonicNs() >= deadline_ns or self.skip_count >= SKIP_CAP) {
                vs.flags.skip_frame = false;
                self.skip_count = 0;
            } else {
                self.skip_count += 1;
            }
        } else {
            if (startsSkip(elapsed_ns, frame_target_ns, ff_pace_active, recording)) {
                vs.flags.skip_frame = true;
                self.skip_count = 1;
            }
        }
        return work_end_ns;
    }

    /// Logs and resets the window once it holds 600 frames.
    pub fn flushWindow(self: *FramePerf, vs: *video.State, work_end_ns: u64, frame_target_ns: u64) void {
        if (self.frames == 600) {
            video.samplePanStats();
            if (self.log_enabled) {
                const blit_avg_us: u64 = if (vs.perf.blit_frames > 0)
                    vs.perf.blit_ns_total / vs.perf.blit_frames / 1000
                else
                    0;
                const scale_avg_us: u64 = if (vs.perf.scale_frames > 0)
                    vs.perf.scale_ns_total / vs.perf.scale_frames / 1000
                else
                    0;
                const pan_avg_us: u64 = if (vs.perf.pan_frames > 0)
                    vs.perf.pan_ns_total / vs.perf.pan_frames / 1000
                else
                    0;
                const gpu_avg_us: u64 = if (vs.perf.pan_frames > 0)
                    vs.perf.gpu_ns_total / vs.perf.pan_frames / 1000
                else
                    0;
                const flip_avg_us: u64 = if (vs.perf.pan_frames > 0)
                    vs.perf.flip_ns_total / vs.perf.pan_frames / 1000
                else
                    0;
                const lease_avg_us: u64 = if (vs.perf.lease_frames > 0)
                    vs.perf.lease_ns_total / vs.perf.lease_frames / 1000
                else
                    0;
                const period_avg_us: u64 = (work_end_ns -| self.window_start_ns) / 600 / 1000;
                const raw_capture_avg_us: u64 = if (vs.perf.raw_capture_count > 0)
                    vs.perf.raw_capture_ns_total / vs.perf.raw_capture_count / 1000
                else
                    0;
                var pb: [512]u8 = undefined;
                const pm = if (vs.perf.blit_stage_timing_enabled) blk: {
                    const stage_frames = vs.perf.scale_frames;
                    const submission_avg_us: u64 = if (stage_frames > 0) vs.perf.submission_ns_total / stage_frames / 1000 else 0;
                    break :blk video.formatFramePerformanceLog(&pb, .{
                        .avg_us = self.work_ns / 600 / 1000,
                        .max_us = self.max_ns / 1000,
                        .budget_us = frame_target_ns / 1000,
                        .over_budget = self.over,
                        .skip_frames = self.skips,
                        .blit_avg_us = blit_avg_us,
                        .scale_avg_us = scale_avg_us,
                        .pan_avg_us = pan_avg_us,
                        .pan_frames = vs.perf.pan_frames,
                        .period_avg_us = period_avg_us,
                        .profile_enabled = true,
                        .raw_captures = vs.perf.raw_capture_count,
                        .raw_capture_avg_us = raw_capture_avg_us,
                        .submission_avg_us = submission_avg_us,
                        .gpu_avg_us = gpu_avg_us,
                        .flip_avg_us = flip_avg_us,
                        .lease_avg_us = lease_avg_us,
                    });
                } else video.formatFramePerformanceLog(&pb, .{
                    .avg_us = self.work_ns / 600 / 1000,
                    .max_us = self.max_ns / 1000,
                    .budget_us = frame_target_ns / 1000,
                    .over_budget = self.over,
                    .skip_frames = self.skips,
                    .blit_avg_us = blit_avg_us,
                    .scale_avg_us = scale_avg_us,
                    .pan_avg_us = pan_avg_us,
                    .pan_frames = vs.perf.pan_frames,
                    .period_avg_us = period_avg_us,
                    .profile_enabled = false,
                    .raw_captures = vs.perf.raw_capture_count,
                    .raw_capture_avg_us = raw_capture_avg_us,
                    .gpu_avg_us = gpu_avg_us,
                    .flip_avg_us = flip_avg_us,
                    .lease_avg_us = lease_avg_us,
                });
                argonrun_log.info(pm);
            }
            self.work_ns = 0;
            self.max_ns = 0;
            self.over = 0;
            self.skips = 0;
            self.frames = 0;
            vs.perf.blit_ns_total = 0;
            vs.perf.blit_frames = 0;
            vs.perf.scale_ns_total = 0;
            vs.perf.scale_frames = 0;
            video.resetRawCaptureWindow();
            vs.perf.submission_ns_total = 0;
            vs.perf.lease_ns_total = 0;
            vs.perf.lease_frames = 0;
            self.window_start_ns = 0;
        }
    }
};
