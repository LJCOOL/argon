//! Exercises frame loop behavior and regression cases.

const subject = @import("frame_loop.zig");
const dev_screenshot = subject.TestAccess.dev_screenshot;
const device = subject.TestAccess.device;
const resetIdleAfterReturn = subject.TestAccess.resetIdleAfterReturn;
const ControlIteration = subject.TestAccess.ControlIteration;
const FrameLoop = subject.FrameLoop;
const activeLayout = subject.TestAccess.activeLayout;
const idle = subject.TestAccess.idle;
const input_dispatch = subject.TestAccess.input_dispatch;
const input_runtime = subject.TestAccess.input_runtime;
const osd = subject.TestAccess.osd;
const pollTimeoutMs = subject.pollTimeoutMs;
const renderTargetOrientation = subject.TestAccess.renderTargetOrientation;
const runSteadyStateControls = subject.TestAccess.runSteadyStateControls;
const screenshotOrientation = subject.TestAccess.screenshotOrientation;
const appliesPanelOrder = subject.TestAccess.appliesPanelOrder;
const shouldRequestRunnerPoweroff = subject.TestAccess.shouldRequestRunnerPoweroff;
const std = @import("std");

var test_clock_ns: i64 = 0;

/// Advances an animation as one 60 Hz frame of real time would.
fn stepAnimation(loop: *FrameLoop, ctx: *input_dispatch.Ctx) void {
    test_clock_ns += 16_666_667;
    subject.TestAccess.advanceAnimation(loop, ctx, test_clock_ns);
}
const vol_brt = subject.TestAccess.vol_brt;
const layeredCandidate = subject.TestAccess.layeredCandidate;

const backend = @import("backend");

const tmpfs = @import("tmpfs");
const chrome = @import("chrome");
const z2d = @import("z2d");

test "OSD dismissal restores chrome before the launcher becomes idle" {
    osd.resetAnimState();
    defer osd.resetAnimState();
    var ctx = input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff808080, .foreground = 0xffffffff },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
    });
    defer ctx.deinit();
    const layout = activeLayout(&ctx);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    var zctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer zctx.deinit();
    const footer_index = @as(usize, layout.origin_y + layout.px(layout.viewport_height - @import("render_frame").Layout.footer_height)) * layout.screen_width;

    for ([_]bool{ false, true }) |layered| {
        @memset(surface.image_surface_argb.buf, .{ .a = if (layered) 0 else 255, .r = 0, .g = 0, .b = 0 });
        osd.get().active_osd = .volume;
        osd.get().anim_state = .dismissing;
        osd.get().anim_start_ns = 0;
        try std.testing.expect(subject.TestAccess.prepareChrome(&ctx, &surface, layout, layered, 0, 0) == null);
        try std.testing.expectEqual(osd.OsdType.none, osd.get().active_osd);
        try std.testing.expectEqual(@as(u8, 102), surface.image_surface_argb.buf[0].r);
        try chrome.drawFooter(&zctx, pixels, layout.screen_width, .console_list, ctx.theme, false, .nintendo, 0, layout, false);
        var footer_drawn = false;
        for (surface.image_surface_argb.buf[footer_index..]) |pixel| {
            if (pixel.r > 102) footer_drawn = true;
        }
        try std.testing.expect(footer_drawn);
        try std.testing.expectEqual(@as(i32, 2_000), pollTimeoutMs(.{ .now_ns = 0 }));
    }
}

test "active layout refreshes after a UI scale selection" {
    var ctx = input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .ui_scale = 1,
        .theme = .{},
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .system_settings = .{ .selected = 2, .scroll = 0 } },
    });
    defer ctx.deinit();
    try std.testing.expectEqual(@as(u8, 1), activeLayout(&ctx).scale);
    ctx.ui_scale = 2;
    try std.testing.expectEqual(@as(u8, 2), activeLayout(&ctx).scale);
    try std.testing.expectEqual(@as(u32, 44), activeLayout(&ctx).px(22));
}

test "game return restarts launcher idle time and clears a pending warning" {
    osd.resetAnimState();
    defer osd.resetAnimState();
    const returned_ns: i64 = 300_000_000_000;
    var input: input_runtime.InputRuntime = undefined;
    input.idle_last_activity_ns = 1_000_000_000;
    var loop: FrameLoop = undefined;
        loop.last_anim_ns = null;
    loop.input = &input;
    loop.idle_warning_active = true;
    loop.idle_warning_started_ns = 121_000_000_000;
    osd.triggerOsd(.warning, 10, 0, 10_000_000_000, loop.idle_warning_started_ns);

    resetIdleAfterReturn(&loop, returned_ns);

    try std.testing.expectEqual(returned_ns, input.idleLastActivityNs());
    try std.testing.expect(!loop.idle_warning_active);
    try std.testing.expectEqual(@as(i64, 0), loop.idle_warning_started_ns);
    try std.testing.expectEqual(osd.OsdType.none, osd.get().active_osd);
    try std.testing.expectEqual(idle.IdleAction.noop, idle.checkIdleTimerState(input.idleLastActivityNs(), loop.idle_warning_active, loop.idle_warning_started_ns, returned_ns + 119_000_000_000));
    try std.testing.expectEqual(idle.IdleAction.enter_warning, idle.checkIdleTimerState(input.idleLastActivityNs(), loop.idle_warning_active, loop.idle_warning_started_ns, returned_ns + 120_000_000_000));
}

test "game return preserves other OSD content" {
    osd.resetAnimState();
    defer osd.resetAnimState();
    var input: input_runtime.InputRuntime = undefined;
    input.idle_last_activity_ns = 1;
    var loop: FrameLoop = undefined;
        loop.last_anim_ns = null;
    loop.input = &input;
    loop.idle_warning_active = false;
    loop.idle_warning_started_ns = 0;
    osd.triggerOsd(.volume, 50, 0, 1_000_000_000, 1);
    resetIdleAfterReturn(&loop, 2);
    try std.testing.expectEqual(osd.OsdType.volume, osd.get().active_osd);
}

test "runner shutdown requests poweroff only while the worker is running" {
    try std.testing.expect(shouldRequestRunnerPoweroff(.running));
    try std.testing.expect(!shouldRequestRunnerPoweroff(.poweroff_started));
}

test "poll timeout selects the earliest active deadline" {
    try std.testing.expectEqual(@as(i32, 5), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .frame_deadline_ns = 105_000_000,
        .repeat_deadline_ns = 120_000_000,
    }));
}

test "poll timeout defaults to two seconds when idle" {
    try std.testing.expectEqual(@as(i32, 2_000), pollTimeoutMs(.{ .now_ns = 0 }));
}

test "poll timeout clamps expired deadlines to zero" {
    try std.testing.expectEqual(@as(i32, 0), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .frame_deadline_ns = 99_000_000,
    }));
}

test "poll timeout includes the transition deadline" {
    try std.testing.expectEqual(@as(i32, 12), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .transition_deadline_ns = 112_000_000,
    }));
}

test "poll timeout keeps an active transition at frame cadence" {
    try std.testing.expectEqual(@as(i32, 16), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .transition_deadline_ns = 300_000_000,
    }));
}

test "pending artwork caps the poll timeout at the refresh interval" {
    try std.testing.expectEqual(@as(i32, 16), pollTimeoutMs(.{
        .now_ns = 0,
        .artwork_pending = true,
    }));
}

test "hardware target does not apply software rotation" {
    try std.testing.expect(!appliesPanelOrder(true));
    try std.testing.expect(appliesPanelOrder(false));
}

test "software fallback keeps the existing rotation" {
    try std.testing.expectEqual(.software, renderTargetOrientation(false));
    try std.testing.expectEqual(.hardware, renderTargetOrientation(true));
}

test "launcher screenshot orientation matches presentation target" {
    try std.testing.expectEqual(.panel_reversed, screenshotOrientation(false));
    try std.testing.expectEqual(.logical, screenshotOrientation(true));
}

test "quiet launcher status iterations do not discover controls" {
    backend.reset();
    tmpfs.resetControlDiscoveryReads();
    vol_brt.vol_pending_write = false;
    vol_brt.br_pending_write = false;

    for (0..120) |_| runSteadyStateControls(ControlIteration);
    try std.testing.expectEqual(@as(u32, 0), backend.volume.tmpfs_calls);
    try std.testing.expectEqual(@as(u32, 0), backend.brightness.tmpfs_calls);
    try std.testing.expectEqual(@as(u32, 0), backend.audio.calls);
    try std.testing.expectEqual(@as(u32, 0), tmpfs.controlDiscoveryReads());
}

test "list and coverflow animations remain continuous across repeats and reversal" {
    for ([_]@TypeOf(@as(input_dispatch.Ctx, undefined).view_mode){ .list, .vertical_coverflow, .horizontal_coverflow }) |mode| {
        var ctx = input_dispatch.Ctx.init(.{
            .allocator = std.testing.allocator,
            .io = std.testing.io,
            .in_fd_int = 0,
            .systems = &.{},
            .max_visible = 2,
            .theme = .{},
            .current_theme_name = .{},
            .saved_theme = .{},
            .view_mode = mode,
            .osd_last_read = 0,
            .brt_osd_last_read = 0,
            .screen = .{ .rom_browse = .{
                .consoles = &.{},
                .console_selected = 0,
                .console_scroll = 0,
                .roms = &.{},
                .selected = 1,
                .scroll = 0,
                .is_recents = false,
            } },
        });
        defer ctx.deinit();
        var loop: FrameLoop = undefined;
        loop.last_anim_ns = null;
        ctx.screen.rom_browse.selected = 2;
        ctx.screen.rom_browse.scroll = 1;
        ctx.snapTo(2);
        stepAnimation(&loop, &ctx);
        try std.testing.expect(ctx.current_scroll > 0 and ctx.current_scroll < 1);
        if (mode == .vertical_coverflow) {
            try std.testing.expectEqual(@as(usize, 1), ctx.cover_transition.cards[0].?.index);
            try std.testing.expectEqual(@as(usize, 2), ctx.cover_transition.cards[1].?.index);
            try std.testing.expect(ctx.cover_transition.cards[0].?.position < 0);
            try std.testing.expect(ctx.cover_transition.cards[1].?.position > 0);
            try std.testing.expect(ctx.cover_transition.cards[1].?.opacity > 0);
        }
        try std.testing.expectApproxEqAbs(@as(f32, 1), ctx.current_pos - ctx.current_scroll, 0.0001);

        const previous_scroll = ctx.current_scroll;
        const previous_position = ctx.current_pos;
        ctx.screen.rom_browse.selected = 3;
        ctx.screen.rom_browse.scroll = 2;
        ctx.snapTo(3);
        try std.testing.expectEqual(previous_scroll, ctx.current_scroll);
        try std.testing.expectEqual(previous_position, ctx.current_pos);
        stepAnimation(&loop, &ctx);
        try std.testing.expect(ctx.current_scroll > previous_scroll);
        try std.testing.expectApproxEqAbs(@as(f32, 1), ctx.current_pos - ctx.current_scroll, 0.0001);

        const reversing_scroll = ctx.current_scroll;
        ctx.screen.rom_browse.selected = 0;
        ctx.screen.rom_browse.scroll = 0;
        ctx.snapTo(0);
        try std.testing.expectEqual(reversing_scroll, ctx.current_scroll);
        stepAnimation(&loop, &ctx);
        try std.testing.expect(ctx.current_scroll < reversing_scroll);
        while (ctx.animating) stepAnimation(&loop, &ctx);
        try std.testing.expectEqual(@as(f32, 0), ctx.current_scroll);
        try std.testing.expectEqual(@as(f32, 0), ctx.current_pos);
        if (mode == .vertical_coverflow) {
            try std.testing.expect(ctx.cover_transition.cards[0] == null);
            try std.testing.expectEqual(@as(usize, 0), ctx.cover_transition.cards[1].?.index);
            try std.testing.expectEqual(@as(f32, 1), ctx.cover_transition.cards[1].?.opacity);
        }
    }
}

test "shoulder navigation renders intermediate animation frames and settles at its target" {
    const input = @import("input");
    const RomEntry = @typeInfo(@FieldType(@FieldType(@import("screen").Screen, "rom_browse"), "roms")).pointer.child;
    var roms: [32]RomEntry = undefined;
    for ([_]@TypeOf(@as(input_dispatch.Ctx, undefined).view_mode){ .list, .vertical_coverflow, .horizontal_coverflow }) |mode| {
        var ctx = input_dispatch.Ctx.init(.{
            .allocator = std.testing.allocator,
            .io = std.testing.io,
            .in_fd_int = 0,
            .systems = &.{},
            .max_visible = 5,
            .theme = .{},
            .current_theme_name = .{},
            .saved_theme = .{},
            .view_mode = mode,
            .osd_last_read = 0,
            .brt_osd_last_read = 0,
            .screen = .{ .rom_browse = .{
                .consoles = &.{},
                .console_selected = 0,
                .console_scroll = 0,
                .roms = &roms,
                .selected = 12,
                .scroll = 10,
                .is_recents = false,
            } },
        });
        defer ctx.deinit();
        ctx.settleTo(12);
        var loop: FrameLoop = undefined;
        loop.last_anim_ns = null;
        for ([_]u16{ device.config.KEY_R, device.config.KEY_L }) |code| {
            const start = ctx.current_pos;
            const start_scroll = ctx.current_scroll;
            _ = input_dispatch.dispatch(&ctx, input.InputEvent{
                .time_sec = 0,
                .time_usec = 0,
                .type = input.EV_KEY,
                .code = code,
                .value = input.EV_KEY_DOWN,
            });
            const target = ctx.target_pos;
            try std.testing.expect(ctx.animating);
            try std.testing.expectEqual(start, ctx.current_pos);
            try std.testing.expectEqual(start_scroll, ctx.current_scroll);
            stepAnimation(&loop, &ctx);
            try std.testing.expect(ctx.current_pos > @min(start, target));
            try std.testing.expect(ctx.current_pos < @max(start, target));
            var frames: usize = 1;
            while (ctx.animating and frames < 1000) : (frames += 1) {
                stepAnimation(&loop, &ctx);
            }
            try std.testing.expect(!ctx.animating);
            try std.testing.expectEqual(target, ctx.current_pos);
            try std.testing.expectEqual(ctx.targetScroll(), ctx.current_scroll);
        }
    }
}

test "Animations Off settles list and both coverflow modes without intermediate frames" {
    osd.get().animations_enabled = false;
    defer osd.resetState();
    for ([_]@TypeOf(@as(input_dispatch.Ctx, undefined).view_mode){ .list, .vertical_coverflow, .horizontal_coverflow }) |mode| {
        var ctx = input_dispatch.Ctx.init(.{
            .allocator = std.testing.allocator,
            .io = std.testing.io,
            .in_fd_int = 0,
            .systems = &.{},
            .max_visible = 2,
            .theme = .{},
            .current_theme_name = .{},
            .saved_theme = .{},
            .view_mode = mode,
            .osd_last_read = 0,
            .brt_osd_last_read = 0,
            .screen = .{ .rom_browse = .{
                .consoles = &.{},
                .console_selected = 0,
                .console_scroll = 0,
                .roms = &.{},
                .selected = 2,
                .scroll = 1,
            } },
        });
        defer ctx.deinit();
        ctx.snapTo(2);
        ctx.noteMarquee();
        try std.testing.expect(!ctx.animating);
        try std.testing.expectEqual(@as(f32, 2), ctx.current_pos);
        try std.testing.expectEqual(@as(f32, 1), ctx.current_scroll);
        try std.testing.expect(ctx.marquee_start_ns > 0);
        var loop: FrameLoop = undefined;
        loop.last_anim_ns = null;
        stepAnimation(&loop, &ctx);
        try std.testing.expectEqual(@as(f32, 2), ctx.current_pos);
    }
}

test "software rotation and screenshot orientation follow the panel" {
    inline for ([_]device.PanelOrientation{ .rotated_180, .upright }) |panel| {
        const rotated = panel == .rotated_180;
        try std.testing.expectEqual(rotated, subject.TestAccess.appliesPanelOrderFor(panel, false));
        try std.testing.expect(!subject.TestAccess.appliesPanelOrderFor(panel, true));
        try std.testing.expectEqual(if (rotated) dev_screenshot.CaptureOrientation.panel_reversed else .logical, subject.TestAccess.screenshotOrientationFor(panel, false));
        try std.testing.expectEqual(dev_screenshot.CaptureOrientation.logical, subject.TestAccess.screenshotOrientationFor(panel, true));
    }
}

test "background copy reverses pixel order only for a rotated panel" {
    const count = @as(usize, device.config.screen_width) * device.config.screen_height;
    const source = try std.testing.allocator.alloc(z2d.pixel.ARGB, count);
    defer std.testing.allocator.free(source);
    const destination = try std.testing.allocator.alloc(z2d.pixel.ARGB, count);
    defer std.testing.allocator.free(destination);
    for (source, 0..) |*pixel, i| pixel.* = .{ .r = @truncate(i), .g = @truncate(i >> 8), .b = @truncate(i >> 16), .a = 0xff };

    inline for ([_]device.PanelOrientation{ .rotated_180, .upright }) |panel| {
        @memset(destination, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
        subject.TestAccess.copyBackgroundForTargetFor(panel, destination, source, true);
        const first = if (panel == .rotated_180) count - 1 else 0;
        const last = count - 1 - first;
        try std.testing.expectEqual(source[0], destination[first]);
        try std.testing.expectEqual(source[count - 1], destination[last]);
        try std.testing.expectEqual(source[12345], destination[if (panel == .rotated_180) count - 1 - 12345 else 12345]);

        subject.TestAccess.copyBackgroundForTargetFor(panel, destination, source, false);
        try std.testing.expectEqual(source[12345], destination[12345]);
    }
}

test "every launcher screen is a layered candidate so backdrops fade everywhere" {
    try std.testing.expect(layeredCandidate(true, false));
}

test "layered candidate still requires lease and no pending screenshot" {
    try std.testing.expect(!layeredCandidate(false, false));
    try std.testing.expect(!layeredCandidate(true, true));
}

test "animation progress follows elapsed time, not frame count" {
    const animStep = subject.TestAccess.animStep;
    // Two 60 ms frames cover the same ground as eight 15 ms frames.
    var slow: f32 = 0;
    for (0..2) |_| slow = animStep(slow, 60 * std.time.ns_per_ms);
    var fast: f32 = 0;
    for (0..8) |_| fast = animStep(fast, 15 * std.time.ns_per_ms);
    try std.testing.expectApproxEqAbs(slow, fast, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), animStep(0, 60 * std.time.ns_per_ms), 0.0001);
}

test "a stalled frame advances an animation by at most 100 ms" {
    const animStep = subject.TestAccess.animStep;
    try std.testing.expectApproxEqAbs(animStep(0, 100 * std.time.ns_per_ms), animStep(0, 5 * std.time.ns_per_s), 0.0001);
    try std.testing.expectEqual(@as(f32, 0.25), animStep(0.25, -1));
}

test "recording animation clock advances one frame per rendered frame" {
    const animElapsedNs = subject.animElapsedNs;
    try std.testing.expectEqual(subject.TestAccess.FRAME_NS, animElapsedNs(true, 0, 5_000_000_000));
    try std.testing.expectEqual(subject.TestAccess.FRAME_NS, animElapsedNs(true, null, 5_000_000_000));
    try std.testing.expectEqual(@as(i64, 40_000_000), animElapsedNs(false, 0, 40_000_000));
    try std.testing.expectEqual(subject.TestAccess.FRAME_NS, animElapsedNs(false, null, 40_000_000));
}

test "recording orientation follows the screenshot rule" {
    inline for ([_]device.PanelOrientation{ .rotated_180, .upright }) |panel| {
        const rotated = panel == .rotated_180;
        try std.testing.expectEqual(if (rotated) subject.TestAccess.dev_recording.Orientation.panel_reversed else .logical, subject.TestAccess.recordingOrientationFor(panel, false));
        try std.testing.expectEqual(subject.TestAccess.dev_recording.Orientation.logical, subject.TestAccess.recordingOrientationFor(panel, true));
    }
}

test "recording clock advances UI time one frame per tick regardless of wall time" {
    const f = subject.TestAccess.FRAME_NS;
    var clock: subject.TestAccess.RecordClock = .{};
    clock.sync(true, 1_000_000_000);
    try std.testing.expect(clock.due(1_000_000_000));
    try std.testing.expectEqual(@as(i64, 1_000_000_000), clock.uiNowNs());
    clock.completeTick();
    // Input wakes the loop between ticks: not due, UI time unchanged.
    try std.testing.expect(!clock.due(1_000_000_000 + f - 1));
    try std.testing.expectEqual(1_000_000_000 + f, clock.uiNowNs());
    // A slow write leaves wall time far ahead; each tick still advances exactly one frame.
    try std.testing.expect(clock.due(9_000_000_000));
    clock.completeTick();
    try std.testing.expectEqual(1_000_000_000 + 2 * f, clock.uiNowNs());
    clock.sync(true, 9_000_000_000);
    try std.testing.expectEqual(1_000_000_000 + 2 * f, clock.uiNowNs());
    // Stop then restart: the schedule restarts from the new wall time, no stale backlog.
    clock.sync(false, 9_000_000_000);
    try std.testing.expect(!clock.due(9_000_000_000));
    clock.sync(true, 20_000_000_000);
    try std.testing.expectEqual(@as(i64, 20_000_000_000), clock.uiNowNs());
    clock.completeTick();
    try std.testing.expect(!clock.due(20_000_000_000 + f - 1));
}

test "UI clock override drives OSD and launch transition by one frame step" {
    const screen_mod = @import("screen");
    const f = subject.TestAccess.FRAME_NS;
    defer screen_mod.setUiClock(null);
    screen_mod.setUiClock(5_000_000_000);
    try std.testing.expectEqual(@as(i64, 5_000_000_000), screen_mod.uiNowNs());
    screen_mod.setUiClock(5_000_000_000 + f);
    try std.testing.expectEqual(5_000_000_000 + f, screen_mod.uiNowNs());
    screen_mod.setUiClock(null);
    try std.testing.expect(screen_mod.uiNowNs() != 5_000_000_000 + f);
}

test "recording holds the idle timer awake" {
    const stepIdle = subject.TestAccess.stepIdle;
    var recording: idle.IdleTimer = .{ .last_activity_ns = 1 };
    try std.testing.expectEqual(idle.IdleAction.noop, stepIdle(&recording, true, 500_000_000_000));
    var normal: idle.IdleTimer = .{ .last_activity_ns = 1 };
    try std.testing.expect(stepIdle(&normal, false, 500_000_000_000) != .noop);
}

test "recording forces flat frames so every frame is captured" {
    try std.testing.expect(!layeredCandidate(true, subject.TestAccess.captureBlocksLayers(false, true)));
    try std.testing.expect(layeredCandidate(true, subject.TestAccess.captureBlocksLayers(false, false)));
}

test "recording clock re-anchors to wall time after a game returns" {
    const f = subject.TestAccess.FRAME_NS;
    var clock: subject.TestAccess.RecordClock = .{};
    clock.sync(true, 1_000_000_000);
    clock.completeTick();
    const sim_before = clock.uiNowNs();
    // A game ran in-process for a minute.
    clock.reanchor(61_000_000_000);
    try std.testing.expect(clock.due(61_000_000_000));
    clock.completeTick();
    try std.testing.expect(!clock.due(61_000_000_000 + f - 1));
    // Simulated UI time continues from where the take left the launcher.
    try std.testing.expectEqual(sim_before + f, clock.uiNowNs());
}
