//! Exercises frame loop behavior and regression cases.

const subject = @import("frame_loop.zig");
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
const shouldApplySoftwareRotation = subject.TestAccess.shouldApplySoftwareRotation;
const shouldRequestRunnerPoweroff = subject.TestAccess.shouldRequestRunnerPoweroff;
const std = @import("std");
const vol_brt = subject.TestAccess.vol_brt;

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
        .current_theme_name = null,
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
        osd.active_osd = .volume;
        osd.anim_state = .dismissing;
        osd.anim_start_ns = 0;
        try std.testing.expect(subject.TestAccess.prepareChrome(&ctx, &surface, layout, layered) == null);
        try std.testing.expectEqual(osd.OsdType.none, osd.active_osd);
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
        .current_theme_name = null,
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
    loop.input = &input;
    loop.idle_warning_active = true;
    loop.idle_warning_started_ns = 121_000_000_000;
    osd.triggerOsd(.warning, 10, 0, 10_000_000_000, loop.idle_warning_started_ns);

    resetIdleAfterReturn(&loop, returned_ns);

    try std.testing.expectEqual(returned_ns, input.idleLastActivityNs());
    try std.testing.expect(!loop.idle_warning_active);
    try std.testing.expectEqual(@as(i64, 0), loop.idle_warning_started_ns);
    try std.testing.expectEqual(osd.OsdType.none, osd.active_osd);
    try std.testing.expectEqual(idle.IdleAction.noop, idle.checkIdleTimerState(input.idleLastActivityNs(), loop.idle_warning_active, loop.idle_warning_started_ns, returned_ns + 119_000_000_000));
    try std.testing.expectEqual(idle.IdleAction.enter_warning, idle.checkIdleTimerState(input.idleLastActivityNs(), loop.idle_warning_active, loop.idle_warning_started_ns, returned_ns + 120_000_000_000));
}

test "game return preserves other OSD content" {
    osd.resetAnimState();
    defer osd.resetAnimState();
    var input: input_runtime.InputRuntime = undefined;
    input.idle_last_activity_ns = 1;
    var loop: FrameLoop = undefined;
    loop.input = &input;
    loop.idle_warning_active = false;
    loop.idle_warning_started_ns = 0;
    osd.triggerOsd(.volume, 50, 0, 1_000_000_000, 1);
    resetIdleAfterReturn(&loop, 2);
    try std.testing.expectEqual(osd.OsdType.volume, osd.active_osd);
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
    try std.testing.expect(!shouldApplySoftwareRotation(true));
    try std.testing.expect(shouldApplySoftwareRotation(false));
}

test "software fallback keeps the existing rotation" {
    try std.testing.expectEqual(.software, renderTargetOrientation(false));
    try std.testing.expectEqual(.hardware, renderTargetOrientation(true));
}

test "launcher screenshot orientation matches presentation target" {
    try std.testing.expectEqual(.framebuffer_rotated_180, screenshotOrientation(false));
    try std.testing.expectEqual(.logical, screenshotOrientation(true));
}

test "launch presenter lifecycle drains before execution and resumes only after return" {
    const source = @embedFile("frame_loop.zig");
    const wait = std.mem.indexOf(u8, source, "presenter.waitForIdle();") orelse return error.TestUnexpectedResult;
    const drain = std.mem.indexOfPos(u8, source, wait, "self.drainPresenterCompletions();") orelse return error.TestUnexpectedResult;
    const stop = std.mem.indexOfPos(u8, source, drain, "presenter.stop();") orelse return error.TestUnexpectedResult;
    const execute = std.mem.indexOfPos(u8, source, stop, "const outcome = try self.launch.executePending") orelse return error.TestUnexpectedResult;
    const returning = std.mem.indexOfPos(u8, source, execute, "if (outcome == .returning)") orelse return error.TestUnexpectedResult;
    const resume_pos = std.mem.indexOfPos(u8, source, returning, "presenter.@\"resume\"();") orelse return error.TestUnexpectedResult;

    try std.testing.expect(wait < drain);
    try std.testing.expect(drain < stop);
    try std.testing.expect(stop < execute);
    try std.testing.expect(execute < returning);
    try std.testing.expect(returning < resume_pos);
}

test "headphone synchronization covers frame, runner entry, and launcher return boundaries" {
    const source = @embedFile("frame_loop.zig");
    const entry_sync = std.mem.indexOf(u8, source, "runner.synchronizeHeadphone(true);") orelse return error.TestUnexpectedResult;
    const execute = std.mem.indexOf(u8, source, "const outcome = try self.launch.executePending") orelse return error.TestUnexpectedResult;
    const returning = std.mem.indexOfPos(u8, source, execute, "if (outcome == .returning)") orelse return error.TestUnexpectedResult;
    const return_sync = std.mem.indexOfPos(u8, source, returning, "runner.synchronizeHeadphone(true);") orelse return error.TestUnexpectedResult;
    try std.testing.expect(entry_sync < execute);
    try std.testing.expect(execute < return_sync);
    try std.testing.expect(std.mem.indexOf(u8, source, ".notified => runner.synchronizeHeadphone(true),") != null);
}

test "launcher development screenshots capture after OSD and before present" {
    const source = @embedFile("frame_loop.zig");
    const osd_pos = std.mem.indexOf(u8, source, "chrome.prepareOsdStrip(ctx, layout)") orelse return error.TestUnexpectedResult;
    const capture_pos = std.mem.indexOf(u8, source, "dev_screenshot.capture") orelse return error.TestUnexpectedResult;
    const present_pos = std.mem.indexOf(u8, source, "self.present(target") orelse return error.TestUnexpectedResult;

    try std.testing.expect(osd_pos < capture_pos);
    try std.testing.expect(capture_pos < present_pos);
}

test "launcher development screenshots handle capture errors as error unions" {
    const source = @embedFile("frame_loop.zig");
    const capture_call = "dev_screenshot.capture" ++ "(ctx.io, target.surface.*, screenshotOrientation(target.lease != null)) " ++ "catch";
    try std.testing.expect(std.mem.indexOf(u8, source, capture_call) != null);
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
            .current_theme_name = null,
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
        ctx.screen.rom_browse.selected = 2;
        ctx.screen.rom_browse.scroll = 1;
        ctx.snapTo(2);
        subject.TestAccess.advanceAnimation(&loop, &ctx);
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
        subject.TestAccess.advanceAnimation(&loop, &ctx);
        try std.testing.expect(ctx.current_scroll > previous_scroll);
        try std.testing.expectApproxEqAbs(@as(f32, 1), ctx.current_pos - ctx.current_scroll, 0.0001);

        const reversing_scroll = ctx.current_scroll;
        ctx.screen.rom_browse.selected = 0;
        ctx.screen.rom_browse.scroll = 0;
        ctx.snapTo(0);
        try std.testing.expectEqual(reversing_scroll, ctx.current_scroll);
        subject.TestAccess.advanceAnimation(&loop, &ctx);
        try std.testing.expect(ctx.current_scroll < reversing_scroll);
        while (ctx.animating) subject.TestAccess.advanceAnimation(&loop, &ctx);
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
    const device = @import("device");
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
            .current_theme_name = null,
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
            subject.TestAccess.advanceAnimation(&loop, &ctx);
            try std.testing.expect(ctx.current_pos > @min(start, target));
            try std.testing.expect(ctx.current_pos < @max(start, target));
            var frames: usize = 1;
            while (ctx.animating and frames < 1000) : (frames += 1) {
                subject.TestAccess.advanceAnimation(&loop, &ctx);
            }
            try std.testing.expect(!ctx.animating);
            try std.testing.expectEqual(target, ctx.current_pos);
            try std.testing.expectEqual(ctx.targetScroll(), ctx.current_scroll);
        }
    }
}

test "Animations Off settles list and both coverflow modes without intermediate frames" {
    osd.animations_enabled = false;
    defer osd.animations_enabled = true;
    for ([_]@TypeOf(@as(input_dispatch.Ctx, undefined).view_mode){ .list, .vertical_coverflow, .horizontal_coverflow }) |mode| {
        var ctx = input_dispatch.Ctx.init(.{
            .allocator = std.testing.allocator,
            .io = std.testing.io,
            .in_fd_int = 0,
            .systems = &.{},
            .max_visible = 2,
            .theme = .{},
            .current_theme_name = null,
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
        try std.testing.expectEqual(@as(i64, 0), ctx.marquee_start_ns);
        var loop: FrameLoop = undefined;
        subject.TestAccess.advanceAnimation(&loop, &ctx);
        try std.testing.expectEqual(@as(f32, 2), ctx.current_pos);
    }
}
