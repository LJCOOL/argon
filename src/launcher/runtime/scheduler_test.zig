//! Exercises scheduler behavior and regression cases.

const subject = @import("scheduler.zig");
const ArtRefreshState = subject.ArtRefreshState;
const artRefreshPollTimeout = subject.artRefreshPollTimeout;
const dar = subject.TestAccess.dar;
const device = subject.TestAccess.device;
const dispatchDueRepeats = subject.dispatchDueRepeats;
const fast_scroll = subject.TestAccess.fast_scroll;
const input = subject.TestAccess.input;
const input_dispatch = subject.TestAccess.input_dispatch;
const std = @import("std");

const browse = @import("browse");

const argon = @import("systems");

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
        .view_mode = .list,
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
