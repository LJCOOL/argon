//! Models launcher game-transition timing and panel offsets.

const std = @import("std");

/// Sets the duration of each launcher game transition.
pub const DURATION_NS: i64 = 200_000_000;
/// Sets the header's vertical travel distance.
pub const HEADER_TRAVEL_Y: f64 = 50.0;
/// Sets the footer's vertical travel distance.
pub const FOOTER_TRAVEL_Y: f64 = 56.0;

/// Identifies the currently active transition phase.
pub const Phase = enum {
    idle,
    leaving,
    returning,
};

/// Identifies the visual transition family currently being animated.
pub const Kind = enum {
    panels,
};

/// Supplies panel dimensions used for launcher transition travel.
pub const Layout = struct {
    /// Gives the launcher list panel width in pixels.
    list_width: f64,
    /// Gives the horizontal Cover Flow vertical travel distance in pixels.
    coverflow_height: f64 = 0.0,
    header_travel: f64 = HEADER_TRAVEL_Y,
    footer_travel: f64 = FOOTER_TRAVEL_Y,
};

/// Reports the panel offsets for one transition timestamp.
pub const Offsets = struct {
    /// Gives the header vertical offset in pixels.
    header_y: f64 = 0.0,
    /// Gives the footer vertical offset in pixels.
    footer_y: f64 = 0.0,
    /// Keeps horizontal coverflow cards stationary during game transitions.
    coverflow_y: f64 = 0.0,
    /// Gives cover opacity from transparent zero to fully opaque 255.
    coverflow_opacity: u8 = 255,
    /// Gives the list horizontal offset in pixels.
    list_x: f64 = 0.0,
    /// Gives theme blend opacity over the raw backdrop, from zero to fully blended 255.
    background_blend_opacity: u8 = 255,
};

/// Owns a transition phase and its monotonic start timestamp.
pub const State = struct {
    /// Reports the current transition phase.
    phase: Phase = .idle,
    /// Reports the visual transition family.
    kind: Kind = .panels,
    /// Stores the monotonic timestamp when the phase began.
    started_ns: i64 = 0,

    /// Starts a phase at the supplied monotonic timestamp.
    pub fn begin(self: *State, phase: Phase, started_ns: i64) void {
        self.phase = phase;
        self.kind = .panels;
        self.started_ns = started_ns;
    }

    /// Returns panel offsets interpolated for the supplied timestamp.
    pub fn offsets(self: State, now_ns: i64, layout: Layout) Offsets {
        return switch (self.phase) {
            .idle => .{},
            .leaving => leavingOffsets(progress(self, now_ns), layout),
            .returning => returningOffsets(progress(self, now_ns), layout),
        };
    }

    /// Reports whether an active transition reached its deadline.
    pub fn isComplete(self: State, now_ns: i64) bool {
        return self.phase != .idle and now_ns >= self.deadlineNs();
    }

    /// Returns the transition deadline or the maximum signed timestamp while idle.
    pub fn deadlineNs(self: State) i64 {
        return if (self.phase == .idle) std.math.maxInt(i64) else self.started_ns + DURATION_NS;
    }

    /// Returns the state to its idle phase.
    pub fn finish(self: *State) void {
        self.phase = .idle;
        self.kind = .panels;
    }
};

fn progress(state: State, now_ns: i64) f64 {
    if (now_ns <= state.started_ns) return 0.0;
    const elapsed_ns = now_ns - state.started_ns;
    return @min(1.0, @as(f64, @floatFromInt(elapsed_ns)) / @as(f64, @floatFromInt(DURATION_NS)));
}

fn easeInCubic(value: f64) f64 {
    return value * value * value;
}

fn easeOutCubic(value: f64) f64 {
    const inverse = 1.0 - value;
    return 1.0 - inverse * inverse * inverse;
}

fn leavingOffsets(value: f64, layout: Layout) Offsets {
    const eased = easeInCubic(value);
    return .{
        .header_y = -layout.header_travel * eased,
        .footer_y = layout.footer_travel * eased,
        .coverflow_opacity = if (layout.coverflow_height > 0) @intFromFloat(@round(255.0 * (1.0 - eased))) else 255,
        .list_x = -layout.list_width * eased,
        .background_blend_opacity = @intFromFloat(@round(255.0 * (1.0 - eased))),
    };
}

fn returningOffsets(value: f64, layout: Layout) Offsets {
    const eased = 1.0 - easeOutCubic(value);
    return .{
        .header_y = -layout.header_travel * eased,
        .footer_y = layout.footer_travel * eased,
        .coverflow_opacity = if (layout.coverflow_height > 0) @intFromFloat(@round(255.0 * (1.0 - eased))) else 255,
        .list_x = -layout.list_width * eased,
        .background_blend_opacity = @intFromFloat(@round(255.0 * (1.0 - eased))),
    };
}
