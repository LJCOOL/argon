//! Applies fast-forward input, audio and present throttling, and pacing target changes.
const input = @import("runner_input");
const osd = @import("osd");
const ff = @import("runner_ff");
const audio = @import("audio/root.zig");
const video = @import("video/root.zig");
const frame_pacing = @import("frame_pacing.zig");
const FramePerf = @import("frame_perf.zig").FramePerf;
const monotonicNs = @import("clock").monotonicNs;

/// Remembers fast-forward state across frames.
pub const FfPacing = struct {
    /// Remembers the pacing mode used for the last deadline.
    pace_prev: bool = false,
    /// Remembers the last fast-forward activity to detect edges.
    prev_active: bool = false,
    /// Records the last presented fast-forward frame time.
    last_present_ns: u64 = 0,

    /// Handles fast-forward input, audio muting and present throttling; returns whether to pace fast.
    pub fn update(self: *FfPacing, input_state: *input.State, perf: *FramePerf, vs: *video.State) bool {
        const ff_toggle_edge = input.consumePendingFfToggle(input_state);
        const ff_hold_edge = input.consumePendingFfHold(input_state);
        if (ff.ff_momentary and !input_state.menu_held) ff.endHold();
        if (osd.get().active_osd != .settings) {
            if (ff_toggle_edge) ff.tapToggle();
            if (ff_hold_edge and input_state.r_chord_live) ff.engageHold();
        }

        const ff_pace_active = ff.ff_active and osd.get().active_osd != .settings;

        if (ff.ff_active != self.prev_active) {
            if (ff.ff_active) {
                audio.setFastForwardMute(true);
                audio.ffRingFlush();
                perf.clearSkip(vs);
            } else {
                audio.ffRingFlush();
                audio.setFastForwardMute(false);
            }
            self.prev_active = ff.ff_active;
        }

        if (ff_pace_active and self.last_present_ns != 0 and monotonicNs() - self.last_present_ns < 16_666_666) {
            vs.flags.ff_suppress_present = true;
        } else {
            vs.flags.ff_suppress_present = false;
            if (ff_pace_active) self.last_present_ns = monotonicNs();
        }
        if (!ff_pace_active) self.last_present_ns = 0;
        return ff_pace_active;
    }

    /// Paces to the next deadline, restarting it when the pacing mode changes.
    pub fn pace(self: *FfPacing, deadline_ns: *u64, ff_pace_active: bool, frame_target_ns: u64) void {
        const ff_target_ns: u64 = frame_target_ns / ff.FF_FRAME_CAP;
        const pace_target_ns: u64 = if (ff_pace_active) ff_target_ns else frame_target_ns;
        if (ff_pace_active != self.pace_prev) {
            deadline_ns.* = monotonicNs() + pace_target_ns;
            self.pace_prev = ff_pace_active;
        } else {
            frame_pacing.pace(deadline_ns, pace_target_ns);
        }
    }
};
