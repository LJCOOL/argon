//! Exercises input runtime behavior and regression cases.

const subject = @import("input_runtime.zig");
const publishBrightness = subject.TestAccess.publishBrightness;
const publishVolume = subject.TestAccess.publishVolume;
const applyIntent = subject.TestAccess.applyIntent;
const restoreKeyState = subject.TestAccess.restoreKeyState;
const InputRuntime = subject.InputRuntime;
const art_worker_mod = subject.TestAccess.art_worker_mod;
const dar = subject.TestAccess.dar;
const dev_screenshot = subject.TestAccess.dev_screenshot;
const dev_recording = subject.TestAccess.dev_recording;
const device = subject.TestAccess.device;
const device_notify = subject.TestAccess.device_notify;
const fast_scroll = subject.TestAccess.fast_scroll;
const input_dispatch = subject.TestAccess.input_dispatch;
const input_mod = subject.TestAccess.input_mod;
const launch_runtime_mod = subject.TestAccess.launch_runtime_mod;
const osd = subject.TestAccess.osd;
const screen_mod = subject.TestAccess.screen_mod;
const std = @import("std");
const vol_brt = subject.TestAccess.vol_brt;

const argon_mod = @import("systems");

const browse = @import("browse");

fn isFastScrollScreen(screen: screen_mod.Screen) bool {
    return switch (screen) {
        .rom_browse => true,
        else => false,
    };
}

fn testLauncherContext(screen: screen_mod.Screen) input_dispatch.Ctx {
    return input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = screen,
    });
}

fn testLauncherSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .core_options = &.{},
        .requires_bios = false,
    };
}

fn testLauncherRoms(system: *const argon_mod.System) [2]browse.RomEntry {
    return .{
        .{ .display_name = @constCast("First ROM"), .file_path = @constCast("/roms/first.gb"), .system = system, .is_bundle = false },
        .{ .display_name = @constCast("Second ROM"), .file_path = @constCast("/roms/second.gb"), .system = system, .is_bundle = false },
    };
}

fn testInputRuntime(ctx: *input_dispatch.Ctx, launch: *launch_runtime_mod.LaunchRuntime) InputRuntime {
    return InputRuntime.init(.{
        .ctx = ctx,
        .bg_pixels_buf = &.{},
        .in_fd = 0,
        .launch = launch,
        .art_worker = &art_worker_mod.art_worker,
        .idle_last_activity_ns = 0,
    });
}

fn primeTransientState(runtime: *InputRuntime) void {
    runtime.ramp = .{ .held = .up, .hold_start_ns = 1, .steps_fired = 4 };
    runtime.fast.enter(1, .up);
    runtime.release_edge_pending = true;
}

fn assertTransientStateCleared(runtime: *const InputRuntime) !void {
    try std.testing.expect(runtime.ramp.held == null);
    try std.testing.expectEqual(@as(u64, 0), runtime.ramp.steps_fired);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(!runtime.release_edge_pending);
}

test "launcher screenshot callback queues the shared request" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    dev_screenshot.complete();
    defer dev_screenshot.complete();

    ops.on_screenshot(ops.context);

    try std.testing.expect(dev_screenshot.pending());
}

test "launcher record callback ignores the chord outside dev mode" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    dev_recording.TestAccess.reset();
    defer dev_recording.TestAccess.reset();
    dev_screenshot.TestAccess.setDevMode(false);
    defer dev_screenshot.TestAccess.setDevMode(null);

    ops.on_record(ops.context);

    try std.testing.expect(!dev_recording.active());
}

test "launcher record callback toggles a take in dev mode" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0 .. n + (try std.fmt.bufPrint(root_buf[n..], "/recordings", .{})).len];
    dev_recording.TestAccess.reset();
    defer dev_recording.TestAccess.reset();
    dev_recording.TestAccess.setRoot(root);
    dev_screenshot.TestAccess.setDevMode(true);
    defer dev_screenshot.TestAccess.setDevMode(null);
    const ops = runtime.drainOps();
    try std.testing.expect(ops.screenshot_enabled);

    ctx.frame_deadline = 1;
    ops.on_record(ops.context);
    try std.testing.expect(dev_recording.active());
    // Starting a take restarts a stale frame schedule from now.
    try std.testing.expect(ctx.frame_deadline > 1);
    ops.on_record(ops.context);
    try std.testing.expect(!dev_recording.active());
}

test "navigation callback clears transient repeat state" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();

    primeTransientState(&runtime);
    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_SELECT, .value = input_mod.EV_KEY_DOWN });
    try assertTransientStateCleared(&runtime);
}

test "notification callback reports pending without consuming it" {
    device_notify.rearm();
    defer device_notify.rearm();
    device_notify.restore();

    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();

    try std.testing.expect(ops.notification_pending(ops.context));
    try std.testing.expect(device_notify.pending());
}

test "control callbacks publish changed values to launcher state and OSD" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    const old_volume = vol_brt.vol_speaker;
    const old_brightness = vol_brt.br_level;
    defer osd.resetState();
    defer vol_brt.vol_speaker = old_volume;
    defer vol_brt.br_level = old_brightness;

    vol_brt.vol_speaker = 2;
    ctx.osd_last_read = 0;
    const before = ctx.frame_deadline;
    ops.on_volume(ops.context, 1);
    try std.testing.expectEqual(@as(u8, 30), ctx.osd_last_read);
    try std.testing.expectEqual(osd.OsdType.volume, osd.get().active_osd);
    try std.testing.expect(ctx.frame_deadline >= before);

    vol_brt.br_level = 5;
    ctx.brt_osd_last_read = 0;
    osd.get().active_osd = .none;
    ops.on_brightness(ops.context, 1);
    try std.testing.expectEqual(@as(u8, 60), ctx.brt_osd_last_read);
    try std.testing.expectEqual(osd.OsdType.brightness, osd.get().active_osd);
}

test "control callbacks show the osd at the rails" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    const old_volume = vol_brt.vol_speaker;
    defer osd.resetState();
    defer vol_brt.vol_speaker = old_volume;

    vol_brt.vol_speaker = 0;
    ctx.osd_last_read = 77;
    osd.get().active_osd = .none;
    ops.on_volume(ops.context, -1);
    try std.testing.expectEqual(@as(u8, 0), ctx.osd_last_read);
    try std.testing.expectEqual(osd.OsdType.volume, osd.get().active_osd);
}

test "control callbacks ignore failed adjustments" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    defer osd.resetState();

    ctx.osd_last_read = 41;
    ctx.brt_osd_last_read = 42;
    osd.get().active_osd = .none;
    const before = ctx.frame_deadline;
    publishVolume(&runtime, .failed);
    publishBrightness(&runtime, .failed);
    try std.testing.expectEqual(@as(u8, 41), ctx.osd_last_read);
    try std.testing.expectEqual(@as(u8, 42), ctx.brt_osd_last_read);
    try std.testing.expectEqual(osd.OsdType.none, osd.get().active_osd);
    try std.testing.expectEqual(before, ctx.frame_deadline);
}

test "launch transition clears transient repeat state" {
    var system = testLauncherSystem();
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);

    primeTransientState(&runtime);
    applyIntent(&runtime, .{ .launch = .{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
    } } }, std.meta.activeTag(ctx.screen), false);
    try assertTransientStateCleared(&runtime);
}

test "back callback clears transient repeat state" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    ctx.pushScreen(.{ .system_settings = .{ .selected = 0, .scroll = 0 } });
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();

    primeTransientState(&runtime);
    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_B, .value = input_mod.EV_KEY_DOWN });
    try assertTransientStateCleared(&runtime);
}

test "SYN_DROPPED callback clears repeat, fast, and release-edge state" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();

    primeTransientState(&runtime);
    _ = ops.on_input_lost(ops.context, .{});
    try assertTransientStateCleared(&runtime);
}

test "resynchronization clears transient state and restores exactly one direction" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);

    primeTransientState(&runtime);
    restoreKeyState(&runtime, .{ .menu_held = false, .key_up_held = false, .key_right_held = false, .key_down_held = true, .key_left_held = false });
    try std.testing.expectEqual(dar.NavDir.down, runtime.ramp.held.?);
    try std.testing.expectEqual(@as(u64, 0), runtime.ramp.steps_fired);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(!runtime.release_edge_pending);

    restoreKeyState(&runtime, .{ .menu_held = false, .key_up_held = true, .key_right_held = false, .key_down_held = true, .key_left_held = false });
    try std.testing.expect(runtime.ramp.held == null);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(!runtime.release_edge_pending);
}

test "resync with a held stick restores the repeat" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const stick_down = device.config.stick_keys.?.right.down;
    var bitmap: [input_mod.EVIOCGKEY_BITMAP_BYTES]u8 = @splat(0);
    bitmap[stick_down / 8] |= @as(u8, 1) << @intCast(stick_down % 8);

    runtime.restoreFromBitmap(bitmap);

    try std.testing.expectEqual(dar.NavDir.down, runtime.ramp.held.?);
    try std.testing.expect(!runtime.event_state.menu_held);
    // The stick's release must still be recognised after the resync.
    const release: input_mod.InputEvent = .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = stick_down, .value = 0 };
    const translated = runtime.event_state.nav.translate(release, .{ .left = true, .right = true }).?;
    try std.testing.expectEqual(device.config.KEY_DOWN, translated.code);
}

test "launcher key tracking gives the newest direction ownership" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();

    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });
    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = input_mod.EV_KEY_DOWN });
    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = 0 });

    try std.testing.expectEqual(dar.NavDir.down, runtime.ramp.held.?);

    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = 0 });
    try std.testing.expect(runtime.ramp.held == null);
}

test "launcher directional press restarts fixed repeat timing" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    runtime.ramp = .{ .held = .up, .hold_start_ns = 1, .steps_fired = 3 };
    const ops = runtime.drainOps();

    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(u64, 0), runtime.ramp.steps_fired);
    try std.testing.expect(runtime.ramp.hold_start_ns > 1);
    try std.testing.expectEqual(
        runtime.ramp.hold_start_ns + dar.INITIAL_DELAY_NS,
        dar.nextStepDeadlineNs(runtime.ramp.hold_start_ns, 0),
    );
}

test "horizontal coverflow enters fast mode only after a held repeat" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(.{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } });
    defer ctx.deinit();
    ctx.view_mode = .horizontal_coverflow;
    ctx.animating = true;
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();

    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_LEFT, .value = input_mod.EV_KEY_DOWN });
    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_LEFT, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(dar.NavDir.left, runtime.ramp.held.?);
    try std.testing.expect(!runtime.fast.active);

    const repeat_deadline = runtime.repeatDeadlineNs().?;
    try std.testing.expectEqual(@as(u64, 1), runtime.dispatchDueRepeats(repeat_deadline));
    try std.testing.expect(runtime.fast.active);
    try std.testing.expectEqual(fast_scroll.Direction.left, runtime.fast.direction.?);
}

test "matching key-up immediately ends fast-scroll mode" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(.{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } });
    defer ctx.deinit();
    ctx.view_mode = .horizontal_coverflow;
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    const key_down = input_mod.InputEvent{
        .time_sec = 0,
        .time_usec = 0,
        .type = input_mod.EV_KEY,
        .code = device.config.KEY_LEFT,
        .value = input_mod.EV_KEY_DOWN,
    };
    ops.on_key_event(ops.context, key_down);
    ops.on_dispatch(ops.context, key_down);
    const repeat_deadline = runtime.repeatDeadlineNs().?;
    try std.testing.expectEqual(@as(u64, 1), runtime.dispatchDueRepeats(repeat_deadline));
    try std.testing.expect(runtime.fast.active);
    try std.testing.expect(runtime.art_worker.art_loading_enabled.load(.acquire));

    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_LEFT, .value = 0 });
    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_LEFT, .value = 0 });

    try std.testing.expect(runtime.ramp.held == null);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(runtime.release_edge_pending);
    try std.testing.expect(runtime.art_worker.art_loading_enabled.load(.acquire));
}

test "kernel repeat events do not take ownership of launcher repeats" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    runtime.ramp = .{ .held = .up, .hold_start_ns = 1, .steps_fired = 2 };
    const ops = runtime.drainOps();

    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = 2 });

    try std.testing.expectEqual(dar.NavDir.up, runtime.ramp.held.?);
    try std.testing.expectEqual(@as(i64, 1), runtime.ramp.hold_start_ns);
    try std.testing.expectEqual(@as(u64, 2), runtime.ramp.steps_fired);
}

test "fast mode applies only to coverflow screens" {
    try std.testing.expect(isFastScrollScreen(.{ .rom_browse = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .console_list = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .system_settings = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .theme_browser = undefined }));
}

test "ROM navigation retargets active lerp through direction reversal" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(.{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    ctx.current_pos = 0.5;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.animating = true;

    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
    try std.testing.expectEqual(@as(f32, 0.5), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try std.testing.expect(ctx.animating);
    try std.testing.expect(!runtime.fast.active);

    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try std.testing.expectEqual(@as(f32, 0.5), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try std.testing.expect(ctx.animating);
    try std.testing.expect(!runtime.fast.active);
}

test "quiet settling is exact, one-shot, and reset clears lifecycle state" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    runtime.fast.enter(1_000, .down);

    try std.testing.expect(!runtime.fast.settle(200_000_999));
    try std.testing.expect(runtime.fast.settle(200_001_000));
    try std.testing.expect(!runtime.fast.settle(200_002_000));

    runtime.ramp = .{ .held = .down, .hold_start_ns = 1, .steps_fired = 3 };
    runtime.release_edge_pending = true;
    runtime.resetTransientState();

    try std.testing.expect(runtime.ramp.held == null);
    try std.testing.expectEqual(@as(u64, 0), runtime.ramp.steps_fired);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(!runtime.release_edge_pending);
}

test "rapid navigation preserves fast mode while normal transitions reset it" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(.{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);

    runtime.fast.enter(1_000, .down);
    applyIntent(&runtime, .{ .navigate = ctx.screen }, .rom_browse, true);
    try std.testing.expect(runtime.fast.active);

    applyIntent(&runtime, .{ .navigate = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } } }, .rom_browse, false);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(runtime.ramp.held == null);
}

test "holding shoulder buttons never schedules launcher navigation repeats" {
    var system = testLauncherSystem();
    const entry = testLauncherRoms(&system)[0];
    var roms = [_]browse.RomEntry{entry} ** 32;
    for ([_]@TypeOf(@as(input_dispatch.Ctx, undefined).view_mode){ .list, .horizontal_coverflow }) |mode| {
        for ([_]u16{ device.config.KEY_L, device.config.KEY_R }) |code| {
            var ctx = testLauncherContext(.{ .rom_browse = .{
                .consoles = &.{},
                .console_selected = 0,
                .console_scroll = 0,
                .roms = &roms,
                .selected = 15,
                .scroll = 13,
                .is_recents = false,
            } });
            defer ctx.deinit();
            ctx.view_mode = mode;
            var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
            var runtime = testInputRuntime(&ctx, &launch);
            const ops = runtime.drainOps();
            const event = input_mod.InputEvent{
                .time_sec = 0,
                .time_usec = 0,
                .type = input_mod.EV_KEY,
                .code = code,
                .value = input_mod.EV_KEY_DOWN,
            };
            ops.on_key_event(ops.context, event);
            ops.on_dispatch(ops.context, event);
            const step: usize = if (mode == .list) 5 else 10;
            const expected = if (code == device.config.KEY_L) 15 - step else 15 + step;
            try std.testing.expectEqual(expected, ctx.screen.rom_browse.selected);
            try std.testing.expect(!runtime.repeatActive());
            try std.testing.expect(runtime.repeatDeadlineNs() == null);
            try std.testing.expectEqual(@as(u64, 0), runtime.dispatchDueRepeats(screen_mod.getMonotonicNs() + 10_000_000_000));
            try std.testing.expectEqual(expected, ctx.screen.rom_browse.selected);
            try std.testing.expect(!runtime.fast.active);
        }
    }
}
