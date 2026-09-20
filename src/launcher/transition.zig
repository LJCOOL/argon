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
    save_state_zoom,
};

/// Supplies panel dimensions used for launcher transition travel.
pub const Layout = struct {
    /// Gives the launcher list panel width in pixels.
    list_width: f64,
    /// Gives the launcher media panel width in pixels.
    media_width: f64,
    /// Gives the vertical coverflow travel distance in pixels.
    coverflow_height: f64 = 0.0,
};

/// Reports the panel offsets for one transition timestamp.
pub const Offsets = struct {
    /// Gives the header vertical offset in pixels.
    header_y: f64 = 0.0,
    /// Gives the footer vertical offset in pixels.
    footer_y: f64 = 0.0,
    /// Gives the horizontal coverflow vertical offset in pixels.
    coverflow_y: f64 = 0.0,
    /// Gives the list horizontal offset in pixels.
    list_x: f64 = 0.0,
    /// Gives the media horizontal offset in pixels.
    media_x: f64 = 0.0,
    /// Gives the save-state screenshot zoom progress from card to fullscreen.
    save_state_zoom: f64 = 0.0,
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

    /// Starts a save-state screenshot zoom transition at the supplied timestamp.
    pub fn beginSaveStateZoom(self: *State, phase: Phase, started_ns: i64) void {
        self.phase = phase;
        self.kind = .save_state_zoom;
        self.started_ns = started_ns;
    }

    /// Returns panel offsets interpolated for the supplied timestamp.
    pub fn offsets(self: State, now_ns: i64, layout: Layout) Offsets {
        if (self.kind == .save_state_zoom) {
            return .{ .save_state_zoom = saveStateZoomProgress(self, now_ns) };
        }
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

fn saveStateZoomProgress(state: State, now_ns: i64) f64 {
    const value = progress(state, now_ns);
    return switch (state.phase) {
        .leaving => easeInCubic(value),
        .returning => 1.0 - easeOutCubic(value),
        .idle => 0.0,
    };
}

fn leavingOffsets(value: f64, layout: Layout) Offsets {
    const eased = easeInCubic(value);
    return .{
        .header_y = -HEADER_TRAVEL_Y * eased,
        .footer_y = FOOTER_TRAVEL_Y * eased,
        .coverflow_y = layout.coverflow_height * eased,
        .list_x = -layout.list_width * eased,
        .media_x = layout.media_width * eased,
    };
}

fn returningOffsets(value: f64, layout: Layout) Offsets {
    const eased = 1.0 - easeOutCubic(value);
    return .{
        .header_y = -HEADER_TRAVEL_Y * eased,
        .footer_y = FOOTER_TRAVEL_Y * eased,
        .coverflow_y = layout.coverflow_height * eased,
        .list_x = -layout.list_width * eased,
        .media_x = layout.media_width * eased,
    };
}

test "leaving offsets start at rest and end fully offscreen" {
    var state = State{};
    const layout = Layout{ .list_width = 452.0, .media_width = 300.0 };
    state.begin(.leaving, 1_000);

    try std.testing.expectEqual(Phase.leaving, state.phase);
    try std.testing.expectEqual(Offsets{}, state.offsets(1_000, layout));

    const middle = state.offsets(1_000 + DURATION_NS / 2, layout);
    try std.testing.expect(middle.header_y < 0.0);
    try std.testing.expect(middle.footer_y > 0.0);
    try std.testing.expect(middle.list_x < 0.0);
    try std.testing.expect(middle.media_x > 0.0);

    const end = state.offsets(1_000 + DURATION_NS, layout);
    try std.testing.expectApproxEqAbs(-50.0, end.header_y, 0.001);
    try std.testing.expectApproxEqAbs(56.0, end.footer_y, 0.001);
    try std.testing.expectApproxEqAbs(-452.0, end.list_x, 0.001);
    try std.testing.expectApproxEqAbs(300.0, end.media_x, 0.001);
    try std.testing.expect(state.isComplete(1_000 + DURATION_NS));
}

test "returning offsets start offscreen and end at rest" {
    var state = State{};
    const layout = Layout{ .list_width = 300.0, .media_width = 452.0 };
    state.begin(.returning, 2_000);

    const start = state.offsets(2_000, layout);
    try std.testing.expectApproxEqAbs(-50.0, start.header_y, 0.001);
    try std.testing.expectApproxEqAbs(56.0, start.footer_y, 0.001);
    try std.testing.expectApproxEqAbs(-300.0, start.list_x, 0.001);
    try std.testing.expectApproxEqAbs(452.0, start.media_x, 0.001);

    try std.testing.expectEqual(Offsets{}, state.offsets(2_000 + DURATION_NS, layout));
    state.finish();
    try std.testing.expectEqual(Phase.idle, state.phase);
}

test "coverflow offsets move down when leaving and up when returning" {
    var state = State{};
    const layout = Layout{ .list_width = 0.0, .media_width = 0.0, .coverflow_height = 560.0 };

    state.begin(.leaving, 3_000);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(3_000, layout).coverflow_y, 0.001);
    try std.testing.expectApproxEqAbs(560.0, state.offsets(3_000 + DURATION_NS, layout).coverflow_y, 0.001);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(3_000 + DURATION_NS, layout).list_x, 0.001);

    state.begin(.returning, 4_000);
    try std.testing.expectApproxEqAbs(560.0, state.offsets(4_000, layout).coverflow_y, 0.001);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(4_000 + DURATION_NS, layout).coverflow_y, 0.001);
}

test "save-state zoom grows on launch and shrinks on return" {
    var state = State{};
    const layout = Layout{ .list_width = 0.0, .media_width = 0.0 };

    state.beginSaveStateZoom(.leaving, 5_000);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(5_000, layout).save_state_zoom, 0.001);
    const launch_middle = state.offsets(5_000 + DURATION_NS / 2, layout).save_state_zoom;
    try std.testing.expect(launch_middle > 0.0 and launch_middle < 1.0);
    try std.testing.expectApproxEqAbs(1.0, state.offsets(5_000 + DURATION_NS, layout).save_state_zoom, 0.001);

    state.beginSaveStateZoom(.returning, 6_000);
    try std.testing.expectApproxEqAbs(1.0, state.offsets(6_000, layout).save_state_zoom, 0.001);
    const return_middle = state.offsets(6_000 + DURATION_NS / 2, layout).save_state_zoom;
    try std.testing.expect(return_middle > 0.0 and return_middle < 1.0);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(6_000 + DURATION_NS, layout).save_state_zoom, 0.001);
}
