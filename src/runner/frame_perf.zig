//! Accounts per-frame work time, frame skipping, and periodic performance logging.
const std = @import("std");
const video = @import("video.zig");
const argonrun_log = @import("log.zig");
const monotonicNs = @import("clock.zig").monotonicNs;

const SKIP_CAP: u32 = 1;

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
    pub fn clearSkip(self: *FramePerf) void {
        video.flags.skip_frame = false;
        self.skip_count = 0;
    }

    /// Records frame work time, updates frame skipping, and returns the work end time.
    pub fn endFrame(self: *FramePerf, frame_start_ns: u64, frame_target_ns: u64, deadline_ns: u64, ff_pace_active: bool) u64 {
        const work_end_ns = monotonicNs();
        const elapsed_ns = work_end_ns -| frame_start_ns;
        self.work_ns += elapsed_ns;
        if (elapsed_ns > self.max_ns) self.max_ns = elapsed_ns;
        if (elapsed_ns > frame_target_ns) self.over += 1;
        self.frames += 1;

        if (video.flags.skip_frame) {
            self.skips += 1;
            if (monotonicNs() >= deadline_ns or self.skip_count >= SKIP_CAP) {
                video.flags.skip_frame = false;
                self.skip_count = 0;
            } else {
                self.skip_count += 1;
            }
        } else {
            if (!ff_pace_active) {
                if (elapsed_ns > frame_target_ns) {
                    video.flags.skip_frame = true;
                    self.skip_count = 1;
                }
            }
        }
        return work_end_ns;
    }

    /// Logs and resets the window once it holds 600 frames.
    pub fn flushWindow(self: *FramePerf, work_end_ns: u64, frame_target_ns: u64) void {
        if (self.frames == 600) {
            video.samplePanStats();
            if (self.log_enabled) {
                const blit_avg_us: u64 = if (video.perf.blit_frames > 0)
                    video.perf.blit_ns_total / video.perf.blit_frames / 1000
                else
                    0;
                const scale_avg_us: u64 = if (video.perf.scale_frames > 0)
                    video.perf.scale_ns_total / video.perf.scale_frames / 1000
                else
                    0;
                const pan_avg_us: u64 = if (video.perf.pan_frames > 0)
                    video.perf.pan_ns_total / video.perf.pan_frames / 1000
                else
                    0;
                const period_avg_us: u64 = (work_end_ns -| self.window_start_ns) / 600 / 1000;
                const raw_capture_avg_us: u64 = if (video.perf.raw_capture_count > 0)
                    video.perf.raw_capture_ns_total / video.perf.raw_capture_count / 1000
                else
                    0;
                var pb: [512]u8 = undefined;
                const pm = if (video.perf.blit_stage_timing_enabled) blk: {
                    const stage_frames = video.perf.scale_frames;
                    const submission_avg_us: u64 = if (stage_frames > 0) video.perf.submission_ns_total / stage_frames / 1000 else 0;
                    break :blk video.formatFramePerformanceLog(&pb, .{
                        .avg_us = self.work_ns / 600 / 1000,
                        .max_us = self.max_ns / 1000,
                        .budget_us = frame_target_ns / 1000,
                        .over_budget = self.over,
                        .skip_frames = self.skips,
                        .blit_avg_us = blit_avg_us,
                        .scale_avg_us = scale_avg_us,
                        .pan_avg_us = pan_avg_us,
                        .pan_frames = video.perf.pan_frames,
                        .period_avg_us = period_avg_us,
                        .profile_enabled = true,
                        .raw_captures = video.perf.raw_capture_count,
                        .raw_capture_avg_us = raw_capture_avg_us,
                        .submission_avg_us = submission_avg_us,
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
                    .pan_frames = video.perf.pan_frames,
                    .period_avg_us = period_avg_us,
                    .profile_enabled = false,
                    .raw_captures = video.perf.raw_capture_count,
                    .raw_capture_avg_us = raw_capture_avg_us,
                });
                argonrun_log.info(pm);
            }
            self.work_ns = 0;
            self.max_ns = 0;
            self.over = 0;
            self.skips = 0;
            self.frames = 0;
            video.perf.blit_ns_total = 0;
            video.perf.blit_frames = 0;
            video.perf.scale_ns_total = 0;
            video.perf.scale_frames = 0;
            video.resetRawCaptureWindow();
            video.perf.submission_ns_total = 0;
            self.window_start_ns = 0;
        }
    }
};
