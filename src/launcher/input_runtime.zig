//! Owns launcher input polling, key tracking, repeat state, and intent dispatch.

const std = @import("std");
const linux = std.os.linux;
const z2d = @import("z2d");
const device = @import("device");
const input_mod = @import("input");
const input_dispatch = @import("input_dispatch");
const screen_mod = @import("screen");
const argon_mod = @import("argon");
const browse = @import("browse");
const dar = @import("dar");
const fast_scroll = @import("fast_scroll");
const art_worker_mod = @import("art_worker");
const launch_runtime_mod = @import("launch_runtime");
const scheduler = @import("scheduler");
const vol_brt = @import("vol_brt");
const osd = @import("osd");
const device_notify = @import("device_notify");
const dev_screenshot = @import("dev_screenshot");

const ScreenTag = @typeInfo(screen_mod.Screen).@"union".tag_type.?;

const EVIOCGKEY = linux.IOCTL.IOR('E', 0x18, [input_mod.EVIOCGKEY_BITMAP_BYTES]u8);

comptime {
    if (EVIOCGKEY != 0x80604518) @compileError("unexpected EVIOCGKEY request");
}

/// Owns launcher input state and adapts Linux events to launcher intents.
pub const InputRuntime = struct {
    /// Construction dependencies borrowed for the runtime lifetime.
    pub const Init = struct {
        /// Mutable launcher state used by input handlers.
        ctx: *input_dispatch.Ctx,
        /// Background pixels retained by the launcher owner.
        bg_pixels_buf: []z2d.pixel.ARGB,
        /// Linux input event descriptor.
        in_fd: i32,
        /// Launch transition runtime receiving launch requests.
        launch: *launch_runtime_mod.LaunchRuntime,
        /// Artwork worker whose decoding policy follows navigation speed.
        art_worker: *art_worker_mod.ArtWorker,
        /// Initial monotonic activity timestamp.
        idle_last_activity_ns: i64,
    };

    /// Borrows mutable launcher state for input dispatch.
    ctx: *input_dispatch.Ctx,
    /// Borrows launcher-owned pixels for artwork callbacks.
    bg_pixels_buf: []z2d.pixel.ARGB,
    /// Identifies the Linux input event descriptor.
    in_fd: i32,
    /// Borrows the launch transition runtime.
    launch: *launch_runtime_mod.LaunchRuntime,
    /// Borrows the artwork worker controlled by navigation speed.
    art_worker: *art_worker_mod.ArtWorker,
    /// Owns deterministic directional repeat timing.
    ramp: dar.RampState = .{},
    /// Owns fast-scroll state and its quiet deadline.
    fast: fast_scroll.State = .{},
    /// Tracks a release edge pending for frame policy.
    release_edge_pending: bool = false,
    /// Stores the last monotonic input-activity timestamp.
    idle_last_activity_ns: i64,
    /// Retains Linux input state between drain calls.
    event_state: input_mod.LauncherEventState = .{},

    /// Initializes input state while borrowing launcher-owned resources.
    pub fn init(init_args: Init) InputRuntime {
        return .{
            .ctx = init_args.ctx,
            .bg_pixels_buf = init_args.bg_pixels_buf,
            .in_fd = init_args.in_fd,
            .launch = init_args.launch,
            .art_worker = init_args.art_worker,
            .idle_last_activity_ns = init_args.idle_last_activity_ns,
        };
    }

    /// Returns callbacks that adapt Linux input and launcher policy to the drain contract.
    pub fn drainOps(self: *InputRuntime) input_mod.LauncherDrainOps {
        return .{
            .context = self,
            .poll = onPoll,
            .notification_pending = onNotificationPending,
            .read = onRead,
            .on_key_event = onKeyEvent,
            .on_brightness = onBrightness,
            .on_volume = onVolume,
            .screenshot_enabled = dev_screenshot.devModeEnabled(),
            .on_screenshot = onScreenshot,
            .on_input_lost = onInputLost,
            .on_input_resync = onInputResync,
            .on_dispatch = onDispatch,
        };
    }

    /// Drains input once and retains its state for the next call.
    pub fn drain(self: *InputRuntime, timeout_ms: i32) input_mod.LauncherDrainResult {
        const ops = self.drainOps();
        const result = input_mod.drainLauncherEvents(&ops, self.event_state, timeout_ms);
        self.event_state = result.state;
        return result;
    }

    /// Rebuilds tracked key state from the Linux evdev bitmap.
    pub fn syncKeyState(self: *InputRuntime) input_mod.LauncherEventState {
        var bitmap: [input_mod.EVIOCGKEY_BITMAP_BYTES]u8 = undefined;
        var attempts: usize = 0;
        while (attempts < 3) : (attempts += 1) {
            const ioctl_result = linux.ioctl(self.in_fd, EVIOCGKEY, @intFromPtr(&bitmap));
            const ioctl_signed: isize = @bitCast(ioctl_result);
            if (ioctl_signed >= 0) {
                const keys = input_mod.stateFromKeyBitmap(
                    bitmap,
                    device.config.KEY_MENU,
                    device.config.KEY_UP,
                    device.config.KEY_RIGHT,
                    device.config.KEY_DOWN,
                    device.config.KEY_LEFT,
                );
                self.restoreKeyState(keys);
                self.event_state = .{ .menu_held = keys.menu_held };
                return self.event_state;
            }
            const err: linux.E = @enumFromInt(-ioctl_signed);
            if (err != linux.E.INTR) break;
        }
        self.resetTransientState();
        self.event_state = .{};
        return self.event_state;
    }

    /// Dispatches all due deterministic repeats through the normal input policy.
    pub fn dispatchDueRepeats(self: *InputRuntime, now_ns: i64) u64 {
        const ops = self.drainOps();
        return scheduler.dispatchDueRepeats(
            self.ctx,
            &self.ramp,
            &self.fast,
            &self.idle_last_activity_ns,
            now_ns,
            ops.context,
            onDispatch,
        );
    }

    /// Clears repeat, fast-scroll, artwork suppression, and release-edge state.
    pub fn resetTransientState(self: *InputRuntime) void {
        self.ramp = .{};
        self.fast.reset();
        self.art_worker.setArtLoadingEnabled(true);
        self.release_edge_pending = false;
    }

    /// Returns mutable fast-scroll state used by frame rendering and settling.
    pub fn fastState(self: *InputRuntime) *fast_scroll.State {
        return &self.fast;
    }

    /// Returns the last monotonic timestamp at which launcher input was active.
    pub fn idleLastActivityNs(self: *const InputRuntime) i64 {
        return self.idle_last_activity_ns;
    }

    /// Clears a release edge after it has been consumed by frame policy.
    pub fn clearReleaseEdge(self: *InputRuntime) void {
        self.release_edge_pending = false;
    }

    /// Marks a release edge for the next eligible frame.
    pub fn markReleaseEdgePending(self: *InputRuntime) void {
        self.release_edge_pending = true;
    }

    /// Reports whether a directional repeat is currently held.
    pub fn repeatActive(self: *const InputRuntime) bool {
        return self.ramp.held != null;
    }

    /// Returns the next directional repeat deadline, when a key is held.
    pub fn repeatDeadlineNs(self: *const InputRuntime) ?i64 {
        if (self.ramp.held == null) return null;
        return dar.nextStepDeadlineNs(self.ramp.hold_start_ns, self.ramp.steps_fired);
    }

    fn context(opaque_context: ?*anyopaque) *InputRuntime {
        return @ptrCast(@alignCast(opaque_context.?));
    }

    fn onPoll(context_ptr: ?*anyopaque, timeout_ms: i32) input_mod.LauncherPollResult {
        const self = context(context_ptr);
        const poll_result = input_mod.pollInput(self.in_fd, timeout_ms);
        if (poll_result > 0) return .ready;
        if (poll_result == 0) return .not_ready;
        const err: linux.E = @enumFromInt(-poll_result);
        return if (err == linux.E.INTR) .interrupted else .failure;
    }

    fn onNotificationPending(context_ptr: ?*anyopaque) bool {
        _ = context_ptr;
        return device_notify.pending();
    }

    fn onRead(context_ptr: ?*anyopaque, buffer: []u8) input_mod.LauncherReadResult {
        const self = context(context_ptr);
        const read_result = linux.read(self.in_fd, buffer.ptr, buffer.len);
        const read_signed: isize = @bitCast(read_result);
        if (read_signed == 0) return .eof;
        if (read_signed > 0) return .{ .bytes = @intCast(read_signed) };
        const err: linux.E = @enumFromInt(-read_signed);
        if (err == linux.E.INTR) return .interrupted;
        if (err == linux.E.AGAIN) return .would_block;
        return .failure;
    }

    fn onKeyEvent(context_ptr: ?*anyopaque, event: input_mod.InputEvent) void {
        const self = context(context_ptr);
        self.idle_last_activity_ns = screen_mod.getMonotonicNs();

        const direction = navDirForCode(event.code);
        if (direction) |dir| {
            if (!isDirectionAllowed(self.ctx, dir)) {
                if (event.value == input_mod.EV_KEY_DOWN and self.ramp.held == dir) self.ramp = .{};
                return;
            }
        }
        if (event.value == input_mod.EV_KEY_DOWN and direction != null) {
            self.ramp.held = direction.?;
            self.ramp.hold_start_ns = screen_mod.getMonotonicNs();
            self.ramp.steps_fired = 0;
        } else if (event.value == 0 and direction != null and self.ramp.held != null) {
            if (self.ramp.held == direction.?) {
                self.ramp = .{};
                self.release_edge_pending = true;
            }
        } else if (event.value == 1 and direction == null) {
            self.ramp = .{};
        }
    }

    fn onBrightness(context_ptr: ?*anyopaque, delta: i32) void {
        const self = context(context_ptr);
        self.publishBrightness(vol_brt.adjustBrightness(delta));
    }

    fn publishBrightness(self: *InputRuntime, adjustment: vol_brt.Adjustment) void {
        switch (adjustment) {
            .changed => |level| {
                self.ctx.brt_osd_last_read = level;
                const now = screen_mod.getMonotonicNs();
                osd.triggerOsd(.brightness, level, 0, 1_000_000_000, now);
                self.ctx.frame_deadline = now;
            },
            else => {},
        }
    }

    fn onVolume(context_ptr: ?*anyopaque, delta: i32) void {
        const self = context(context_ptr);
        self.publishVolume(vol_brt.adjustVolume(delta));
    }

    fn onScreenshot(context_ptr: ?*anyopaque) void {
        _ = context_ptr;
        dev_screenshot.request();
    }

    fn publishVolume(self: *InputRuntime, adjustment: vol_brt.Adjustment) void {
        switch (adjustment) {
            .changed => |level| {
                self.ctx.osd_last_read = level;
                const now = screen_mod.getMonotonicNs();
                osd.triggerOsd(.volume, level, 0, 1_000_000_000, now);
                self.ctx.frame_deadline = now;
            },
            else => {},
        }
    }

    fn onInputLost(context_ptr: ?*anyopaque, state: input_mod.LauncherEventState) input_mod.LauncherEventState {
        const self = context(context_ptr);
        self.resetTransientState();
        self.release_edge_pending = false;
        _ = state;
        return .{};
    }

    fn onInputResync(context_ptr: ?*anyopaque) input_mod.LauncherEventState {
        return context(context_ptr).syncKeyState();
    }

    fn onDispatch(context_ptr: ?*anyopaque, event: input_mod.InputEvent) void {
        context(context_ptr).dispatch(event);
    }

    fn dispatch(self: *InputRuntime, event: input_mod.InputEvent) void {
        if (self.launch.isBusy()) return;
        const screen_before = std.meta.activeTag(self.ctx.screen);
        const direction = navDirForCode(event.code);
        if (direction) |dir| {
            if (!isDirectionAllowed(self.ctx, dir)) return;
        }
        const rapid_navigation = event.value == input_mod.EV_KEY_DOWN and direction != null and
            scheduler.usesFastDirection(self.ctx, direction.?) and
            (self.fast.active or self.ctx.animating);
        if (rapid_navigation) {
            self.art_worker.setArtLoadingEnabled(false);
            self.fast.enter(screen_mod.getMonotonicNs(), switch (direction.?) {
                .up => .up,
                .right => .right,
                .down => .down,
                .left => .left,
            });
        }
        self.ctx.banner_msg = null;
        const intent = input_dispatch.dispatch(self.ctx, event);
        self.applyIntent(intent, screen_before, rapid_navigation);
        if (intent) |i| {
            if (i == .launch) self.idle_last_activity_ns = screen_mod.getMonotonicNs();
        }
    }

    fn applyIntent(self: *InputRuntime, intent: ?input_dispatch.Intent, screen_before: ScreenTag, rapid_navigation: bool) void {
        if (intent) |i| {
            if (i == .launch) {
                self.launch.accept(i.launch, screen_mod.getMonotonicNs());
                self.resetTransientState();
            } else {
                input_dispatch.applyIntent(self.ctx, intent);
            }
        }
        if (!rapid_navigation and ((intent != null and (intent.? == .navigate or intent.? == .launch)) or
            std.meta.activeTag(self.ctx.screen) != screen_before))
        {
            self.resetTransientState();
        }
    }

    fn restoreKeyState(self: *InputRuntime, keys: input_mod.LauncherKeyState) void {
        self.resetTransientState();
        const held_count: u8 = @as(u8, @intFromBool(keys.key_up_held)) +
            @as(u8, @intFromBool(keys.key_right_held)) +
            @as(u8, @intFromBool(keys.key_down_held)) +
            @as(u8, @intFromBool(keys.key_left_held));
        if (held_count == 1) {
            const held_direction: dar.NavDir = if (keys.key_up_held) .up else if (keys.key_right_held) .right else if (keys.key_down_held) .down else .left;
            if (isDirectionAllowed(self.ctx, held_direction)) {
                self.ramp.held = held_direction;
                self.ramp.hold_start_ns = screen_mod.getMonotonicNs();
                self.ramp.steps_fired = 0;
            }
        }
    }
};

fn navDirForCode(code: u16) ?dar.NavDir {
    return switch (code) {
        device.config.KEY_UP => .up,
        device.config.KEY_RIGHT => .right,
        device.config.KEY_DOWN => .down,
        device.config.KEY_LEFT => .left,
        else => null,
    };
}

fn isDirectionAllowed(ctx: *const input_dispatch.Ctx, direction: dar.NavDir) bool {
    return switch (ctx.screen) {
        .save_browser => direction == .left or direction == .right,
        else => true,
    };
}

fn isFastScrollScreen(screen: screen_mod.Screen) bool {
    return switch (screen) {
        .rom_browse, .save_browser => true,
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
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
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
        .overlays_fit = &.{},
        .overlays_integer = &.{},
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
    const old_osd = osd.active_osd;
    const old_volume = vol_brt.vol_speaker;
    const old_brightness = vol_brt.br_level;
    defer osd.active_osd = old_osd;
    defer vol_brt.vol_speaker = old_volume;
    defer vol_brt.br_level = old_brightness;

    vol_brt.vol_speaker = 2;
    ctx.osd_last_read = 0;
    const before = ctx.frame_deadline;
    ops.on_volume(ops.context, 1);
    try std.testing.expectEqual(@as(u8, 30), ctx.osd_last_read);
    try std.testing.expectEqual(osd.OsdType.volume, osd.active_osd);
    try std.testing.expect(ctx.frame_deadline >= before);

    vol_brt.br_level = 5;
    ctx.brt_osd_last_read = 0;
    osd.active_osd = .none;
    ops.on_brightness(ops.context, 1);
    try std.testing.expectEqual(@as(u8, 60), ctx.brt_osd_last_read);
    try std.testing.expectEqual(osd.OsdType.brightness, osd.active_osd);
}

test "control callbacks ignore unchanged adjustments" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    const old_osd = osd.active_osd;
    const old_volume = vol_brt.vol_speaker;
    defer osd.active_osd = old_osd;
    defer vol_brt.vol_speaker = old_volume;

    vol_brt.vol_speaker = 0;
    ctx.osd_last_read = 77;
    osd.active_osd = .none;
    ops.on_volume(ops.context, -1);
    try std.testing.expectEqual(@as(u8, 77), ctx.osd_last_read);
    try std.testing.expectEqual(osd.OsdType.none, osd.active_osd);
}

test "control callbacks ignore failed adjustments" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const old_osd = osd.active_osd;
    defer osd.active_osd = old_osd;

    ctx.osd_last_read = 41;
    ctx.brt_osd_last_read = 42;
    osd.active_osd = .none;
    const before = ctx.frame_deadline;
    runtime.publishVolume(.failed);
    runtime.publishBrightness(.failed);
    try std.testing.expectEqual(@as(u8, 41), ctx.osd_last_read);
    try std.testing.expectEqual(@as(u8, 42), ctx.brt_osd_last_read);
    try std.testing.expectEqual(osd.OsdType.none, osd.active_osd);
    try std.testing.expectEqual(before, ctx.frame_deadline);
}

test "launch transition clears transient repeat state" {
    var system = testLauncherSystem();
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);

    primeTransientState(&runtime);
    runtime.applyIntent(.{ .launch = .{ .explicit = .{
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
    runtime.restoreKeyState(.{ .menu_held = false, .key_up_held = false, .key_right_held = false, .key_down_held = true, .key_left_held = false });
    try std.testing.expectEqual(dar.NavDir.down, runtime.ramp.held.?);
    try std.testing.expectEqual(@as(u64, 0), runtime.ramp.steps_fired);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(!runtime.release_edge_pending);

    runtime.restoreKeyState(.{ .menu_held = false, .key_up_held = true, .key_right_held = false, .key_down_held = true, .key_left_held = false });
    try std.testing.expect(runtime.ramp.held == null);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(!runtime.release_edge_pending);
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

test "horizontal coverflow left press enters left fast mode" {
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
    try std.testing.expectEqual(fast_scroll.Direction.left, runtime.fast.direction.?);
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
    try std.testing.expect(isFastScrollScreen(.{ .save_browser = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .console_list = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .system_settings = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .theme_browser = undefined }));
}

test "ROM navigation snaps active lerp and starts idle lerp" {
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
    ctx.current_pos = 1.0;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.animating = true;

    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try std.testing.expect(!ctx.animating);
    try std.testing.expect(runtime.fast.active);

    ctx.animating = false;
    runtime.fast.reset();
    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try std.testing.expect(ctx.animating);
    try std.testing.expect(!runtime.fast.active);
}

test "save navigation snaps active lerp and starts idle lerp" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    const slots = try std.testing.allocator.alloc(screen_mod.SlotEntry, 2);
    slots[0] = .{ .slot_number = 1, .is_occupied = true };
    slots[1] = .{ .slot_number = 2, .is_occupied = false };
    var ctx = testLauncherContext(.{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .current_pos = 0,
            .target_pos = 0,
            .animating = false,
        },
        .selected_slot = 1,
        .scroll = 0,
        .slots = slots,
    } });
    defer ctx.deinit();
    var launch = launch_runtime_mod.LaunchRuntime.init(&ctx, &.{});
    var runtime = testInputRuntime(&ctx, &launch);
    const ops = runtime.drainOps();
    ctx.current_pos = 1.0;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.animating = true;

    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_LEFT, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 0), ctx.screen.save_browser.selected_slot);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try std.testing.expect(!ctx.animating);
    try std.testing.expect(runtime.fast.active);
    try std.testing.expectEqual(fast_scroll.Direction.left, runtime.fast.direction.?);

    ctx.animating = false;
    runtime.fast.reset();
    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_RIGHT, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 1), ctx.screen.save_browser.selected_slot);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try std.testing.expect(ctx.animating);
    try std.testing.expect(!runtime.fast.active);

    ops.on_dispatch(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });
    try std.testing.expectEqual(@as(usize, 1), ctx.screen.save_browser.selected_slot);
    try std.testing.expect(!runtime.fast.active);

    ops.on_key_event(ops.context, .{ .time_sec = 0, .time_usec = 0, .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = input_mod.EV_KEY_DOWN });
    try std.testing.expect(!runtime.repeatActive());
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
    runtime.applyIntent(.{ .navigate = ctx.screen }, .rom_browse, true);
    try std.testing.expect(runtime.fast.active);

    runtime.applyIntent(.{ .navigate = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } } }, .rom_browse, false);
    try std.testing.expect(!runtime.fast.active);
    try std.testing.expect(runtime.ramp.held == null);
}
