//! Owns launcher input polling, key tracking, repeat state, and intent dispatch.

const std = @import("std");
const linux = std.os.linux;
const z2d = @import("z2d");
const device = @import("device");
const input_mod = @import("input");
const buttons = input_mod.buttons;
const input_dispatch = @import("input_dispatch");
const screen_mod = @import("screen");

const dar = @import("dar");
const fast_scroll = @import("fast_scroll");
const art_worker_mod = @import("art_worker");
const launch_runtime_mod = @import("launch_runtime");
const scheduler = @import("scheduler");
const vol_brt = @import("vol_brt");
const osd = @import("osd");
const device_notify = @import("device_notify");
const dev_screenshot = @import("dev_screenshot");
const dev_recording = @import("dev_recording");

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
        /// Artwork worker retained across navigation and launcher transitions.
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
    /// Borrows the artwork worker for launcher transitions.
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
            .on_record = onRecord,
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
                self.restoreFromBitmap(bitmap);
                return self.event_state;
            }
            const err: linux.E = @enumFromInt(-ioctl_signed);
            if (err != linux.E.INTR) break;
        }
        self.resetTransientState();
        self.event_state = .{};
        return self.event_state;
    }

    /// Restores the held Menu key and directions, including sticks, from an evdev key bitmap.
    pub fn restoreFromBitmap(self: *InputRuntime, bitmap: [input_mod.EVIOCGKEY_BITMAP_BYTES]u8) void {
        var keys = input_mod.stateFromKeyBitmap(
            bitmap,
            buttons.keycode(.menu),
            buttons.keycode(.up),
            buttons.keycode(.right),
            buttons.keycode(.down),
            buttons.keycode(.left),
        );
        const nav = input_mod.StickNav.fromBitmap(bitmap);
        keys.key_up_held = nav.isHeld(.up, input_mod.menu_sticks);
        keys.key_right_held = nav.isHeld(.right, input_mod.menu_sticks);
        keys.key_down_held = nav.isHeld(.down, input_mod.menu_sticks);
        keys.key_left_held = nav.isHeld(.left, input_mod.menu_sticks);
        self.restoreKeyState(keys);
        self.event_state = .{ .menu_held = keys.menu_held, .nav = nav };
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

    /// Consumes the request to settle a fast-scroll release on the next frame.
    pub fn consumeReleaseEdge(self: *InputRuntime) bool {
        const pending = self.release_edge_pending;
        self.release_edge_pending = false;
        return pending;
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
        if (event.value == input_mod.EV_KEY_DOWN and direction != null) {
            self.ramp.held = direction.?;
            self.ramp.hold_start_ns = screen_mod.getMonotonicNs();
            self.ramp.steps_fired = 0;
        } else if (event.value == 0 and direction != null and self.ramp.held != null) {
            if (self.ramp.held == direction.?) {
                self.ramp = .{};
                if (self.fast.active) {
                    self.fast.reset();
                    self.art_worker.setArtLoadingEnabled(true);
                    self.release_edge_pending = true;
                }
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
            .changed, .unchanged => {
                const level = if (adjustment == .changed) adjustment.changed else vol_brt.currentBrightnessPercent();
                self.ctx.brt_osd_last_read = level;
                const now = screen_mod.getMonotonicNs();
                osd.triggerOsd(.brightness, level, 0, 1_000_000_000, screen_mod.uiNowNs());
                self.ctx.frame_deadline = now;
            },
            .failed => {},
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

    fn onRecord(context_ptr: ?*anyopaque) void {
        const self: *InputRuntime = @ptrCast(@alignCast(context_ptr.?));
        if (!dev_screenshot.devModeEnabled()) return;
        dev_recording.toggle(self.ctx.io);
        // A static screen leaves the deadline stale; restart the frame schedule from now.
        if (dev_recording.active()) self.ctx.frame_deadline = screen_mod.getMonotonicNs();
    }

    fn publishVolume(self: *InputRuntime, adjustment: vol_brt.Adjustment) void {
        switch (adjustment) {
            .changed, .unchanged => {
                const level = if (adjustment == .changed) adjustment.changed else vol_brt.currentVolumePercent();
                self.ctx.osd_last_read = level;
                const now = screen_mod.getMonotonicNs();
                osd.triggerOsd(.volume, level, 0, 1_000_000_000, screen_mod.uiNowNs());
                self.ctx.frame_deadline = now;
            },
            .failed => {},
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
        const held_fast_direction = event.value == input_mod.EV_KEY_DOWN and direction != null and
            self.ramp.held == direction.? and scheduler.usesFastDirection(self.ctx, direction.?);
        const rapid_navigation = held_fast_direction and self.fast.active;
        if (rapid_navigation) {
            self.fast.enter(screen_mod.getMonotonicNs(), switch (direction.?) {
                .up => .up,
                .right => .right,
                .down => .down,
                .left => .left,
            });
        }
        self.ctx.banner_msg = null;
        const intent = input_dispatch.dispatch(self.ctx, event);
        self.applyIntent(intent, screen_before, rapid_navigation or held_fast_direction);
        if (intent) |i| {
            if (i == .launch) self.idle_last_activity_ns = screen_mod.getMonotonicNs();
        }
    }

    fn applyIntent(self: *InputRuntime, intent: ?input_dispatch.Intent, screen_before: ScreenTag, preserve_transient_state: bool) void {
        if (intent) |i| {
            if (i == .launch) {
                self.launch.accept(i.launch, screen_mod.getMonotonicNs());
                self.resetTransientState();
            } else {
                input_dispatch.applyIntent(self.ctx, intent);
            }
        }
        if (!preserve_transient_state and ((intent != null and (intent.? == .navigate or intent.? == .launch)) or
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
            self.ramp.held = held_direction;
            self.ramp.hold_start_ns = screen_mod.getMonotonicNs();
            self.ramp.steps_fired = 0;
        }
    }
};

fn navDirForCode(code: u16) ?dar.NavDir {
    return switch (buttons.fromKeycode(code)) {
        .up => .up,
        .right => .right,
        .down => .down,
        .left => .left,
        else => null,
    };
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const art_worker_mod = ModuleTestOwner.art_worker_mod;
    /// Provides the original declaration for regression tests.
    pub const dar = ModuleTestOwner.dar;
    /// Provides the original declaration for regression tests.
    pub const dev_screenshot = ModuleTestOwner.dev_screenshot;
    /// Provides the original declaration for regression tests.
    pub const dev_recording = ModuleTestOwner.dev_recording;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const device_notify = ModuleTestOwner.device_notify;
    /// Provides the original declaration for regression tests.
    pub const fast_scroll = ModuleTestOwner.fast_scroll;
    /// Provides the original declaration for regression tests.
    pub const input_dispatch = ModuleTestOwner.input_dispatch;
    /// Provides the original declaration for regression tests.
    pub const input_mod = ModuleTestOwner.input_mod;
    /// Provides the original declaration for regression tests.
    pub const launch_runtime_mod = ModuleTestOwner.launch_runtime_mod;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
    /// Provides the original declaration for regression tests.
    pub const screen_mod = ModuleTestOwner.screen_mod;
    /// Provides the original declaration for regression tests.
    pub const vol_brt = ModuleTestOwner.vol_brt;
    /// Provides the original private operation for regression tests.
    pub const publishVolume = ModuleTestOwner.InputRuntime.publishVolume;
    /// Provides the original private operation for regression tests.
    pub const applyIntent = ModuleTestOwner.InputRuntime.applyIntent;
    /// Provides the original private operation for regression tests.
    pub const restoreKeyState = ModuleTestOwner.InputRuntime.restoreKeyState;
    /// Provides the original brightness publication for regression tests.
    pub const publishBrightness = ModuleTestOwner.InputRuntime.publishBrightness;
} else struct {};
