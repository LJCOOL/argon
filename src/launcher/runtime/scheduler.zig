//! Dispatches deterministic launcher repeats through the normal input path.

const std = @import("std");
const device = @import("device");
const input = @import("input");
const buttons = input.buttons;
const screen = @import("screen");

const input_dispatch = @import("input_dispatch");
const dar = @import("dar");
const fast_scroll = @import("fast_scroll");

const ART_REFRESH_POLL_MS: i32 = 16;

/// Tracks the latest ROM artwork request and whether its publication needs a repaint.
pub const ArtRefreshState = struct {
    /// Identifies the ROM list last submitted to the artwork worker.
    last_roms_ptr: usize = 0,
    /// Identifies the selected ROM last submitted to the artwork worker.
    last_selected: usize = std.math.maxInt(usize),
    /// Keeps frame polling active until the requested artwork window is resolved.
    pending: bool = false,

    /// Clears request tracking so the next browse frame posts a fresh request.
    pub fn reset(self: *ArtRefreshState) void {
        self.* = .{};
    }
};

/// Reports whether a screen uses rapid coverflow behavior.
pub fn isFastScrollScreen(active: screen.Screen) bool {
    return switch (active) {
        .rom_browse => true,
        else => false,
    };
}

/// Caps input polling while artwork is pending so asynchronous publication can trigger a frame.
pub fn artRefreshPollTimeout(base_timeout_ms: i32, artwork_pending: bool) i32 {
    return if (artwork_pending) @min(base_timeout_ms, ART_REFRESH_POLL_MS) else base_timeout_ms;
}

/// Reports whether a navigation direction follows the active screen's fast-scroll axis.
pub fn usesFastDirection(ctx: *const input_dispatch.Ctx, direction: dar.NavDir) bool {
    return switch (ctx.screen) {
        .rom_browse => if (ctx.view_mode == .horizontal_coverflow)
            direction == .left or direction == .right
        else
            direction == .up or direction == .down,
        else => false,
    };
}

fn fastDirection(direction: dar.NavDir) fast_scroll.Direction {
    return switch (direction) {
        .up => .up,
        .right => .right,
        .down => .down,
        .left => .left,
    };
}

fn keyCodeForDirection(direction: dar.NavDir) u16 {
    return switch (direction) {
        .up => buttons.keycode(.up),
        .right => buttons.keycode(.right),
        .down => buttons.keycode(.down),
        .left => buttons.keycode(.left),
    };
}

/// Dispatches all due repeats and returns the number emitted.
pub fn dispatchDueRepeats(
    ctx: *input_dispatch.Ctx,
    ramp: *dar.RampState,
    fast: *fast_scroll.State,
    idle_last_activity_ns: *i64,
    now_ns: i64,
    dispatch_context: ?*anyopaque,
    dispatch: *const fn (?*anyopaque, input.InputEvent) void,
) u64 {
    var fired: u64 = 0;
    while (ramp.held != null and now_ns >= dar.nextStepDeadlineNs(ramp.hold_start_ns, ramp.steps_fired)) {
        const held_dir = ramp.held.?;
        ramp.steps_fired += 1;
        idle_last_activity_ns.* = now_ns;
        ctx.banner_msg = null;
        if (usesFastDirection(ctx, held_dir)) {
            fast.enter(now_ns, fastDirection(held_dir));
        }
        dispatch(dispatch_context, .{
            .time_sec = 0,
            .time_usec = 0,
            .type = input.EV_KEY,
            .code = keyCodeForDirection(held_dir),
            .value = input.EV_KEY_DOWN,
        });
        fired += 1;
    }
    return fired;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const dar = ModuleTestOwner.dar;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const fast_scroll = ModuleTestOwner.fast_scroll;
    /// Provides the original declaration for regression tests.
    pub const input = ModuleTestOwner.input;
    /// Provides the original declaration for regression tests.
    pub const input_dispatch = ModuleTestOwner.input_dispatch;
} else struct {};
