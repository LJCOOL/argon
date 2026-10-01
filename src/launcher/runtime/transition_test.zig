//! Exercises transition behavior and regression cases.

const subject = @import("transition.zig");
const DURATION_NS = subject.DURATION_NS;
const Layout = subject.Layout;
const Offsets = subject.Offsets;
const Phase = subject.Phase;
const State = subject.State;
const std = @import("std");

test "leaving offsets start at rest and end fully offscreen" {
    var state = State{};
    const layout = Layout{ .list_width = 752.0 };
    state.begin(.leaving, 1_000);

    try std.testing.expectEqual(Phase.leaving, state.phase);
    try std.testing.expectEqual(Offsets{}, state.offsets(1_000, layout));

    const middle = state.offsets(1_000 + DURATION_NS / 2, layout);
    try std.testing.expect(middle.header_y < 0.0);
    try std.testing.expect(middle.footer_y > 0.0);
    try std.testing.expect(middle.list_x < 0.0);

    const end = state.offsets(1_000 + DURATION_NS, layout);
    try std.testing.expectApproxEqAbs(-50.0, end.header_y, 0.001);
    try std.testing.expectApproxEqAbs(56.0, end.footer_y, 0.001);
    try std.testing.expectApproxEqAbs(-752.0, end.list_x, 0.001);
    try std.testing.expect(state.isComplete(1_000 + DURATION_NS));
}

test "returning offsets start offscreen and end at rest" {
    var state = State{};
    const layout = Layout{ .list_width = 752.0 };
    state.begin(.returning, 2_000);

    const start = state.offsets(2_000, layout);
    try std.testing.expectApproxEqAbs(-50.0, start.header_y, 0.001);
    try std.testing.expectApproxEqAbs(56.0, start.footer_y, 0.001);
    try std.testing.expectApproxEqAbs(-752.0, start.list_x, 0.001);

    try std.testing.expectEqual(Offsets{}, state.offsets(2_000 + DURATION_NS, layout));
    state.finish();
    try std.testing.expectEqual(Phase.idle, state.phase);
}

test "coverflow offsets move down when leaving and up when returning" {
    var state = State{};
    const layout = Layout{ .list_width = 0.0, .coverflow_height = 560.0 };

    state.begin(.leaving, 3_000);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(3_000, layout).coverflow_y, 0.001);
    try std.testing.expectApproxEqAbs(560.0, state.offsets(3_000 + DURATION_NS, layout).coverflow_y, 0.001);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(3_000 + DURATION_NS, layout).list_x, 0.001);

    state.begin(.returning, 4_000);
    try std.testing.expectApproxEqAbs(560.0, state.offsets(4_000, layout).coverflow_y, 0.001);
    try std.testing.expectApproxEqAbs(0.0, state.offsets(4_000 + DURATION_NS, layout).coverflow_y, 0.001);
}

test "Brick transition uses scaled header footer and viewport travel" {
    var state = State{};
    state.begin(.leaving, 0);
    const layout = Layout{ .list_width = 1023.0, .coverflow_height = 768.0, .header_travel = 75.0, .footer_travel = 84.0 };
    const end = state.offsets(DURATION_NS, layout);
    try std.testing.expectApproxEqAbs(-75.0, end.header_y, 0.001);
    try std.testing.expectApproxEqAbs(84.0, end.footer_y, 0.001);
    try std.testing.expectApproxEqAbs(-1023.0, end.list_x, 0.001);
    try std.testing.expectApproxEqAbs(768.0, end.coverflow_y, 0.001);
}
