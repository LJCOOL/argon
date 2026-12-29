//! Reads Linux input and synchronizes frames.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");

/// Logical button mapping for the active device.
pub const buttons = @import("buttons.zig");
const stick_nav = @import("stick_nav.zig");
/// Folds stick directions into d-pad events.
pub const StickNav = stick_nav.StickNav;
/// Selects the sticks that act as the d-pad.
pub const StickSources = stick_nav.Sources;
/// Enables both sticks, as every menu does.
pub const menu_sticks: StickSources = .{ .left = true, .right = true };

/// Linux key event type.
pub const EV_KEY: u16 = 0x01;
/// Linux key-press event value.
pub const EV_KEY_DOWN: i32 = 1;
/// Linux key-release event value.
pub const EV_KEY_UP: i32 = 0;
/// Linux input synchronization event type.
pub const EV_SYN: u16 = 0x00;
/// evdev synchronization barrier marker.
pub const SYN_REPORT: u16 = 0x00;
/// evdev marker for lost input records.
pub const SYN_DROPPED: u16 = 0x03;
/// Bytes in the evdev current-key bitmap.
pub const EVIOCGKEY_BITMAP_BYTES: usize = (@as(usize, 0x2ff) + 1 + 7) / 8;

/// Linux input event layout used by the launcher reader.
pub const InputEvent = extern struct {
    /// Event timestamp seconds.
    time_sec: isize,
    /// Event timestamp microseconds.
    time_usec: isize,
    /// Linux input event type.
    type: u16,
    /// Linux input event code.
    code: u16,
    /// Linux input event value.
    value: i32,
};

/// Launcher state carried between successfully read input events.
pub const LauncherEventState = struct {
    /// Current Menu key hold state.
    menu_held: bool = false,
    /// Whether Menu+volume consumed the current Menu cycle.
    menu_vol_used: bool = false,
    /// Whether Menu dispatch awaits release.
    menu_dispatch_pending: bool = false,
    /// Whether input is quarantined until synchronization.
    input_recovery_pending: bool = false,
    /// Whether the record chord owns the record key until it is released.
    record_latched: bool = false,
    /// Directions the d-pad and sticks hold.
    nav: StickNav = .{},
};

/// Side effects and dispatch eligibility for one launcher event.
pub const LauncherEventDecision = struct {
    /// Whether the event is withheld from launcher dispatch.
    consumed: bool = false,
    /// Whether the event requests one development screenshot.
    screenshot: bool = false,
    /// Whether the event toggles development screen recording.
    record: bool = false,
    /// Whether an initial key press reaches launcher dispatch.
    dispatch: bool = false,
    /// Signed brightness step, when requested.
    brightness_delta: ?i32 = null,
    /// Signed volume step, when requested.
    volume_delta: ?i32 = null,
};

/// Next launcher state and decision for one input event.
pub const LauncherEventResult = struct {
    /// State for the next successfully read event.
    state: LauncherEventState,
    /// Side effects and dispatch eligibility for this event.
    decision: LauncherEventDecision,
};

/// Poll outcomes from the launcher input source.
pub const LauncherPollResult = enum {
    ready,
    not_ready,
    interrupted,
    failure,
};

/// Read outcomes from the launcher input source.
pub const LauncherReadResult = union(enum) {
    bytes: usize,
    would_block,
    eof,
    interrupted,
    failure,
};

/// Reasons launcher input draining stopped.
pub const LauncherDrainStatus = enum {
    idle,
    notified,
    drained,
    stopped_after_dispatch,
    eof,
    short_read,
    read_failure,
    poll_failure,
};

/// Launcher drain progress and one optional dispatch.
pub const LauncherDrainResult = struct {
    /// State for the next launcher drain.
    state: LauncherEventState,
    /// Number of complete input events consumed.
    events_read: usize,
    /// Event passed to dispatch, when present.
    dispatched_event: ?InputEvent,
    /// Reason draining stopped.
    status: LauncherDrainStatus,
};

/// Callback table for launcher draining and side-effect ownership.
pub const LauncherDrainOps = struct {
    /// Opaque caller-owned callback context.
    context: ?*anyopaque,
    /// Polls input readiness with a timeout in milliseconds.
    poll: *const fn (?*anyopaque, i32) LauncherPollResult,
    /// Reports whether a process-wide runtime notification is pending without consuming it.
    notification_pending: *const fn (?*anyopaque) bool = noNotification,
    /// Reads one event-sized buffer and reports its result.
    read: *const fn (?*anyopaque, []u8) LauncherReadResult,
    /// Observes each key event before launcher state processing.
    on_key_event: *const fn (?*anyopaque, InputEvent) void,
    /// Applies a signed brightness step.
    on_brightness: *const fn (?*anyopaque, i32) void,
    /// Applies a signed volume step.
    on_volume: *const fn (?*anyopaque, i32) void,
    /// Enables the development screenshot chord for this drain.
    screenshot_enabled: bool = false,
    /// Receives one development screenshot request.
    on_screenshot: *const fn (?*anyopaque) void = noScreenshot,
    /// Receives one development recording toggle (Menu+L1, gated by `screenshot_enabled`).
    on_record: *const fn (?*anyopaque) void = noRecord,
    /// Resets state after dropped input and returns the quarantine state.
    on_input_lost: *const fn (?*anyopaque, LauncherEventState) LauncherEventState,
    /// Rebuilds tracked state after SYN_REPORT ends quarantine.
    on_input_resync: *const fn (?*anyopaque) LauncherEventState,
    /// Receives the first event eligible for launcher dispatch.
    on_dispatch: *const fn (?*anyopaque, InputEvent) void,
};

fn noNotification(context: ?*anyopaque) bool {
    _ = context;
    return false;
}

fn noScreenshot(context: ?*anyopaque) void {
    _ = context;
}

fn noRecord(context: ?*anyopaque) void {
    _ = context;
}

/// Tracked key state extracted from a Linux key bitmap.
pub const LauncherKeyState = struct {
    /// Whether Menu is held.
    menu_held: bool,
    /// Whether KEY_UP is held.
    key_up_held: bool,
    /// Whether KEY_RIGHT is held.
    key_right_held: bool,
    /// Whether KEY_DOWN is held.
    key_down_held: bool,
    /// Whether KEY_LEFT is held.
    key_left_held: bool,
};

/// Extracts Menu and all four navigation held states from a bounded evdev bitmap.
pub fn stateFromKeyBitmap(
    bitmap: [EVIOCGKEY_BITMAP_BYTES]u8,
    menu_code: u16,
    key_up_code: u16,
    key_right_code: u16,
    key_down_code: u16,
    key_left_code: u16,
) LauncherKeyState {
    const is_held = struct {
        fn get(bits: [EVIOCGKEY_BITMAP_BYTES]u8, code: u16) bool {
            if (code > 0x2ff) return false;
            const byte_index = @as(usize, code) / 8;
            if (byte_index >= bits.len) return false;
            const bit_index: u3 = @intCast(code % 8);
            return bits[byte_index] & (@as(u8, 1) << bit_index) != 0;
        }
    }.get;
    return .{
        .menu_held = is_held(bitmap, menu_code),
        .key_up_held = is_held(bitmap, key_up_code),
        .key_right_held = is_held(bitmap, key_right_code),
        .key_down_held = is_held(bitmap, key_down_code),
        .key_left_held = is_held(bitmap, key_left_code),
    };
}

/// Key codes the shared system chord classifier matches against.
pub const ChordCodes = struct {
    /// Volume-up key code.
    vol_up: u16,
    /// Volume-down key code.
    vol_down: u16,
    /// Key code that triggers a screenshot while Menu is held.
    screenshot: u16,
    /// Key code that toggles development recording while Menu is held.
    record: u16,
};

/// System-level action implied by one key event.
pub const SystemChord = union(enum) {
    /// Event carries no system action.
    none,
    /// Brightness step of plus or minus one, from Menu+volume or a brightness key.
    brightness: i32,
    /// Volume step of plus or minus one while Menu is up.
    volume: i32,
    /// Screenshot chord event; true on press, false otherwise.
    screenshot: bool,
    /// Recording toggle chord event; true on press, false otherwise.
    record: bool,
};

/// Returns plus or minus one when a brightness key is pressed or repeats; a null key matches nothing.
pub fn brightnessKeyStep(event: InputEvent, up: ?u16, down: ?u16) ?i32 {
    if (event.type != EV_KEY) return null;
    if (event.value != EV_KEY_DOWN and event.value != 2) return null;
    if (event.code == up) return 1;
    if (event.code == down) return -1;
    return null;
}

/// Classifies a key event as brightness, volume, or a capture chord; ignores the Menu key and non-key events.
/// The device's brightness keys work whether or not Menu is held.
pub fn classifySystemChord(
    event: InputEvent,
    menu_held: bool,
    codes: ChordCodes,
    screenshot_enabled: bool,
) SystemChord {
    if (event.type != EV_KEY or event.code == buttons.keycode(.menu)) return .none;
    if (brightnessKeyStep(event, device.config.KEY_BRIGHTNESS_UP, device.config.KEY_BRIGHTNESS_DOWN)) |step| {
        return .{ .brightness = step };
    }
    if (menu_held and screenshot_enabled and event.code == codes.screenshot) {
        return .{ .screenshot = event.value == EV_KEY_DOWN };
    }
    if (menu_held and screenshot_enabled and event.code == codes.record) {
        return .{ .record = event.value == EV_KEY_DOWN };
    }
    const is_up = event.code == codes.vol_up;
    if (!is_up and event.code != codes.vol_down) return .none;
    if (event.value != EV_KEY_DOWN and event.value != 2) return .none;
    const delta: i32 = if (is_up) 1 else -1;
    return if (menu_held) .{ .brightness = delta } else .{ .volume = delta };
}

/// Applies Menu, volume, and dispatch rules to one event without hardware I/O.
pub fn processLauncherEvent(
    event: InputEvent,
    state: LauncherEventState,
    vol_up_code: u16,
    vol_down_code: u16,
    menu_code: u16,
    screenshot_code: u16,
    record_code: u16,
    screenshot_enabled: bool,
) LauncherEventResult {
    var next_state = state;
    var decision: LauncherEventDecision = .{};
    if (event.type != EV_KEY) return .{ .state = next_state, .decision = decision };

    if (event.code == menu_code) {
        if (event.value == EV_KEY_DOWN) {
            next_state.menu_held = true;
            next_state.menu_vol_used = false;
            next_state.menu_dispatch_pending = true;
        } else if (event.value == 0) {
            next_state.menu_held = false;
            if (next_state.menu_dispatch_pending and !next_state.menu_vol_used) {
                decision.dispatch = true;
            }
            next_state.menu_dispatch_pending = false;
        }
        return .{ .state = next_state, .decision = decision };
    }

    if (next_state.record_latched and event.code == record_code) {
        if (event.value == 0) next_state.record_latched = false;
        decision.consumed = true;
        return .{ .state = next_state, .decision = decision };
    }

    const codes = ChordCodes{ .vol_up = vol_up_code, .vol_down = vol_down_code, .screenshot = screenshot_code, .record = record_code };
    switch (classifySystemChord(event, next_state.menu_held, codes, screenshot_enabled)) {
        .screenshot => |pressed| {
            next_state.menu_dispatch_pending = false;
            decision.consumed = true;
            decision.screenshot = pressed;
        },
        .record => |pressed| {
            next_state.menu_dispatch_pending = false;
            decision.consumed = true;
            decision.record = pressed;
            next_state.record_latched = event.value != 0;
        },
        .brightness => |delta| {
            next_state.menu_vol_used = true;
            next_state.menu_dispatch_pending = false;
            decision.consumed = true;
            decision.brightness_delta = delta;
        },
        .volume => |delta| {
            decision.volume_delta = delta;
            decision.dispatch = event.value == EV_KEY_DOWN;
        },
        .none => decision.dispatch = event.value == EV_KEY_DOWN,
    }
    return .{ .state = next_state, .decision = decision };
}

/// Drains complete events, quarantining dropped input and stopping after the first dispatch.
pub fn drainLauncherEvents(
    ops: *const LauncherDrainOps,
    initial_state: LauncherEventState,
    poll_timeout_ms: i32,
) LauncherDrainResult {
    var result = LauncherDrainResult{
        .state = initial_state,
        .events_read = 0,
        .dispatched_event = null,
        .status = .idle,
    };

    if (ops.notification_pending(ops.context)) {
        result.status = .notified;
        return result;
    }

    var poll_result = ops.poll(ops.context, poll_timeout_ms);
    while (poll_result == .interrupted) {
        if (ops.notification_pending(ops.context)) {
            result.status = .notified;
            return result;
        }
        poll_result = ops.poll(ops.context, poll_timeout_ms);
    }
    switch (poll_result) {
        .not_ready => return result,
        .failure => {
            result.status = .poll_failure;
            return result;
        },
        .ready => {},
        .interrupted => unreachable,
    }

    while (true) {
        var event_bytes: [@sizeOf(InputEvent)]u8 = undefined;
        var read_result = ops.read(ops.context, &event_bytes);
        while (read_result == .interrupted) {
            read_result = ops.read(ops.context, &event_bytes);
        }

        switch (read_result) {
            .bytes => |count| {
                if (count != @sizeOf(InputEvent)) {
                    result.status = .short_read;
                    return result;
                }

                var event: InputEvent = undefined;
                @memcpy(std.mem.asBytes(&event), &event_bytes);
                result.events_read += 1;

                if (result.state.input_recovery_pending) {
                    if (event.type == EV_SYN and event.code == SYN_REPORT) {
                        result.state = ops.on_input_resync(ops.context);
                        result.state.input_recovery_pending = false;
                    }
                } else if (event.type == EV_SYN and event.code == SYN_DROPPED) {
                    result.state = ops.on_input_lost(ops.context, result.state);
                    result.state.input_recovery_pending = true;
                } else if (event.type == EV_KEY) handle: {
                    event = result.state.nav.translate(event, menu_sticks) orelse break :handle;
                    ops.on_key_event(ops.context, event);
                    const event_result = processLauncherEvent(
                        event,
                        result.state,
                        buttons.keycode(.volume_up),
                        buttons.keycode(.volume_down),
                        buttons.keycode(.menu),
                        buttons.keycode(.y),
                        buttons.keycode(.l1),
                        ops.screenshot_enabled,
                    );
                    result.state = event_result.state;
                    if (event_result.decision.brightness_delta) |delta| {
                        ops.on_brightness(ops.context, delta);
                    } else if (event_result.decision.volume_delta) |delta| {
                        ops.on_volume(ops.context, delta);
                    }
                    if (event_result.decision.screenshot) {
                        ops.on_screenshot(ops.context);
                    }
                    if (event_result.decision.record) {
                        ops.on_record(ops.context);
                    }
                    if (event_result.decision.dispatch) {
                        ops.on_dispatch(ops.context, event);
                        result.dispatched_event = event;
                        result.status = .stopped_after_dispatch;
                        return result;
                    }
                }
            },
            .would_block => {
                result.status = .drained;
                return result;
            },
            .eof => {
                result.status = .eof;
                return result;
            },
            .failure => {
                result.status = .read_failure;
                return result;
            },
            .interrupted => unreachable,
        }

        poll_result = ops.poll(ops.context, 0);
        while (poll_result == .interrupted) {
            if (ops.notification_pending(ops.context)) {
                result.status = .notified;
                return result;
            }
            poll_result = ops.poll(ops.context, 0);
        }
        switch (poll_result) {
            .not_ready => {
                result.status = .drained;
                return result;
            },
            .failure => {
                result.status = .poll_failure;
                return result;
            },
            .ready => {},
            .interrupted => unreachable,
        }
    }
}

/// Waits for framebuffer synchronization, retrying interrupts and returning after any other result.
pub fn waitForVsync(fd: i32) void {
    var dummy: u32 = 0;
    while (true) {
        const ret = linux.ioctl(fd, 0x80044620, @intFromPtr(&dummy));
        const ret_i: isize = @bitCast(ret);
        if (ret_i >= 0) return;
        const err: linux.E = @enumFromInt(-ret_i);
        if (err == linux.E.INTR) continue;
        return;
    }
}

/// Polls one input descriptor for the requested timeout and returns Linux's signed result.
pub fn pollInput(fd: i32, timeout_ms: i32) isize {
    var pfd = linux.pollfd{ .fd = fd, .events = linux.POLL.IN, .revents = 0 };
    const ret = linux.poll(@as([*]linux.pollfd, @ptrCast(&pfd)), 1, timeout_ms);
    return @bitCast(ret);
}

/// Discards complete queued input events until the descriptor is no longer ready.
pub fn drainInput(fd: i32) void {
    var ev: InputEvent = undefined;
    while (pollInput(fd, 0) > 0) {
        const n = linux.read(fd, @ptrCast(&ev), @sizeOf(InputEvent));
        const n_i: isize = @bitCast(n);
        if (n_i <= 0) break;
    }
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
} else struct {};
