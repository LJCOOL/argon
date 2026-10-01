//! Exercises input behavior and regression cases.

const subject = @import("input.zig");
const EVIOCGKEY_BITMAP_BYTES = subject.EVIOCGKEY_BITMAP_BYTES;
const EV_KEY = subject.EV_KEY;
const EV_KEY_DOWN = subject.EV_KEY_DOWN;
const EV_SYN = subject.EV_SYN;
const InputEvent = subject.InputEvent;
const LauncherDrainOps = subject.LauncherDrainOps;
const LauncherDrainStatus = subject.LauncherDrainStatus;
const LauncherEventState = subject.LauncherEventState;
const LauncherPollResult = subject.LauncherPollResult;
const LauncherReadResult = subject.LauncherReadResult;
const SYN_DROPPED = subject.SYN_DROPPED;
const SYN_REPORT = subject.SYN_REPORT;
const device = subject.TestAccess.device;
const drainLauncherEvents = subject.drainLauncherEvents;
const pollInput = subject.pollInput;
const processLauncherEvent = subject.processLauncherEvent;
const stateFromKeyBitmap = subject.stateFromKeyBitmap;
const std = @import("std");

test "InputEvent has correct size" {
    try std.testing.expectEqual(@as(usize, @sizeOf(InputEvent)), 24);
}

test "InputEvent.time_sec offset is 0" {
    try std.testing.expectEqual(@as(usize, @offsetOf(InputEvent, "time_sec")), 0);
}

test "InputEvent.type offset is 16" {
    try std.testing.expectEqual(@as(usize, @offsetOf(InputEvent, "type")), 16);
}

test "EV_KEY constant is 0x01" {
    try std.testing.expectEqual(@as(u16, 0x01), EV_KEY);
}

test "EV_KEY_DOWN constant is 1" {
    try std.testing.expectEqual(@as(i32, 1), EV_KEY_DOWN);
}

test "EV_SYN recovery constants describe the evdev loss marker" {
    try std.testing.expectEqual(@as(u16, 0x00), EV_SYN);
    try std.testing.expectEqual(@as(u16, 0x00), SYN_REPORT);
    try std.testing.expectEqual(@as(u16, 0x03), SYN_DROPPED);
    try std.testing.expectEqual(@as(usize, 96), EVIOCGKEY_BITMAP_BYTES);
}

test "stateFromKeyBitmap returns only tracked key bits" {
    var bitmap = [_]u8{0} ** EVIOCGKEY_BITMAP_BYTES;
    bitmap[1 / 8] |= @as(u8, 1) << @as(u3, 1 % 8);
    bitmap[103 / 8] |= @as(u8, 1) << @as(u3, 103 % 8);
    bitmap[108 / 8] |= @as(u8, 1) << @as(u3, 108 % 8);
    bitmap[57 / 8] |= @as(u8, 1) << @as(u3, 57 % 8);

    const keys = stateFromKeyBitmap(bitmap, 1, 103, 106, 108, 105);
    try std.testing.expect(keys.menu_held);
    try std.testing.expect(keys.key_up_held);
    try std.testing.expect(keys.key_down_held);

    const invalid = stateFromKeyBitmap(bitmap, 0x300, 0x400, 0x401, 0xffff, 0x402);
    try std.testing.expect(!invalid.menu_held);
    try std.testing.expect(!invalid.key_up_held);
    try std.testing.expect(!invalid.key_down_held);
}

test "stateFromKeyBitmap tracks all four navigation keys" {
    var bitmap = [_]u8{0} ** EVIOCGKEY_BITMAP_BYTES;
    bitmap[105 / 8] |= @as(u8, 1) << @intCast(105 % 8);
    bitmap[106 / 8] |= @as(u8, 1) << @intCast(106 % 8);
    const keys = stateFromKeyBitmap(bitmap, 139, 103, 106, 108, 105);
    try std.testing.expect(keys.key_left_held);
    try std.testing.expect(keys.key_right_held);
}

test "pollInput signature compiles" {
    _ = &pollInput;
}

fn testEvent(code: u16, value: i32) InputEvent {
    return .{ .time_sec = 0, .time_usec = 0, .type = EV_KEY, .code = code, .value = value };
}

test "processLauncherEvent preserves consumed then unrelated dispatch" {
    var state: LauncherEventState = .{};
    const menu = processLauncherEvent(testEvent(139, 1), state, 115, 114, 139, device.config.KEY_Y, false);
    state = menu.state;
    const brightness = processLauncherEvent(testEvent(115, 1), state, 115, 114, 139, device.config.KEY_Y, false);
    state = brightness.state;
    try std.testing.expect(brightness.decision.consumed);
    try std.testing.expectEqual(@as(?i32, 1), brightness.decision.brightness_delta);
    try std.testing.expect(state.menu_vol_used);

    const unrelated = processLauncherEvent(testEvent(57, 1), state, 115, 114, 139, device.config.KEY_Y, false);
    try std.testing.expect(unrelated.decision.dispatch);
}

test "processLauncherEvent routes both repeat signs and preserves paths" {
    var state: LauncherEventState = .{};
    state = processLauncherEvent(testEvent(139, 1), state, 115, 114, 139, device.config.KEY_Y, false).state;
    for ([_]struct { code: u16, value: i32, delta: i32 }{
        .{ .code = 115, .value = 1, .delta = 1 },
        .{ .code = 115, .value = 2, .delta = 1 },
        .{ .code = 114, .value = 1, .delta = -1 },
        .{ .code = 114, .value = 2, .delta = -1 },
    }) |case| {
        const result = processLauncherEvent(testEvent(case.code, case.value), state, 115, 114, 139, device.config.KEY_Y, false);
        state = result.state;
        try std.testing.expect(result.decision.consumed);
        try std.testing.expectEqual(@as(?i32, case.delta), result.decision.brightness_delta);
        try std.testing.expect(state.menu_vol_used);
        const next = processLauncherEvent(testEvent(57, 1), state, 115, 114, 139, device.config.KEY_Y, false);
        try std.testing.expect(next.decision.dispatch);
    }

    const release = processLauncherEvent(testEvent(139, 0), state, 115, 114, 139, device.config.KEY_Y, false);
    try std.testing.expect(!release.state.menu_held);
    const bare_volume = processLauncherEvent(testEvent(115, 2), release.state, 115, 114, 139, device.config.KEY_Y, false);
    try std.testing.expectEqual(@as(?i32, 1), bare_volume.decision.volume_delta);
    try std.testing.expect(!bare_volume.decision.consumed);
    try std.testing.expect(!processLauncherEvent(testEvent(44, 2), bare_volume.state, 115, 114, 139, device.config.KEY_Y, false).decision.dispatch);
}

test "processLauncherEvent consumes enabled Menu plus Y" {
    var state: LauncherEventState = .{};
    state = processLauncherEvent(testEvent(device.config.KEY_MENU, EV_KEY_DOWN), state, 115, 114, device.config.KEY_MENU, device.config.KEY_Y, true).state;

    const screenshot_down = processLauncherEvent(
        testEvent(device.config.KEY_Y, EV_KEY_DOWN),
        state,
        115,
        114,
        device.config.KEY_MENU,
        device.config.KEY_Y,
        true,
    );
    try std.testing.expect(screenshot_down.decision.screenshot);
    try std.testing.expect(screenshot_down.decision.consumed);
    try std.testing.expect(!screenshot_down.decision.dispatch);
    try std.testing.expect(!screenshot_down.state.menu_dispatch_pending);

    const screenshot_repeat = processLauncherEvent(
        testEvent(device.config.KEY_Y, 2),
        screenshot_down.state,
        115,
        114,
        device.config.KEY_MENU,
        device.config.KEY_Y,
        true,
    );
    try std.testing.expect(screenshot_repeat.decision.consumed);
    try std.testing.expect(!screenshot_repeat.decision.screenshot);
    try std.testing.expect(!screenshot_repeat.decision.dispatch);

    const screenshot_up = processLauncherEvent(
        testEvent(device.config.KEY_Y, 0),
        screenshot_repeat.state,
        115,
        114,
        device.config.KEY_MENU,
        device.config.KEY_Y,
        true,
    );
    try std.testing.expect(screenshot_up.decision.consumed);
    try std.testing.expect(!screenshot_up.decision.dispatch);

    const menu_release = processLauncherEvent(
        testEvent(device.config.KEY_MENU, 0),
        screenshot_up.state,
        115,
        114,
        device.config.KEY_MENU,
        device.config.KEY_Y,
        true,
    );
    try std.testing.expect(!menu_release.decision.dispatch);

    var disabled_state: LauncherEventState = .{};
    disabled_state = processLauncherEvent(testEvent(device.config.KEY_MENU, EV_KEY_DOWN), disabled_state, 115, 114, device.config.KEY_MENU, device.config.KEY_Y, false).state;
    const disabled_y = processLauncherEvent(testEvent(device.config.KEY_Y, EV_KEY_DOWN), disabled_state, 115, 114, device.config.KEY_MENU, device.config.KEY_Y, false);
    try std.testing.expect(disabled_y.decision.dispatch);
    try std.testing.expect(!disabled_y.decision.consumed);
}

const DrainSpy = struct {
    events: []const InputEvent,
    index: usize = 0,
    read_limit: ?usize = null,
    brightness: [8]i32 = undefined,
    brightness_len: usize = 0,
    volume: [8]i32 = undefined,
    volume_len: usize = 0,
    dispatched: [8]InputEvent = undefined,
    dispatched_len: usize = 0,
    input_lost_len: usize = 0,
    input_resync_len: usize = 0,
    screenshot_len: usize = 0,
    resync_state: LauncherEventState = .{},
    trace: [32]TraceEntry = undefined,
    trace_len: usize = 0,
    poll_interruptions: usize = 0,
    notification: bool = false,
};

const TraceKind = enum {
    key,
    brightness,
    volume,
    input_lost,
    input_resync,
    dispatch,
};

const TraceEntry = struct {
    kind: TraceKind,
    code: u16 = 0,
    delta: i32 = 0,
};

fn drainSpyRecord(spy: *DrainSpy, kind: TraceKind, code: u16, delta: i32) void {
    spy.trace[spy.trace_len] = .{ .kind = kind, .code = code, .delta = delta };
    spy.trace_len += 1;
}

fn drainSpyPoll(context: ?*anyopaque, timeout_ms: i32) LauncherPollResult {
    _ = timeout_ms;
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    if (spy.poll_interruptions > 0) {
        spy.poll_interruptions -= 1;
        return .interrupted;
    }
    const has_event = spy.index < spy.events.len and
        (spy.read_limit == null or spy.index < spy.read_limit.?);
    return if (has_event) .ready else .not_ready;
}

fn drainSpyNotification(context: ?*anyopaque) bool {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    const pending = spy.notification;
    spy.notification = false;
    return pending;
}

fn drainSpyRead(context: ?*anyopaque, buffer: []u8) LauncherReadResult {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    if (spy.read_limit) |limit| {
        if (spy.index >= limit) return .would_block;
    }
    if (spy.index >= spy.events.len) return .eof;
    @memcpy(buffer, std.mem.asBytes(&spy.events[spy.index]));
    spy.index += 1;
    return .{ .bytes = buffer.len };
}

fn drainSpyKey(context: ?*anyopaque, event: InputEvent) void {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    drainSpyRecord(spy, .key, event.code, event.value);
}

fn drainSpyBrightness(context: ?*anyopaque, delta: i32) void {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    drainSpyRecord(spy, .brightness, 0, delta);
    spy.brightness[spy.brightness_len] = delta;
    spy.brightness_len += 1;
}

fn drainSpyVolume(context: ?*anyopaque, delta: i32) void {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    drainSpyRecord(spy, .volume, 0, delta);
    spy.volume[spy.volume_len] = delta;
    spy.volume_len += 1;
}

fn drainSpyInputLost(context: ?*anyopaque, state: LauncherEventState) LauncherEventState {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    _ = state;
    drainSpyRecord(spy, .input_lost, 0, 0);
    spy.input_lost_len += 1;
    return .{};
}

fn drainSpyInputResync(context: ?*anyopaque) LauncherEventState {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    drainSpyRecord(spy, .input_resync, 0, 0);
    spy.input_resync_len += 1;
    return spy.resync_state;
}

fn drainSpyDispatch(context: ?*anyopaque, event: InputEvent) void {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    drainSpyRecord(spy, .dispatch, event.code, event.value);
    spy.dispatched[spy.dispatched_len] = event;
    spy.dispatched_len += 1;
}

fn drainSpyScreenshot(context: ?*anyopaque) void {
    const spy: *DrainSpy = @ptrCast(@alignCast(context.?));
    spy.screenshot_len += 1;
}

test "drainLauncherEvents emits one screenshot request for a held Menu chord" {
    const events = [_]InputEvent{
        testEvent(1, EV_KEY_DOWN),
        testEvent(device.config.KEY_Y, EV_KEY_DOWN),
        testEvent(device.config.KEY_Y, 2),
        testEvent(device.config.KEY_Y, 0),
        testEvent(1, 0),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .screenshot_enabled = true,
        .on_screenshot = drainSpyScreenshot,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 1), spy.screenshot_len);
    try std.testing.expectEqual(@as(usize, 0), spy.dispatched_len);
    try std.testing.expectEqual(LauncherDrainStatus.drained, result.status);
    try std.testing.expect(!result.state.menu_held);
    try std.testing.expect(!result.state.menu_dispatch_pending);
}

test "drainLauncherEvents consumes brightness and preserves unrelated dispatch" {
    const events = [_]InputEvent{
        testEvent(1, 1),
        testEvent(115, 1),
        testEvent(115, 2),
        testEvent(57, 1),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 4), result.events_read);
    try std.testing.expectEqual(@as(usize, 2), spy.brightness_len);
    try std.testing.expectEqual(@as(i32, 1), spy.brightness[0]);
    try std.testing.expectEqual(@as(i32, 1), spy.brightness[1]);
    try std.testing.expectEqual(@as(usize, 0), spy.volume_len);
    try std.testing.expectEqual(@as(usize, 1), spy.dispatched_len);
    try std.testing.expectEqual(@as(u16, 57), spy.dispatched[0].code);
    try std.testing.expect(result.state.menu_vol_used);
}

test "drainLauncherEvents reports a notification before blocking" {
    var spy = DrainSpy{ .events = &.{}, .notification = true };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .notification_pending = drainSpyNotification,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(LauncherDrainStatus.notified, result.status);
    try std.testing.expectEqual(@as(usize, 0), spy.index);
}

test "drainLauncherEvents reports a notification after EINTR" {
    var spy = DrainSpy{ .events = &.{}, .poll_interruptions = 1, .notification = true };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .notification_pending = drainSpyNotification,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(LauncherDrainStatus.notified, result.status);
    try std.testing.expectEqual(@as(usize, 0), spy.index);
}

test "drainLauncherEvents retries unrelated EINTR" {
    var spy = DrainSpy{ .events = &.{}, .poll_interruptions = 1 };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .notification_pending = drainSpyNotification,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(LauncherDrainStatus.idle, result.status);
}

test "drainLauncherEvents consumes both signed brightness directions" {
    const events = [_]InputEvent{
        testEvent(1, 1),
        testEvent(114, 1),
        testEvent(114, 2),
        testEvent(1, 0),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 2), spy.brightness_len);
    try std.testing.expectEqual(@as(i32, -1), spy.brightness[0]);
    try std.testing.expectEqual(@as(i32, -1), spy.brightness[1]);
    try std.testing.expectEqual(@as(usize, 0), spy.dispatched_len);
    try std.testing.expect(result.state.menu_vol_used);
}

test "drainLauncherEvents resolves Menu-only action on release" {
    const events = [_]InputEvent{ testEvent(1, 1), testEvent(1, 0) };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 1), spy.dispatched_len);
    try std.testing.expectEqual(@as(u16, 1), spy.dispatched[0].code);
    try std.testing.expectEqual(LauncherDrainStatus.stopped_after_dispatch, result.status);
}

test "drainLauncherEvents keeps bare volume out of brightness ownership" {
    const events = [_]InputEvent{ testEvent(115, 2), testEvent(115, 1) };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 2), spy.volume_len);
    try std.testing.expectEqual(@as(i32, 1), spy.volume[0]);
    try std.testing.expectEqual(@as(i32, 1), spy.volume[1]);
    try std.testing.expectEqual(@as(usize, 0), spy.brightness_len);
    try std.testing.expectEqual(@as(usize, 1), spy.dispatched_len);
    try std.testing.expectEqual(LauncherDrainStatus.stopped_after_dispatch, result.status);
}

test "drainLauncherEvents resets Menu ownership after dropped input" {
    const events = [_]InputEvent{
        testEvent(1, 1),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_DROPPED, .value = 0 },
        testEvent(115, 2),
        testEvent(1, 0),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 1), spy.input_lost_len);
    try std.testing.expectEqual(@as(usize, 0), spy.brightness_len);
    try std.testing.expectEqual(@as(usize, 0), spy.volume_len);
    try std.testing.expectEqual(@as(usize, 0), spy.dispatched_len);
    try std.testing.expect(!result.state.menu_held);
    try std.testing.expect(!result.state.menu_vol_used);
    try std.testing.expect(!result.state.menu_dispatch_pending);
    try std.testing.expect(result.state.input_recovery_pending);
}

test "drainLauncherEvents keeps recovery pending across drains" {
    const events = [_]InputEvent{
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_DROPPED, .value = 0 },
        testEvent(115, 2),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_REPORT, .value = 0 },
        testEvent(57, 1),
    };
    var spy = DrainSpy{ .events = &events, .read_limit = 1 };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const first = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expect(first.state.input_recovery_pending);
    try std.testing.expectEqual(@as(usize, 0), spy.input_resync_len);
    spy.read_limit = null;
    const result = drainLauncherEvents(&ops, first.state, 2000);
    try std.testing.expectEqual(@as(usize, 1), spy.input_lost_len);
    try std.testing.expectEqual(@as(usize, 1), spy.input_resync_len);
    try std.testing.expect(!result.state.menu_held);
    try std.testing.expect(!result.state.menu_vol_used);
    try std.testing.expect(!result.state.menu_dispatch_pending);
    try std.testing.expectEqual(@as(usize, 0), spy.brightness_len);
    try std.testing.expectEqual(@as(usize, 0), spy.volume_len);
    try std.testing.expectEqual(@as(usize, 1), spy.dispatched_len);
    try std.testing.expectEqual(@as(u16, 57), spy.dispatched[0].code);
    try std.testing.expect(!result.state.input_recovery_pending);
}

test "drainLauncherEvents discards dropped records through SYN_REPORT" {
    const events = [_]InputEvent{
        testEvent(1, 1),
        testEvent(103, 2),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_DROPPED, .value = 0 },
        testEvent(115, 2),
        testEvent(1, 0),
        testEvent(103, 1),
        testEvent(57, 1),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_REPORT, .value = 0 },
        testEvent(44, 1),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 9), result.events_read);
    try std.testing.expectEqual(@as(usize, 1), spy.input_lost_len);
    try std.testing.expectEqual(@as(usize, 0), spy.brightness_len);
    try std.testing.expectEqual(@as(usize, 0), spy.volume_len);
    try std.testing.expectEqual(@as(usize, 1), spy.dispatched_len);
    try std.testing.expectEqual(@as(u16, 44), spy.dispatched[0].code);
}

test "drainLauncherEvents routes post-barrier events with resynchronized state" {
    const events = [_]InputEvent{
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_DROPPED, .value = 0 },
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_REPORT, .value = 0 },
        testEvent(115, 2),
    };
    var spy = DrainSpy{ .events = &events, .resync_state = .{ .menu_held = true } };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 1), spy.input_resync_len);
    try std.testing.expectEqual(@as(usize, 1), spy.brightness_len);
    try std.testing.expectEqual(@as(i32, 1), spy.brightness[0]);
    try std.testing.expectEqual(@as(usize, 0), spy.volume_len);
    try std.testing.expect(result.state.menu_held);
    try std.testing.expect(!result.state.input_recovery_pending);
}

test "drainLauncherEvents ignores repeated drops during recovery" {
    const events = [_]InputEvent{
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_DROPPED, .value = 0 },
        testEvent(115, 2),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_DROPPED, .value = 0 },
        testEvent(57, 1),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_REPORT, .value = 0 },
        testEvent(44, 1),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    const result = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 1), spy.input_lost_len);
    try std.testing.expectEqual(@as(usize, 1), spy.input_resync_len);
    try std.testing.expectEqual(@as(usize, 0), spy.brightness_len);
    try std.testing.expectEqual(@as(usize, 0), spy.volume_len);
    try std.testing.expectEqual(@as(usize, 1), spy.dispatched_len);
    try std.testing.expectEqual(@as(u16, 44), spy.dispatched[0].code);
    try std.testing.expect(!result.state.input_recovery_pending);
}

test "drainLauncherEvents traces key callbacks before side effects" {
    const events = [_]InputEvent{
        testEvent(1, 1),
        testEvent(115, 1),
        testEvent(1, 0),
        testEvent(114, 2),
        testEvent(44, 1),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    _ = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 8), spy.trace_len);
    try std.testing.expectEqual(TraceKind.key, spy.trace[0].kind);
    try std.testing.expectEqual(@as(u16, 1), spy.trace[0].code);
    try std.testing.expectEqual(TraceKind.key, spy.trace[1].kind);
    try std.testing.expectEqual(@as(u16, 115), spy.trace[1].code);
    try std.testing.expectEqual(TraceKind.brightness, spy.trace[2].kind);
    try std.testing.expectEqual(@as(i32, 1), spy.trace[2].delta);
    try std.testing.expectEqual(TraceKind.key, spy.trace[3].kind);
    try std.testing.expectEqual(@as(u16, 1), spy.trace[3].code);
    try std.testing.expectEqual(TraceKind.key, spy.trace[4].kind);
    try std.testing.expectEqual(@as(u16, 114), spy.trace[4].code);
    try std.testing.expectEqual(TraceKind.volume, spy.trace[5].kind);
    try std.testing.expectEqual(@as(i32, -1), spy.trace[5].delta);
    try std.testing.expectEqual(TraceKind.key, spy.trace[6].kind);
    try std.testing.expectEqual(@as(u16, 44), spy.trace[6].code);
    try std.testing.expectEqual(TraceKind.dispatch, spy.trace[7].kind);
    try std.testing.expectEqual(@as(u16, 44), spy.trace[7].code);
}

test "drainLauncherEvents traces Menu release dispatch order" {
    const events = [_]InputEvent{ testEvent(1, 1), testEvent(1, 0) };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    _ = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 3), spy.trace_len);
    try std.testing.expectEqual(TraceKind.key, spy.trace[0].kind);
    try std.testing.expectEqual(TraceKind.key, spy.trace[1].kind);
    try std.testing.expectEqual(TraceKind.dispatch, spy.trace[2].kind);
    try std.testing.expectEqual(@as(u16, 1), spy.trace[2].code);
}

test "drainLauncherEvents traces recovery before the next routable key" {
    const events = [_]InputEvent{
        testEvent(1, 1),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_DROPPED, .value = 0 },
        testEvent(115, 2),
        testEvent(1, 0),
        testEvent(103, 1),
        .{ .time_sec = 0, .time_usec = 0, .type = EV_SYN, .code = SYN_REPORT, .value = 0 },
        testEvent(44, 1),
    };
    var spy = DrainSpy{ .events = &events };
    const ops = LauncherDrainOps{
        .context = &spy,
        .poll = drainSpyPoll,
        .read = drainSpyRead,
        .on_key_event = drainSpyKey,
        .on_brightness = drainSpyBrightness,
        .on_volume = drainSpyVolume,
        .on_input_lost = drainSpyInputLost,
        .on_input_resync = drainSpyInputResync,
        .on_dispatch = drainSpyDispatch,
    };
    _ = drainLauncherEvents(&ops, .{}, 2000);
    try std.testing.expectEqual(@as(usize, 5), spy.trace_len);
    try std.testing.expectEqual(TraceKind.key, spy.trace[0].kind);
    try std.testing.expectEqual(TraceKind.input_lost, spy.trace[1].kind);
    try std.testing.expectEqual(TraceKind.input_resync, spy.trace[2].kind);
    try std.testing.expectEqual(TraceKind.key, spy.trace[3].kind);
    try std.testing.expectEqual(@as(u16, 44), spy.trace[3].code);
    try std.testing.expectEqual(TraceKind.dispatch, spy.trace[4].kind);
    try std.testing.expectEqual(@as(u16, 44), spy.trace[4].code);
}

test "frame loop handles every launcher drain terminal status" {
    const frame_loop_source = @embedFile("launcher_frame_loop_source");
    for ([_][]const u8{
        "var drain_result = self.input.drain(poll_timeout_ms)",
        "switch (drain_result.status)",
        ".read_failure =>",
        ".poll_failure =>",
        ".eof =>",
        ".short_read =>",
        "error.ReadFailed",
        "error.PollFailed",
        "error.InputClosed",
        "error.InputShortRead",
    }) |needle| {
        try std.testing.expect(std.mem.indexOf(u8, frame_loop_source, needle) != null);
    }
}

test "EVIOCGKEY uses the Linux evdev request value" {
    const input_runtime_source = @embedFile("launcher_input_runtime_source");
    try std.testing.expect(std.mem.indexOf(u8, input_runtime_source, "0x80604518") != null);
}

test "drainLauncherEvents uses the production launcher call site" {
    const frame_loop_source = @embedFile("launcher_frame_loop_source");
    const main_source = @embedFile("launcher_main_source");
    const input_runtime_source = @embedFile("launcher_input_runtime_source");
    const frame_loop_init = std.mem.indexOf(u8, main_source, "var loop = frame_loop.FrameLoop.init") orelse return error.TestUnexpectedResult;
    const frame_loop_run = std.mem.indexOf(u8, main_source, "try loop.run();") orelse return error.TestUnexpectedResult;
    try std.testing.expect(frame_loop_init < frame_loop_run);
    try std.testing.expect(std.mem.indexOf(
        u8,
        frame_loop_source,
        "self.input.drain(poll_timeout_ms)",
    ) != null);
    try std.testing.expect(std.mem.indexOf(u8, input_runtime_source, "input_mod.drainLauncherEvents(&ops, self.event_state, timeout_ms)") != null);
    try std.testing.expect(std.mem.indexOf(u8, main_source, "linux.read(ctx.in_fd_int") == null);
    try std.testing.expect(std.mem.indexOf(u8, main_source, "input_mod.pollInput(ctx.in_fd_int, 0)") == null);
}

test "frame loop drains returning input before completing the transition" {
    const frame_loop_source = @embedFile("launcher_frame_loop_source");
    const terminal_frame = std.mem.indexOf(u8, frame_loop_source, "returning_frame_complete = true;") orelse return error.TestUnexpectedResult;
    const drain = std.mem.indexOf(u8, frame_loop_source, "var drain_result = self.input.drain") orelse return error.TestUnexpectedResult;
    const finish = std.mem.indexOf(u8, frame_loop_source, "self.launch.finishReturn();\n                _ = self.input.syncKeyState") orelse return error.TestUnexpectedResult;
    const scheduler = std.mem.indexOf(u8, frame_loop_source, "self.input.dispatchDueRepeats") orelse return error.TestUnexpectedResult;

    try std.testing.expect(terminal_frame < drain);
    try std.testing.expect(drain < finish);
    try std.testing.expect(std.mem.indexOf(u8, frame_loop_source, "while (drain_result.status == .stopped_after_dispatch)") != null);
    try std.testing.expect(finish < scheduler);
}
