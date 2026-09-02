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

/// Reports whether a screen uses rapid coverflow behavior.
pub fn isFastScrollScreen(active: screen.Screen) bool {
    return switch (active) {
        .rom_browse, .save_browser => true,
        else => false,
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
        if (isFastScrollScreen(ctx.screen)) {
            fast.enter(now_ns, if (held_dir == .down) .down else .up);
            ctx.bg_pixels = null;
        }
        dispatch(dispatch_context, .{
            .time_sec = 0,
            .time_usec = 0,
            .type = input.EV_KEY,
            .code = if (held_dir == .down) device.config.KEY_DOWN else device.config.KEY_UP,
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
            const intent = input_dispatch.dispatch(self.ctx, event, &.{});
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
        .show_art = true,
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
