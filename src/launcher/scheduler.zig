//! Dispatches deterministic launcher repeats through the normal input path.

const std = @import("std");
const device = @import("device");
const input = @import("input");
const screen = @import("screen");
const browse = @import("browse");
const argon = @import("argon");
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
    /// Keeps frame polling active until the requested artwork identity is published.
    pending: bool = false,

    /// Clears request tracking so the next browse frame posts a fresh request.
    pub fn reset(self: *ArtRefreshState) void {
        self.* = .{};
    }
};

/// Reports whether a screen uses rapid coverflow behavior.
pub fn isFastScrollScreen(active: screen.Screen) bool {
    return switch (active) {
        .rom_browse, .save_browser => true,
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
        .save_browser => direction == .left or direction == .right,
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
        .up => device.config.KEY_UP,
        .right => device.config.KEY_RIGHT,
        .down => device.config.KEY_DOWN,
        .left => device.config.KEY_LEFT,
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

test "scheduler emits fixed repeats through a launcher list handler" {
    const TestContext = struct {
        ctx: *input_dispatch.Ctx,

        fn dispatch(raw: ?*anyopaque, event: input.InputEvent) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            const intent = input_dispatch.dispatch(self.ctx, event);
            input_dispatch.applyIntent(self.ctx, intent);
        }
    };

    var system: argon.System = undefined;
    var consoles = [_]browse.ConsoleEntry{
        .{ .display_name = @constCast("A"), .system = &system, .rom_path = @constCast("/a") },
        .{ .display_name = @constCast("B"), .system = &system, .rom_path = @constCast("/b") },
        .{ .display_name = @constCast("C"), .system = &system, .rom_path = @constCast("/c") },
    };
    var ctx = input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .console_list = .{ .consoles = &consoles, .selected = 0, .scroll = 0 } },
    });
    defer ctx.deinit();
    var holder = TestContext{ .ctx = &ctx };
    var ramp: dar.RampState = .{ .held = .down };
    ramp.hold_start_ns = 0;
    var fast = fast_scroll.State{};
    var idle_last_activity_ns: i64 = 0;

    try std.testing.expectEqual(@as(u64, 0), dispatchDueRepeats(&ctx, &ramp, &fast, &idle_last_activity_ns, 399_999_999, &holder, TestContext.dispatch));
    try std.testing.expectEqual(@as(usize, 0), ctx.screen.console_list.selected);
    try std.testing.expectEqual(@as(u64, 3), dispatchDueRepeats(&ctx, &ramp, &fast, &idle_last_activity_ns, 560_000_000, &holder, TestContext.dispatch));
    try std.testing.expectEqual(@as(usize, 2), ctx.screen.console_list.selected);
    fast.enter(1_000, .down);
    try std.testing.expect(!fast.settle(200_000_999));
    try std.testing.expect(fast.settle(200_001_000));
    try std.testing.expect(!fast.settle(200_002_000));
}

test "scheduler emits the held horizontal key code" {
    var system: argon.System = undefined;
    var consoles = [_]browse.ConsoleEntry{
        .{ .display_name = @constCast("A"), .system = &system, .rom_path = @constCast("/a") },
        .{ .display_name = @constCast("B"), .system = &system, .rom_path = @constCast("/b") },
    };
    var ctx = input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .horizontal_coverflow,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &consoles,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
        } },
    });
    defer ctx.deinit();

    const Capture = struct {
        code: u16 = 0,

        fn dispatch(raw: ?*anyopaque, event: input.InputEvent) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.code = event.code;
        }
    };
    var capture = Capture{};
    var ramp: dar.RampState = .{ .held = .left };
    var fast = fast_scroll.State{};
    var idle_last_activity_ns: i64 = 0;

    try std.testing.expectEqual(@as(u64, 1), dispatchDueRepeats(&ctx, &ramp, &fast, &idle_last_activity_ns, dar.INITIAL_DELAY_NS, &capture, Capture.dispatch));
    try std.testing.expectEqual(device.config.KEY_LEFT, capture.code);
    try std.testing.expectEqual(fast_scroll.Direction.left, fast.direction.?);
}

test "artwork refresh keeps the launcher awake until publication" {
    try std.testing.expectEqual(@as(i32, 16), artRefreshPollTimeout(2_000, true));
    try std.testing.expectEqual(@as(i32, 0), artRefreshPollTimeout(0, true));
    try std.testing.expectEqual(@as(i32, 2_000), artRefreshPollTimeout(2_000, false));
}

test "artwork requests restart after the worker lifecycle boundary" {
    var state = ArtRefreshState{
        .last_roms_ptr = 42,
        .last_selected = 3,
        .pending = true,
    };
    state.reset();

    try std.testing.expectEqual(@as(usize, 0), state.last_roms_ptr);
    try std.testing.expectEqual(std.math.maxInt(usize), state.last_selected);
    try std.testing.expect(!state.pending);
    try std.testing.expect(fast_scroll.shouldRequestArt(.{}, false, 42, 3, state.last_roms_ptr, state.last_selected));
}
