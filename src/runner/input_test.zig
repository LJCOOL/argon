//! Exercises input behavior and regression cases.

const subject = @import("input.zig");
const EV_KEY = subject.TestAccess.EV_KEY;
const EV_KEY_DOWN = subject.TestAccess.EV_KEY_DOWN;
const EV_KEY_UP = subject.TestAccess.EV_KEY_UP;
const FF_TAP_THRESHOLD_US = subject.FF_TAP_THRESHOLD_US;
const InputEvent = subject.TestAccess.InputEvent;
const advanceStylus = subject.TestAccess.advanceStylus;

const dev_screenshot = subject.TestAccess.dev_screenshot;
const device = subject.TestAccess.device;
const emitFfEdge = subject.TestAccess.emitFfEdge;
const ffAbortChord = subject.TestAccess.ffAbortChord;
const ffChordCompletes = subject.ffChordCompletes;
const ffChordIsTap = subject.ffChordIsTap;
const ffEdgeForHold = subject.ffEdgeForHold;
const ffProbeMenuDown = subject.TestAccess.ffProbeMenuDown;
const handleDevScreenshotEvent = subject.TestAccess.handleDevScreenshotEvent;
const handleSaveStateOpenEvent = subject.handleSaveStateOpenEvent;

const inputPollCallback = subject.inputPollCallback;
const inputStateCallback = subject.inputStateCallback;
const isDevScreenshotChord = subject.TestAccess.isDevScreenshotChord;
const joypadBit = subject.TestAccess.joypadBit;
const keycodeToJoypadId = subject.TestAccess.keycodeToJoypadId;
const libretro = subject.TestAccess.libretro;
const menuExitHolds = subject.menuExitHolds;
const pointerStateCallback = subject.TestAccess.pointerStateCallback;
const std = @import("std");
const input_map = @import("input_map");
const vol_brt = subject.TestAccess.vol_brt;
const consumePendingVolume = subject.consumePendingVolume;
const consumePendingBrightness = subject.consumePendingBrightness;
const consumePendingSaveStateOpen = subject.consumePendingSaveStateOpen;

test "pointer callback maps the centered stylus" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();

    st.stylus_x = 128;
    st.stylus_y = 96;
    st.button_state = 0;
    try std.testing.expect(@abs(pointerStateCallback(&st, .x)) < 300);
    try std.testing.expect(@abs(pointerStateCallback(&st, .y)) < 300);
    try std.testing.expectEqual(@as(i16, 0), pointerStateCallback(&st, .pressed));
}

test "pending control values coalesce and consume" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    var pipe_fds: [2]i32 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), std.c.pipe(@ptrCast(&pipe_fds)));
    try std.testing.expectEqual(
        @as(c_int, 0),
        std.c.fcntl(pipe_fds[0], std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true }))),
    );
    defer {
        _ = std.c.close(pipe_fds[0]);
        _ = std.c.close(pipe_fds[1]);
    }

    const old_volume = vol_brt.vol_speaker;
    const old_brightness = vol_brt.br_level;
    const old_usb_audio_card = vol_brt.usb_audio_card;
    defer {
        vol_brt.vol_speaker = old_volume;
        vol_brt.br_level = old_brightness;
        vol_brt.usb_audio_card = old_usb_audio_card;
    }

    st.event_fd = pipe_fds[0];
    st.button_state = 0;
    st.menu_held = false;
    vol_brt.vol_speaker = 2;
    vol_brt.br_level = 5;
    vol_brt.usb_audio_card = -1;
    st.pending_volume = null;
    st.pending_brightness = null;

    const events = [_]InputEvent{
        .{ .time_sec = 1, .time_usec = 0, .type = EV_KEY, .code = device.config.KEY_VOL_UP, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 1, .type = EV_KEY, .code = device.config.KEY_VOL_UP, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 2, .type = EV_KEY, .code = device.config.KEY_VOL_DOWN, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 3, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 4, .type = EV_KEY, .code = device.config.KEY_VOL_UP, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 5, .type = EV_KEY, .code = device.config.KEY_VOL_UP, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 6, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_UP },
    };
    const event_bytes = std.mem.sliceAsBytes(events[0..]);
    try std.testing.expectEqual(@as(isize, @intCast(event_bytes.len)), std.c.write(pipe_fds[1], event_bytes.ptr, event_bytes.len));
    inputPollCallback();

    try std.testing.expectEqual(@as(u8, 3), vol_brt.vol_speaker);
    try std.testing.expectEqual(@as(u8, 7), vol_brt.br_level);
    try std.testing.expectEqual(@as(?u8, 30), consumePendingVolume(&st));
    try std.testing.expectEqual(@as(?u8, 70), consumePendingBrightness(&st));
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume(&st));
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness(&st));
}

test "pending control values republish the level at the rails" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    var pipe_fds: [2]i32 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), std.c.pipe(@ptrCast(&pipe_fds)));
    try std.testing.expectEqual(
        @as(c_int, 0),
        std.c.fcntl(pipe_fds[0], std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true }))),
    );
    defer {
        _ = std.c.close(pipe_fds[0]);
        _ = std.c.close(pipe_fds[1]);
    }

    const old_volume = vol_brt.vol_speaker;
    const old_brightness = vol_brt.br_level;
    const old_usb_audio_card = vol_brt.usb_audio_card;
    defer {
        vol_brt.vol_speaker = old_volume;
        vol_brt.br_level = old_brightness;
        vol_brt.usb_audio_card = old_usb_audio_card;
    }

    st.event_fd = pipe_fds[0];
    st.button_state = 0;
    st.menu_held = false;
    vol_brt.vol_speaker = 10;
    vol_brt.br_level = 0;
    vol_brt.usb_audio_card = -1;
    st.pending_volume = null;
    st.pending_brightness = null;

    const events = [_]InputEvent{
        .{ .time_sec = 1, .time_usec = 0, .type = EV_KEY, .code = device.config.KEY_VOL_UP, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 1, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 2, .type = EV_KEY, .code = device.config.KEY_VOL_DOWN, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 3, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_UP },
    };
    const event_bytes = std.mem.sliceAsBytes(events[0..]);
    try std.testing.expectEqual(@as(isize, @intCast(event_bytes.len)), std.c.write(pipe_fds[1], event_bytes.ptr, event_bytes.len));
    inputPollCallback();

    try std.testing.expectEqual(@as(?u8, 100), consumePendingVolume(&st));
    try std.testing.expectEqual(@as(?u8, 0), consumePendingBrightness(&st));
}

test "input lifecycle clears pending control values" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;

    st.pending_volume = 70;
    st.pending_brightness = 80;
    _ = subject.init(&st, .{}) catch {};
    subject.deinit(&st);
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume(&st));
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness(&st));

    st.pending_volume = 70;
    st.pending_brightness = 80;
    subject.deinit(&st);
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume(&st));
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness(&st));
}

test "pointer callback maps stylus endpoints" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();

    st.button_state = 0;
    st.stylus_x = 0;
    st.stylus_y = 0;
    try std.testing.expectEqual(@as(i16, -0x7fff), pointerStateCallback(&st, .x));
    try std.testing.expectEqual(@as(i16, -0x7fff), pointerStateCallback(&st, .y));

    st.stylus_x = 255;
    st.stylus_y = 191;
    try std.testing.expectEqual(@as(i16, 0x7fff), pointerStateCallback(&st, .x));
    try std.testing.expectEqual(@as(i16, 0x7fff), pointerStateCallback(&st, .y));
}

test "pointer callback rejects unsupported requests" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();

    st.button_state = 0;
    try std.testing.expectEqual(@as(i16, 0), inputStateCallback(
        1,
        libretro.RETRO_DEVICE_POINTER,
        0,
        libretro.RETRO_DEVICE_ID_POINTER_X,
    ));
    try std.testing.expectEqual(@as(i16, 0), inputStateCallback(
        0,
        libretro.RETRO_DEVICE_POINTER,
        1,
        libretro.RETRO_DEVICE_ID_POINTER_X,
    ));
    try std.testing.expectEqual(@as(i16, 0), inputStateCallback(
        0,
        libretro.RETRO_DEVICE_POINTER,
        0,
        99,
    ));
}

test "stylus mode withholds dpad and exposes pen down" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();

    st.touch_controls_enabled = true;
    st.button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT);
    try std.testing.expectEqual(@as(i16, 0), inputStateCallback(
        0,
        libretro.RETRO_DEVICE_JOYPAD,
        0,
        libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT,
    ));
    try std.testing.expectEqual(@as(i16, 1), inputStateCallback(
        0,
        libretro.RETRO_DEVICE_POINTER,
        0,
        libretro.RETRO_DEVICE_ID_POINTER_PRESSED,
    ));
}

test "disabled touch controls keep directional buttons available with L2" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();

    st.touch_controls_enabled = false;
    st.button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT);
    try std.testing.expectEqual(@as(i16, 1), inputStateCallback(
        0,
        libretro.RETRO_DEVICE_JOYPAD,
        0,
        libretro.RETRO_DEVICE_ID_JOYPAD_L2,
    ));
    try std.testing.expectEqual(@as(i16, 1), inputStateCallback(
        0,
        libretro.RETRO_DEVICE_JOYPAD,
        0,
        libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT,
    ));
    try std.testing.expectEqual(@as(i16, 0), inputStateCallback(
        0,
        libretro.RETRO_DEVICE_POINTER,
        0,
        libretro.RETRO_DEVICE_ID_POINTER_PRESSED,
    ));
}

test "stylus movement clamps at screen edges" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();

    st.touch_controls_enabled = true;
    st.stylus_x = 255;
    st.stylus_y = 0;
    st.button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP);
    advanceStylus(&st);
    try std.testing.expectEqual(@as(u8, 255), st.stylus_x);
    try std.testing.expectEqual(@as(u8, 0), st.stylus_y);
    st.stylus_y = 191;
    st.button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN);
    advanceStylus(&st);
    try std.testing.expectEqual(@as(u8, 191), st.stylus_y);
    try std.testing.expectEqual(@as(u8, 191), subject.pointerPosition().?.y);
    st.button_state = 0;
    try std.testing.expect(subject.pointerPosition() == null);
    st.button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2);
    st.touch_controls_enabled = false;
    try std.testing.expect(subject.pointerPosition() == null);
}

test "menuExitHolds: short press under 500ms exits" {
    try std.testing.expect(menuExitHolds(499_999, true, false, false, false, false, false));
}

test "menuExitHolds: exactly 500ms does not exit (boundary is strict <)" {
    try std.testing.expect(!menuExitHolds(500_000, true, false, false, false, false, false));
}

test "menuExitHolds: zero-length hold exits" {
    try std.testing.expect(menuExitHolds(0, true, false, false, false, false, false));
}

test "menuExitHolds: orphan up (no menu down seen) never exits" {
    try std.testing.expect(!menuExitHolds(100_000, false, false, false, false, false, false));
    try std.testing.expect(!menuExitHolds(0, false, false, false, false, false, false));
}

test "menuExitHolds: volume chord suppresses exit" {
    try std.testing.expect(!menuExitHolds(100_000, true, true, false, false, false, false));
}

test "menuExitHolds: disc chord suppresses exit" {
    try std.testing.expect(!menuExitHolds(100_000, true, false, true, false, false, false));
}

test "menuExitHolds: both chords suppress exit" {
    try std.testing.expect(!menuExitHolds(100_000, true, true, true, false, false, false));
}

test "menuExitHolds: negative hold (ts arithmetic guard) exits" {
    try std.testing.expect(menuExitHolds(-100, true, false, false, false, false, false));
}

test "menuExitHolds: FF chord tap at 200ms never exits" {
    try std.testing.expect(!menuExitHolds(200_000, true, false, false, true, false, false));
}

test "menuExitHolds: FF chord hold at 300ms never exits" {
    try std.testing.expect(!menuExitHolds(300_000, true, false, false, true, false, false));
}

test "menuExitHolds: FF chord hold at 500ms exit boundary never exits" {
    try std.testing.expect(!menuExitHolds(500_000, true, false, false, true, false, false));
}

test "ffChordIsTap: 199999us is a tap" {
    try std.testing.expect(ffChordIsTap(199_999));
}

test "ffChordIsTap: 250000us boundary is a hold (strict <)" {
    try std.testing.expect(!ffChordIsTap(250_000));
}

test "ffChordIsTap: 299999us is a hold" {
    try std.testing.expect(!ffChordIsTap(299_999));
}

test "ffChordCompletes: R held through release completes" {
    try std.testing.expect(ffChordCompletes(true, 0));
}

test "ffChordCompletes: release within 100ms grace completes" {
    try std.testing.expect(ffChordCompletes(false, 100_000));
}

test "ffChordCompletes: release beyond 100ms grace aborts" {
    try std.testing.expect(!ffChordCompletes(false, 100_001));
}

test "menuExitHolds: aborted FF chord reverts to plain press and exits" {
    try std.testing.expect(menuExitHolds(100_000, true, false, false, false, false, false));
}

test "development screenshot helper consumes enabled Menu plus Y" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    try std.testing.expect(isDevScreenshotChord(true, device.config.KEY_Y, EV_KEY_DOWN, true));
    try std.testing.expect(!isDevScreenshotChord(false, device.config.KEY_Y, EV_KEY_DOWN, true));

    var used = false;
    dev_screenshot.complete();
    defer dev_screenshot.complete();

    try std.testing.expect(handleDevScreenshotEvent(true, device.config.KEY_Y, EV_KEY_DOWN, true, &used));
    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(used);

    var test_button_state: u32 = 0;
    if (!handleDevScreenshotEvent(true, device.config.KEY_Y, EV_KEY_DOWN, true, &used)) {
        test_button_state |= joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y);
    }
    try std.testing.expectEqual(@as(u32, 0), test_button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y));
    try std.testing.expect(!menuExitHolds(100_000, true, false, false, false, true, false));

    var disabled_used = false;
    try std.testing.expect(!handleDevScreenshotEvent(true, device.config.KEY_Y, EV_KEY_DOWN, false, &disabled_used));
    st.button_state = 0;
    if (!handleDevScreenshotEvent(true, device.config.KEY_Y, EV_KEY_DOWN, false, &disabled_used)) {
        if (keycodeToJoypadId(device.config.KEY_Y)) |id| {
            st.button_state |= @as(u32, 1) << id;
        }
    }
    try std.testing.expect(st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y) != 0);
}

test "Menu plus X queues an ungated Save States open and consumes X" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    var used = false;
    try std.testing.expect(handleSaveStateOpenEvent(&st, true, device.config.KEY_X, EV_KEY_DOWN, &used));
    try std.testing.expect(used);
    try std.testing.expect(consumePendingSaveStateOpen(&st));
    try std.testing.expect(!consumePendingSaveStateOpen(&st));

    used = false;
    try std.testing.expect(handleSaveStateOpenEvent(&st, true, device.config.KEY_X, EV_KEY_UP, &used));
    try std.testing.expect(used);
    try std.testing.expect(!consumePendingSaveStateOpen(&st));
}

test "FF_TAP_THRESHOLD_US: us-to-ns conversion is 250ms (250_000_000)" {
    try std.testing.expect(FF_TAP_THRESHOLD_US * 1_000 == 250_000_000);
}

test "ffEdgeForHold: 280ms completed hold emits hold edge (CR-01 grace-gap window)" {
    try std.testing.expect(ffEdgeForHold(280_000, false) == .hold);
}

test "ffEdgeForHold: 199999us tap emits toggle edge" {
    try std.testing.expect(ffEdgeForHold(199_999, false) == .toggle);
}

test "ffEdgeForHold: 250000us boundary emits hold edge (strict < parity with ffChordIsTap)" {
    try std.testing.expect(ffEdgeForHold(250_000, false) == .hold);
}

test "ffEdgeForHold: spent one-edge budget emits no edge (D-08)" {
    try std.testing.expect(ffEdgeForHold(300_000, true) == .none);
    try std.testing.expect(ffEdgeForHold(100_000, true) == .none);
}

test "emitFfEdge: completed 280ms hold sets hold flag + fired budget (CR-01 same-drain parity)" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    st.menu_down_ts_sec = 1_000_000;
    st.menu_down_ts_usec = 0;
    st.menu_up_ts_sec = 1_000_000;
    st.menu_up_ts_usec = 280_000;
    st.hold_edge_fired = false;
    st.pending_ff_toggle = false;
    st.pending_ff_hold = false;
    emitFfEdge(&st);
    try std.testing.expect(st.pending_ff_hold);
    try std.testing.expect(st.hold_edge_fired);
    try std.testing.expect(!st.pending_ff_toggle);
}

test "emitFfEdge: completed 200ms tap sets toggle flag only" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    st.menu_down_ts_sec = 1_000_000;
    st.menu_down_ts_usec = 0;
    st.menu_up_ts_sec = 1_000_000;
    st.menu_up_ts_usec = 200_000;
    st.hold_edge_fired = false;
    st.pending_ff_toggle = false;
    st.pending_ff_hold = false;
    emitFfEdge(&st);
    try std.testing.expect(st.pending_ff_toggle);
    try std.testing.expect(!st.pending_ff_hold);
    try std.testing.expect(!st.hold_edge_fired);
}

test "emitFfEdge: budget spent emits nothing (one edge max)" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    st.menu_down_ts_sec = 1_000_000;
    st.menu_down_ts_usec = 0;
    st.menu_up_ts_sec = 1_000_000;
    st.menu_up_ts_usec = 280_000;
    st.hold_edge_fired = ffEdgeForHold(280_000, false) == .hold;
    st.pending_ff_toggle = false;
    st.pending_ff_hold = false;
    emitFfEdge(&st);
    try std.testing.expect(!st.pending_ff_toggle);
    try std.testing.expect(!st.pending_ff_hold);
}

test "ffAbortChord: retracts pending hold edge and clears chord-used flag (WR-01)" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    st.menu_ff_used = ffChordIsTap(0);
    st.pending_ff_hold = ffEdgeForHold(300_000, false) == .hold;
    st.hold_edge_fired = ffEdgeForHold(300_000, false) == .hold;
    ffAbortChord(&st);
    try std.testing.expect(!st.menu_ff_used);
    try std.testing.expect(!st.pending_ff_hold);
    try std.testing.expect(st.hold_edge_fired);
}

test "ffProbeMenuDown: latched R held across presses forms chord with bit clear (WR-02)" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    st.button_state = 0;
    st.r_held = ffChordIsTap(0);
    st.menu_ff_used = !ffChordIsTap(0);
    st.r_chord_live = !ffChordIsTap(0);
    ffProbeMenuDown(&st);
    try std.testing.expect(st.menu_ff_used);
    try std.testing.expect(st.r_chord_live);
}

test "ffProbeMenuDown: latched R held with bit set forms chord and clears bit (D-04)" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    st.button_state |= (@as(u32, 1) << r_id);
    st.r_held = ffChordIsTap(0);
    st.menu_ff_used = !ffChordIsTap(0);
    st.r_chord_live = !ffChordIsTap(0);
    ffProbeMenuDown(&st);
    try std.testing.expect(st.menu_ff_used);
    try std.testing.expect(st.r_chord_live);
    try std.testing.expect(st.button_state & (@as(u32, 1) << r_id) == 0);
}

test "ffProbeMenuDown: no latch is a no-op" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    st.button_state |= (@as(u32, 1) << r_id);
    st.r_held = !ffChordIsTap(0);
    st.menu_ff_used = !ffChordIsTap(0);
    st.r_chord_live = !ffChordIsTap(0);
    ffProbeMenuDown(&st);
    try std.testing.expect(!st.menu_ff_used);
    try std.testing.expect(!st.r_chord_live);
    try std.testing.expect(st.button_state & (@as(u32, 1) << r_id) != 0);
}

test "FF hold_us arithmetic: 2200s diff scales in i64 without i32 wrap (WR-03)" {
    const up_sec: isize = 1_002_200;
    const down_sec: isize = 1_000_000;
    const up_usec: isize = 0;
    const down_usec: isize = 0;
    const hold_us = (@as(i64, up_sec) - @as(i64, down_sec)) * 1_000_000 +
        (@as(i64, up_usec) - @as(i64, down_usec));
    try std.testing.expect(hold_us == 2_200_000_000);
}

test "inputPollCallback consumes initial and repeat Menu+VOL events" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    var pipe_fds: [2]i32 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), std.c.pipe(@ptrCast(&pipe_fds)));
    try std.testing.expectEqual(
        @as(c_int, 0),
        std.c.fcntl(pipe_fds[0], std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true }))),
    );
    defer {
        _ = std.c.close(pipe_fds[0]);
        _ = std.c.close(pipe_fds[1]);
    }

    const old_br_level = vol_brt.br_level;
    const old_br_last_change_ns = vol_brt.br_last_change_ns;
    const old_br_pending_write = vol_brt.br_pending_write;
    const old_vol_speaker = vol_brt.vol_speaker;
    const old_vol_headphone = vol_brt.vol_headphone;
    const old_usb_audio_card = vol_brt.usb_audio_card;
    defer {
        vol_brt.br_level = old_br_level;
        vol_brt.br_last_change_ns = old_br_last_change_ns;
        vol_brt.br_pending_write = old_br_pending_write;
        vol_brt.vol_speaker = old_vol_speaker;
        vol_brt.vol_headphone = old_vol_headphone;
        vol_brt.usb_audio_card = old_usb_audio_card;
    }

    st.event_fd = pipe_fds[0];
    st.button_state = 0;
    st.menu_held = false;
    st.menu_down_seen = false;
    st.menu_vol_used = false;
    st.menu_disc_used = false;
    st.menu_ff_used = false;
    st.r_chord_live = false;
    st.r_held = false;
    st.menu_up_pending = false;
    st.pending_disc_swap = false;
    st.pending_settings_open = false;
    st.hold_edge_fired = false;
    st.pending_ff_toggle = false;
    st.pending_ff_hold = false;
    st.r_chord_release_pending = false;
    st.any_event_seen = false;
    vol_brt.br_level = 5;
    vol_brt.br_last_change_ns = 0;
    vol_brt.br_pending_write = false;
    vol_brt.vol_speaker = 2;
    vol_brt.vol_headphone = 2;
    vol_brt.usb_audio_card = -1;

    const events = [_]InputEvent{
        .{ .time_sec = 1, .time_usec = 0, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 1, .type = EV_KEY, .code = device.config.KEY_VOL_UP, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 2, .type = EV_KEY, .code = device.config.KEY_VOL_UP, .value = 2 },
        .{ .time_sec = 1, .time_usec = 3, .type = EV_KEY, .code = device.config.KEY_VOL_DOWN, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 4, .type = EV_KEY, .code = device.config.KEY_VOL_DOWN, .value = 2 },
        .{ .time_sec = 1, .time_usec = 5, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_UP },
        .{ .time_sec = 1, .time_usec = 6, .type = EV_KEY, .code = device.config.KEY_A, .value = EV_KEY_DOWN },
    };
    const event_bytes = std.mem.sliceAsBytes(events[0..]);
    try std.testing.expectEqual(@as(isize, @intCast(event_bytes.len)), std.c.write(pipe_fds[1], event_bytes.ptr, event_bytes.len));

    inputPollCallback();

    try std.testing.expectEqual(@as(u8, 5), vol_brt.br_level);
    try std.testing.expect(vol_brt.br_pending_write);
    try std.testing.expect(st.menu_vol_used);
    try std.testing.expectEqual(@as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_A)), st.button_state);
    try std.testing.expect(!menuExitHolds(100_000, st.menu_down_seen, st.menu_vol_used, st.menu_disc_used, st.menu_ff_used, st.menu_screenshot_used, st.menu_save_state_used));

    st.menu_held = false;
    st.menu_down_seen = false;
    st.menu_vol_used = false;
    st.menu_up_pending = false;
    vol_brt.br_level = 5;
    vol_brt.br_pending_write = false;

    const trailing_repeat = InputEvent{
        .time_sec = 1,
        .time_usec = 7,
        .type = EV_KEY,
        .code = device.config.KEY_VOL_UP,
        .value = 2,
    };
    const trailing_bytes = std.mem.asBytes(&trailing_repeat);
    try std.testing.expectEqual(@as(isize, @intCast(trailing_bytes.len)), std.c.write(pipe_fds[1], trailing_bytes.ptr, trailing_bytes.len));
    inputPollCallback();

    try std.testing.expectEqual(@as(u8, 5), vol_brt.br_level);
    try std.testing.expectEqual(@as(u8, 3), vol_brt.vol_speaker);
    try std.testing.expect(!st.menu_vol_used);
}

test "Menu R2 queues one DS screen swap and consumes its Menu cycle" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    st.touch_controls_enabled = true;
    st.menu_screen_swap_used = false;
    try std.testing.expect(!subject.handleScreenSwapEvent(&st, false, device.config.KEY_R2, EV_KEY_DOWN));
    try std.testing.expect(!subject.consumePendingScreenSwap(&st));
    try std.testing.expect(subject.handleScreenSwapEvent(&st, true, device.config.KEY_R2, EV_KEY_DOWN));
    try std.testing.expect(st.menu_screen_swap_used);
    try std.testing.expect(subject.consumePendingScreenSwap(&st));
    try std.testing.expect(!subject.consumePendingScreenSwap(&st));
    try std.testing.expect(subject.handleScreenSwapEvent(&st, true, device.config.KEY_R2, 2));
    try std.testing.expect(subject.handleScreenSwapEvent(&st, true, device.config.KEY_R2, EV_KEY_DOWN));
    try std.testing.expect(!subject.consumePendingScreenSwap(&st));
    st.menu_screen_swap_used = false;
    st.touch_controls_enabled = false;
    try std.testing.expect(!subject.handleScreenSwapEvent(&st, true, device.config.KEY_R2, EV_KEY_DOWN));
}

test "screen swap chord suppresses R2 until release" {
    var st: subject.State = .{};
    subject.bind(&st);
    defer subject.unbind();
    var fds: [2]i32 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), std.c.pipe(@ptrCast(&fds)));
    defer {
        _ = std.c.close(fds[0]);
        _ = std.c.close(fds[1]);
    }
    try std.testing.expectEqual(@as(c_int, 0), std.c.fcntl(fds[0], std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true }))));
    st.event_fd = fds[0];
    st.button_state = 0;
    st.touch_controls_enabled = true;
    st.menu_screen_swap_used = false;
    st.menu_held = true;
    const chord = [_]InputEvent{
        .{ .time_sec = 1, .time_usec = 0, .type = EV_KEY, .code = device.config.KEY_R2, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 1, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_UP },
        .{ .time_sec = 1, .time_usec = 2, .type = EV_KEY, .code = device.config.KEY_R2, .value = 2 },
    };
    const bytes = std.mem.sliceAsBytes(&chord);
    try std.testing.expectEqual(@as(isize, @intCast(bytes.len)), std.c.write(fds[1], bytes.ptr, bytes.len));
    inputPollCallback();
    try std.testing.expect(subject.consumePendingScreenSwap(&st));
    try std.testing.expect(st.menu_screen_swap_used);
    try std.testing.expectEqual(@as(u32, 0), st.button_state);
    const release = InputEvent{ .time_sec = 1, .time_usec = 3, .type = EV_KEY, .code = device.config.KEY_R2, .value = EV_KEY_UP };
    try std.testing.expectEqual(@as(isize, @sizeOf(InputEvent)), std.c.write(fds[1], @ptrCast(&release), @sizeOf(InputEvent)));
    inputPollCallback();
    try std.testing.expectEqual(@as(u32, 0), st.button_state);
    var press = release;
    press.value = EV_KEY_DOWN;
    try std.testing.expectEqual(@as(isize, @sizeOf(InputEvent)), std.c.write(fds[1], @ptrCast(&press), @sizeOf(InputEvent)));
    inputPollCallback();
    try std.testing.expectEqual(joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2), st.button_state);
    try std.testing.expectEqual(@as(isize, @sizeOf(InputEvent)), std.c.write(fds[1], @ptrCast(&release), @sizeOf(InputEvent)));
    inputPollCallback();
}

const ChordHarness = struct {
    st: subject.State = .{},
    fds: [2]i32 = undefined,
    old_br_level: u8,
    old_br_last_change_ns: @TypeOf(vol_brt.br_last_change_ns),
    old_br_pending_write: bool,
    old_vol_speaker: u8,
    old_vol_headphone: u8,
    old_usb_audio_card: @TypeOf(vol_brt.usb_audio_card),

    fn begin(h: *ChordHarness) !void {
        h.old_br_level = vol_brt.br_level;
        h.old_br_last_change_ns = vol_brt.br_last_change_ns;
        h.old_br_pending_write = vol_brt.br_pending_write;
        h.old_vol_speaker = vol_brt.vol_speaker;
        h.old_vol_headphone = vol_brt.vol_headphone;
        h.old_usb_audio_card = vol_brt.usb_audio_card;
        vol_brt.br_level = 5;
        vol_brt.br_last_change_ns = 0;
        vol_brt.br_pending_write = false;
        vol_brt.vol_speaker = 5;
        vol_brt.vol_headphone = 5;
        vol_brt.usb_audio_card = -1;

        try std.testing.expectEqual(@as(c_int, 0), std.c.pipe(@ptrCast(&h.fds)));
        try std.testing.expectEqual(
            @as(c_int, 0),
            std.c.fcntl(h.fds[0], std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true }))),
        );
        h.st.event_fd = h.fds[0];
        subject.bind(&h.st);
    }

    fn end(h: *ChordHarness) void {
        subject.unbind();
        _ = std.c.close(h.fds[0]);
        _ = std.c.close(h.fds[1]);
        vol_brt.br_level = h.old_br_level;
        vol_brt.br_last_change_ns = h.old_br_last_change_ns;
        vol_brt.br_pending_write = h.old_br_pending_write;
        vol_brt.vol_speaker = h.old_vol_speaker;
        vol_brt.vol_headphone = h.old_vol_headphone;
        vol_brt.usb_audio_card = h.old_usb_audio_card;
    }

    fn feed(h: *ChordHarness, keys: []const [2]i32) !void {
        var events: [8]InputEvent = undefined;
        for (keys, 0..) |key, i| {
            events[i] = .{
                .time_sec = 1,
                .time_usec = @intCast(i),
                .type = EV_KEY,
                .code = @intCast(key[0]),
                .value = key[1],
            };
        }
        const bytes = std.mem.sliceAsBytes(events[0..keys.len]);
        try std.testing.expectEqual(@as(isize, @intCast(bytes.len)), std.c.write(h.fds[1], bytes.ptr, bytes.len));
        inputPollCallback();
    }
};

fn chordKey(code: u16, value: i32) [2]i32 {
    return .{ code, value };
}

test "menu+vol_up down and repeat step brightness, not volume" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_VOL_UP, EV_KEY_DOWN),
    });
    try std.testing.expectEqual(@as(?u8, 60), h.st.pending_brightness);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_volume);
    try std.testing.expect(h.st.menu_vol_used);
    try std.testing.expectEqual(@as(?u8, 60), consumePendingBrightness(&h.st));

    try h.feed(&.{chordKey(device.config.KEY_VOL_UP, 2)});
    try std.testing.expectEqual(@as(?u8, 70), h.st.pending_brightness);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_volume);
    try std.testing.expectEqual(@as(u8, 7), vol_brt.br_level);
    try std.testing.expectEqual(@as(u8, 5), vol_brt.vol_speaker);
    try std.testing.expect(h.st.menu_vol_used);
}

test "menu+vol_down steps brightness down" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_VOL_DOWN, EV_KEY_DOWN),
    });
    try std.testing.expectEqual(@as(?u8, 40), h.st.pending_brightness);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_volume);
}

test "vol_down alone steps volume" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{chordKey(device.config.KEY_VOL_DOWN, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(?u8, 40), h.st.pending_volume);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_brightness);
    try std.testing.expectEqual(@as(u8, 4), vol_brt.vol_speaker);
    try std.testing.expectEqual(@as(u8, 5), vol_brt.br_level);
    try std.testing.expect(!h.st.menu_vol_used);
}

test "vol_up repeat without menu keeps stepping volume" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{
        chordKey(device.config.KEY_VOL_UP, EV_KEY_DOWN),
        chordKey(device.config.KEY_VOL_UP, 2),
    });
    try std.testing.expectEqual(@as(?u8, 70), h.st.pending_volume);
    try std.testing.expectEqual(@as(u8, 7), vol_brt.vol_speaker);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_brightness);
}

test "vol release events change nothing with or without menu" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{chordKey(device.config.KEY_VOL_UP, EV_KEY_UP)});
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_volume);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_brightness);

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_VOL_UP, EV_KEY_UP),
        chordKey(device.config.KEY_VOL_DOWN, EV_KEY_UP),
    });
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_volume);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_brightness);
    try std.testing.expectEqual(@as(u8, 5), vol_brt.br_level);
    try std.testing.expectEqual(@as(u8, 5), vol_brt.vol_speaker);
    try std.testing.expect(!h.st.menu_vol_used);
}

test "menu+screenshot key with dev mode takes screenshot once on press" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    dev_screenshot.TestAccess.setDevMode(true);
    defer dev_screenshot.TestAccess.setDevMode(null);
    dev_screenshot.complete();
    defer dev_screenshot.complete();

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_Y, EV_KEY_DOWN),
    });
    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(h.st.menu_screenshot_used);
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y));

    dev_screenshot.complete();
    try h.feed(&.{
        chordKey(device.config.KEY_Y, 2),
        chordKey(device.config.KEY_Y, EV_KEY_DOWN),
    });
    try std.testing.expect(!dev_screenshot.pending());
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y));
}

test "menu+screenshot key without dev mode passes Y through" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    dev_screenshot.TestAccess.setDevMode(false);
    defer dev_screenshot.TestAccess.setDevMode(null);
    dev_screenshot.complete();
    defer dev_screenshot.complete();

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_Y, EV_KEY_DOWN),
    });
    try std.testing.expect(!dev_screenshot.pending());
    try std.testing.expect(!h.st.menu_screenshot_used);
    try std.testing.expect(h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y) != 0);
}

test "menu+screenshot key with dev mode takes screenshot while save state menu active" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    dev_screenshot.TestAccess.setDevMode(true);
    defer dev_screenshot.TestAccess.setDevMode(null);
    dev_screenshot.complete();
    defer dev_screenshot.complete();

    h.st.save_state_menu_active = true;
    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_Y, EV_KEY_DOWN),
    });
    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expectEqual(@as(usize, 0), h.st.save_state_menu_event_count);
}

test "chord keys suppressed while save state menu active" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    h.st.save_state_menu_active = true;
    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_VOL_UP, EV_KEY_DOWN),
        chordKey(device.config.KEY_VOL_UP, 2),
        chordKey(device.config.KEY_MENU, EV_KEY_UP),
        chordKey(device.config.KEY_VOL_DOWN, EV_KEY_DOWN),
    });
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_volume);
    try std.testing.expectEqual(@as(?u8, null), h.st.pending_brightness);
    try std.testing.expectEqual(@as(u8, 5), vol_brt.br_level);
    try std.testing.expectEqual(@as(u8, 5), vol_brt.vol_speaker);
    try std.testing.expect(!h.st.menu_vol_used);
}

test "menu release after volume chord does not open settings" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_VOL_UP, EV_KEY_DOWN),
        chordKey(device.config.KEY_MENU, EV_KEY_UP),
    });
    try std.testing.expect(!h.st.menu_held);
    try std.testing.expect(!h.st.pending_settings_open);
    try std.testing.expect(h.st.menu_vol_used);
    try std.testing.expect(!menuExitHolds(
        100_000,
        h.st.menu_down_seen,
        h.st.menu_vol_used,
        h.st.menu_disc_used,
        h.st.menu_ff_used,
        h.st.menu_screenshot_used,
        h.st.menu_save_state_used,
    ));
}

fn n64Harness(h: *ChordHarness) !void {
    h.st = .{};
    try h.begin();
    h.st.n64_control_layouts_enabled = true;
}

fn joy(id: c_uint) i16 {
    return inputStateCallback(0, libretro.RETRO_DEVICE_JOYPAD, 0, id);
}

fn stick(index: c_uint, id: c_uint) i16 {
    return inputStateCallback(0, libretro.RETRO_DEVICE_ANALOG, index, id);
}

const K = device.config;
const LEFT_STICK = libretro.RETRO_DEVICE_INDEX_ANALOG_LEFT;
const RIGHT_STICK = libretro.RETRO_DEVICE_INDEX_ANALOG_RIGHT;
const AX = libretro.RETRO_DEVICE_ID_ANALOG_X;
const AY = libretro.RETRO_DEVICE_ID_ANALOG_Y;

test "n64 starts in stick layout with dpad on left analog" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{ chordKey(K.KEY_RIGHT, EV_KEY_DOWN), chordKey(K.KEY_UP, EV_KEY_DOWN) });
    try std.testing.expect(h.st.n64_stick_layout);
    try std.testing.expectEqual(@as(i16, 32767), stick(LEFT_STICK, AX));
    try std.testing.expectEqual(@as(i16, -32767), stick(LEFT_STICK, AY));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_UP));
}

test "n64 opposite dpad directions cancel" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{ chordKey(K.KEY_LEFT, EV_KEY_DOWN), chordKey(K.KEY_RIGHT, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(i16, 0), stick(LEFT_STICK, AX));
}

test "n64 stick layout maps L to Z" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{chordKey(K.KEY_L, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L2));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L));
}

test "n64 L2 press toggles dpad layout" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{
        chordKey(K.KEY_L2, EV_KEY_DOWN),
        chordKey(K.KEY_L2, EV_KEY_UP),
        chordKey(K.KEY_RIGHT, EV_KEY_DOWN),
        chordKey(K.KEY_L, EV_KEY_DOWN),
    });
    try std.testing.expect(!h.st.n64_stick_layout);
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT));
    try std.testing.expectEqual(@as(i16, 0), stick(LEFT_STICK, AX));
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L2));
}

test "n64 L2 autorepeat does not toggle" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{ chordKey(K.KEY_L2, EV_KEY_DOWN), chordKey(K.KEY_L2, 2), chordKey(K.KEY_L2, 2) });
    try std.testing.expect(!h.st.n64_stick_layout);
}

test "n64 L2 and R2 never reach the core" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{ chordKey(K.KEY_L2, EV_KEY_DOWN), chordKey(K.KEY_R2, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L2));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_R2));
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2));
}

test "n64 stick layout maps A to L" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{chordKey(K.KEY_A, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_A));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L2));
}

test "n64 dpad layout maps A to Z" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{ chordKey(K.KEY_L2, EV_KEY_DOWN), chordKey(K.KEY_L2, EV_KEY_UP), chordKey(K.KEY_A, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L2));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_A));
    try std.testing.expectEqual(@as(i16, 0), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L));
}

test "n64 R2 held turns face buttons into C buttons" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{ chordKey(K.KEY_R2, EV_KEY_DOWN), chordKey(K.KEY_X, EV_KEY_DOWN), chordKey(K.KEY_A, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(i16, -32767), stick(RIGHT_STICK, AY));
    try std.testing.expectEqual(@as(i16, -32767), stick(RIGHT_STICK, AX));
    try h.feed(&.{ chordKey(K.KEY_X, EV_KEY_UP), chordKey(K.KEY_A, EV_KEY_UP), chordKey(K.KEY_B, EV_KEY_DOWN), chordKey(K.KEY_Y, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(i16, 32767), stick(RIGHT_STICK, AY));
    try std.testing.expectEqual(@as(i16, 32767), stick(RIGHT_STICK, AX));
    for ([_]c_uint{ libretro.RETRO_DEVICE_ID_JOYPAD_A, libretro.RETRO_DEVICE_ID_JOYPAD_B, libretro.RETRO_DEVICE_ID_JOYPAD_X, libretro.RETRO_DEVICE_ID_JOYPAD_Y, libretro.RETRO_DEVICE_ID_JOYPAD_L, libretro.RETRO_DEVICE_ID_JOYPAD_L2 }) |id| {
        try std.testing.expectEqual(@as(i16, 0), joy(id));
    }
}

test "n64 releasing R2 restores face buttons" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try h.feed(&.{ chordKey(K.KEY_R2, EV_KEY_DOWN), chordKey(K.KEY_A, EV_KEY_DOWN), chordKey(K.KEY_B, EV_KEY_DOWN), chordKey(K.KEY_R2, EV_KEY_UP) });
    try std.testing.expectEqual(@as(i16, 0), stick(RIGHT_STICK, AX));
    try std.testing.expectEqual(@as(i16, 0), stick(RIGHT_STICK, AY));
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L));
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_B));
}

test "n64 L2 press queues one layout notice" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    try std.testing.expect(!subject.consumePendingControlLayoutChange(&h.st));
    try h.feed(&.{ chordKey(K.KEY_L2, EV_KEY_DOWN), chordKey(K.KEY_L2, 2), chordKey(K.KEY_L2, EV_KEY_UP) });
    try std.testing.expect(subject.consumePendingControlLayoutChange(&h.st));
    try std.testing.expect(!subject.consumePendingControlLayoutChange(&h.st));
}

test "n64 L2 ignored while save state menu active" {
    var h: ChordHarness = undefined;
    try n64Harness(&h);
    defer h.end();
    subject.setSaveStateMenuActive(&h.st, true);
    try h.feed(&.{chordKey(K.KEY_L2, EV_KEY_DOWN)});
    try std.testing.expect(h.st.n64_stick_layout);
}

test "layouts disabled leaves joypad and analog unchanged" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();
    try h.feed(&.{
        chordKey(K.KEY_R2, EV_KEY_DOWN),
        chordKey(K.KEY_L2, EV_KEY_DOWN),
        chordKey(K.KEY_RIGHT, EV_KEY_DOWN),
        chordKey(K.KEY_X, EV_KEY_DOWN),
    });
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_R2));
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_L2));
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT));
    try std.testing.expectEqual(@as(i16, 1), joy(libretro.RETRO_DEVICE_ID_JOYPAD_X));
    try std.testing.expectEqual(@as(i16, 0), stick(LEFT_STICK, AX));
    try std.testing.expectEqual(@as(i16, 0), stick(RIGHT_STICK, AX));
}

test "runner tracks Brick d-pad key codes" {
    var state: subject.State = .{};
    subject.TestAccess.trackPhysicalKey(&state, 544, 1);
    try std.testing.expect(state.physical_keys[544]);
    subject.TestAccess.trackPhysicalKey(&state, 0x2ff, 1);
    try std.testing.expect(state.physical_keys[767]);
}

test "menu+L1 with dev mode queues one recording toggle and consumes the chord" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    dev_screenshot.TestAccess.setDevMode(true);
    defer dev_screenshot.TestAccess.setDevMode(null);

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_L, EV_KEY_DOWN),
        chordKey(device.config.KEY_L, 2),
        chordKey(device.config.KEY_L, EV_KEY_UP),
        chordKey(device.config.KEY_MENU, EV_KEY_UP),
    });
    try std.testing.expect(subject.consumePendingRecordToggle(&h.st));
    try std.testing.expect(!subject.consumePendingRecordToggle(&h.st));
    try std.testing.expect(!h.st.pending_settings_open);
    try std.testing.expect(h.st.menu_record_used);
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L));
}

test "menu+L1 keeps L1 from the core until released after Menu" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    dev_screenshot.TestAccess.setDevMode(true);
    defer dev_screenshot.TestAccess.setDevMode(null);

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_L, EV_KEY_DOWN),
        chordKey(device.config.KEY_MENU, EV_KEY_UP),
        chordKey(device.config.KEY_L, 2),
    });
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L));
    try h.feed(&.{
        chordKey(device.config.KEY_L, EV_KEY_UP),
        chordKey(device.config.KEY_L, EV_KEY_DOWN),
    });
    try std.testing.expect(h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L) != 0);
    try std.testing.expect(subject.consumePendingRecordToggle(&h.st));
    try std.testing.expect(!subject.consumePendingRecordToggle(&h.st));
}

test "menu+L1 without dev mode passes L1 through" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    dev_screenshot.TestAccess.setDevMode(false);
    defer dev_screenshot.TestAccess.setDevMode(null);

    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_L, EV_KEY_DOWN),
    });
    try std.testing.expect(!subject.consumePendingRecordToggle(&h.st));
    try std.testing.expect(h.st.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L) != 0);
}

test "menu+L1 toggles recording while the save state menu is open" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    dev_screenshot.TestAccess.setDevMode(true);
    defer dev_screenshot.TestAccess.setDevMode(null);

    h.st.save_state_menu_active = true;
    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_L, EV_KEY_DOWN),
        chordKey(device.config.KEY_L, EV_KEY_UP),
        chordKey(device.config.KEY_MENU, EV_KEY_UP),
    });
    try std.testing.expect(subject.consumePendingRecordToggle(&h.st));
    try std.testing.expect(h.st.save_state_menu_active);
    try std.testing.expectEqual(@as(usize, 0), h.st.save_state_menu_event_count);
}

const stick_keys = device.config.stick_keys.?;
const DIRECTION_BITS = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP) | joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN) |
    joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT) | joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT);
const UP_BIT = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP);
const DOWN_BIT = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN);

test "left stick sets the d-pad in games" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{chordKey(stick_keys.left.up, EV_KEY_DOWN)});
    try std.testing.expectEqual(UP_BIT, h.st.button_state);
    try h.feed(&.{chordKey(stick_keys.left.up, EV_KEY_UP)});
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
}

test "right stick does nothing in games but counts as activity" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{chordKey(stick_keys.right.up, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try std.testing.expect(subject.consumeAnyEventSeen(&h.st));
}

test "playstation games get no d-pad presses from either stick" {
    var h: ChordHarness = undefined;
    h.st = .{ .analog_sticks = true };
    try h.begin();
    defer h.end();

    try h.feed(&.{ chordKey(stick_keys.left.up, EV_KEY_DOWN), chordKey(stick_keys.right.up, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try h.feed(&.{chordKey(device.config.KEY_DOWN, EV_KEY_DOWN)});
    try std.testing.expectEqual(DOWN_BIT, h.st.button_state);
}

test "both sticks move the save state menu" {
    for ([_]bool{ false, true }) |analog| {
        var h: ChordHarness = undefined;
        h.st = .{ .analog_sticks = analog };
        try h.begin();
        defer h.end();
        subject.setSaveStateMenuActive(&h.st, true);

        try h.feed(&.{ chordKey(stick_keys.left.left, EV_KEY_DOWN), chordKey(stick_keys.left.left, EV_KEY_UP) });
        try h.feed(&.{ chordKey(stick_keys.right.right, EV_KEY_DOWN), chordKey(stick_keys.right.right, EV_KEY_UP) });
        try std.testing.expectEqual(subject.SaveStateMenuEvent.left, subject.consumeSaveStateMenuEvent(&h.st).?);
        try std.testing.expectEqual(subject.SaveStateMenuEvent.right, subject.consumeSaveStateMenuEvent(&h.st).?);
        try std.testing.expectEqual(null, subject.consumeSaveStateMenuEvent(&h.st));
    }
}

test "right stick sets direction bits while settings are open" {
    var h: ChordHarness = undefined;
    h.st = .{ .analog_sticks = true };
    try h.begin();
    defer h.end();

    subject.setSettingsOpen(&h.st, true);
    try h.feed(&.{chordKey(stick_keys.right.down, EV_KEY_DOWN)});
    try std.testing.expectEqual(DOWN_BIT, h.st.button_state);
    try h.feed(&.{chordKey(stick_keys.right.down, EV_KEY_UP)});
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
}

test "a right stick held as settings close leaves no direction pressed" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setSettingsOpen(&h.st, true);
    try h.feed(&.{ chordKey(stick_keys.right.down, EV_KEY_DOWN), chordKey(device.config.KEY_A, EV_KEY_DOWN) });
    subject.setSettingsOpen(&h.st, false);
    // Only the directions are recomputed; the held button is untouched.
    try std.testing.expectEqual(joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_A), h.st.button_state);
    try h.feed(&.{ chordKey(stick_keys.right.down, EV_KEY_UP), chordKey(device.config.KEY_DOWN, EV_KEY_DOWN) });
    try std.testing.expectEqual(DOWN_BIT, h.st.button_state & DIRECTION_BITS);
}

test "a left stick held as settings close stays pressed in games, but not on PlayStation" {
    for ([_]bool{ false, true }) |analog| {
        var h: ChordHarness = undefined;
        h.st = .{ .analog_sticks = analog };
        try h.begin();
        defer h.end();

        subject.setSettingsOpen(&h.st, true);
        try h.feed(&.{chordKey(stick_keys.left.up, EV_KEY_DOWN)});
        subject.setSettingsOpen(&h.st, false);
        try std.testing.expectEqual(if (analog) @as(u32, 0) else UP_BIT, h.st.button_state);
        try h.feed(&.{chordKey(stick_keys.left.up, EV_KEY_UP)});
        try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    }
}

test "a right stick released after the save state menu closes does not block the next d-pad press" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setSaveStateMenuActive(&h.st, true);
    try h.feed(&.{chordKey(stick_keys.right.down, EV_KEY_DOWN)});
    subject.setSaveStateMenuActive(&h.st, false);
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try h.feed(&.{ chordKey(stick_keys.right.down, EV_KEY_UP), chordKey(device.config.KEY_DOWN, EV_KEY_DOWN) });
    try std.testing.expectEqual(DOWN_BIT, h.st.button_state);
}

test "a left stick held as the save state menu closes waits for its release" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setSaveStateMenuActive(&h.st, true);
    try h.feed(&.{chordKey(stick_keys.left.up, EV_KEY_DOWN)});
    subject.setSaveStateMenuActive(&h.st, false);
    // Opening and closing settings must not revive the suppressed direction.
    subject.setSettingsOpen(&h.st, true);
    subject.setSettingsOpen(&h.st, false);
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try h.feed(&.{ chordKey(stick_keys.left.up, EV_KEY_UP), chordKey(stick_keys.left.up, EV_KEY_DOWN) });
    try std.testing.expectEqual(UP_BIT, h.st.button_state);
}

test "a stick flickering at the edge of the dead zone is not activity" {
    var h: ChordHarness = undefined;
    h.st = .{ .analog_sticks = true };
    try h.begin();
    defer h.end();
    defer device.test_sticks = null;

    for ([_]i16{ 3932, 0, 3950, 0 }) |x| {
        device.test_sticks = .{ .left_x = x };
        inputPollCallback();
        try std.testing.expect(!subject.consumeAnyEventSeen(&h.st));
    }
}

test "lost events release a stick that is no longer held" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{chordKey(stick_keys.left.right, EV_KEY_DOWN)});
    try std.testing.expect(h.st.button_state != 0);
    // The pipe has no key bitmap to re-read, which counts as nothing held.
    const dropped: InputEvent = .{ .time_sec = 1, .time_usec = 0, .type = 0, .code = 3, .value = 0 };
    const bytes = std.mem.asBytes(&dropped);
    try std.testing.expectEqual(@as(isize, bytes.len), std.c.write(h.fds[1], bytes, bytes.len));
    inputPollCallback();
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try h.feed(&.{ chordKey(device.config.KEY_RIGHT, EV_KEY_DOWN), chordKey(device.config.KEY_RIGHT, EV_KEY_UP) });
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
}

test "n64 stick layout accepts the left stick" {
    var h: ChordHarness = undefined;
    h.st = .{ .n64_control_layouts_enabled = true };
    try h.begin();
    defer h.end();

    try h.feed(&.{chordKey(stick_keys.left.right, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(i16, 0x7fff), inputStateCallback(0, libretro.RETRO_DEVICE_ANALOG, libretro.RETRO_DEVICE_INDEX_ANALOG_LEFT, libretro.RETRO_DEVICE_ID_ANALOG_X));
}

test "ds stylus moves with the left stick" {
    var h: ChordHarness = undefined;
    h.st = .{ .touch_controls_enabled = true };
    try h.begin();
    defer h.end();

    try h.feed(&.{ chordKey(device.config.KEY_L2, EV_KEY_DOWN), chordKey(stick_keys.left.right, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(u8, 130), h.st.stylus_x);
}

fn analogAxis(index: c_uint, id: c_uint) i16 {
    return inputStateCallback(0, libretro.RETRO_DEVICE_ANALOG, index, id);
}

const LEFT = libretro.RETRO_DEVICE_INDEX_ANALOG_LEFT;
const RIGHT = libretro.RETRO_DEVICE_INDEX_ANALOG_RIGHT;
const AXIS_X = libretro.RETRO_DEVICE_ID_ANALOG_X;
const AXIS_Y = libretro.RETRO_DEVICE_ID_ANALOG_Y;

fn expectPositions(left_x: i16, left_y: i16, right_x: i16, right_y: i16) !void {
    try std.testing.expectEqual([4]i16{ left_x, left_y, right_x, right_y }, [4]i16{
        analogAxis(LEFT, AXIS_X), analogAxis(LEFT, AXIS_Y), analogAxis(RIGHT, AXIS_X), analogAxis(RIGHT, AXIS_Y),
    });
}

test "analog needs both the system and the device" {
    try std.testing.expect(subject.wantsAnalog(true, stick_keys));
    try std.testing.expect(!subject.wantsAnalog(true, null));
    try std.testing.expect(!subject.wantsAnalog(false, stick_keys));
}

test "analog callback returns stick positions" {
    var h: ChordHarness = undefined;
    h.st = .{ .analog_sticks = true };
    try h.begin();
    defer h.end();
    device.test_sticks = .{ .left_x = 100, .left_y = -200, .right_x = 300, .right_y = -400 };
    defer device.test_sticks = null;

    inputPollCallback();
    try expectPositions(100, -200, 300, -400);
    try std.testing.expectEqual(@as(i16, 0), analogAxis(2, AXIS_X));
    try std.testing.expectEqual(@as(i16, 0), analogAxis(LEFT, 2));
}

test "positions read as centred while a menu is open" {
    var h: ChordHarness = undefined;
    h.st = .{ .analog_sticks = true };
    try h.begin();
    defer h.end();
    device.test_sticks = .{ .left_x = 30000 };
    defer device.test_sticks = null;
    inputPollCallback();

    subject.setSettingsOpen(&h.st, true);
    try expectPositions(0, 0, 0, 0);
    subject.setSettingsOpen(&h.st, false);
    try expectPositions(30000, 0, 0, 0);
    subject.setSaveStateMenuActive(&h.st, true);
    try expectPositions(0, 0, 0, 0);
}

test "positions read as centred without analog_sticks" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();
    device.test_sticks = .{ .left_x = 30000 };
    defer device.test_sticks = null;

    inputPollCallback();
    try expectPositions(0, 0, 0, 0);
    try std.testing.expect(!subject.consumeAnyEventSeen(&h.st));
}

test "positions read as centred when the gamepad is unreadable" {
    var h: ChordHarness = undefined;
    h.st = .{ .analog_sticks = true };
    try h.begin();
    defer h.end();
    device.test_sticks = .{ .left_x = 30000 };
    inputPollCallback();
    device.test_sticks = null;

    inputPollCallback();
    try expectPositions(0, 0, 0, 0);
}

test "moving a stick counts as activity; a still one does not" {
    var h: ChordHarness = undefined;
    h.st = .{ .analog_sticks = true };
    try h.begin();
    defer h.end();
    defer device.test_sticks = null;

    device.test_sticks = .{ .right_x = 8000 };
    inputPollCallback();
    try std.testing.expect(subject.consumeAnyEventSeen(&h.st));
    inputPollCallback();
    try std.testing.expect(!subject.consumeAnyEventSeen(&h.st));
    device.test_sticks = .{ .right_x = 8000 + 4095 };
    inputPollCallback();
    try std.testing.expect(!subject.consumeAnyEventSeen(&h.st));
    device.test_sticks = .{ .right_x = 8000 + 4096 };
    inputPollCallback();
    try std.testing.expect(subject.consumeAnyEventSeen(&h.st));
}

fn chordOpensCheats(layout: input_map.ButtonLayout, back_key: u16) !void {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setButtonLayout(&h.st, layout);
    subject.setCheatsAvailable(&h.st, true);
    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(back_key, EV_KEY_DOWN),
        chordKey(back_key, EV_KEY_UP),
    });
    try std.testing.expect(subject.consumePendingCheatsOpen(&h.st));
    try std.testing.expect(!subject.consumePendingCheatsOpen(&h.st));
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
}

test "menu plus back opens cheats on nintendo" {
    try chordOpensCheats(.nintendo, device.config.KEY_B);
}

test "menu plus back opens cheats on playstation" {
    try chordOpensCheats(.playstation, device.config.KEY_A);
}

test "cheats chord ignored when unavailable" {
    var st: subject.State = .{};
    var used = false;
    try std.testing.expect(!subject.handleCheatsOpenEvent(&st, true, device.config.KEY_B, EV_KEY_DOWN, &used, .nintendo));
    try std.testing.expect(!used);
    try std.testing.expect(!subject.consumePendingCheatsOpen(&st));

    subject.setCheatsAvailable(&st, true);
    try std.testing.expect(!subject.handleCheatsOpenEvent(&st, false, device.config.KEY_B, EV_KEY_DOWN, &used, .nintendo));
    try std.testing.expect(!subject.handleCheatsOpenEvent(&st, true, device.config.KEY_A, EV_KEY_DOWN, &used, .nintendo));
    try std.testing.expect(!subject.consumePendingCheatsOpen(&st));
}

test "cheat menu maps actions per layout" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setButtonLayout(&h.st, .playstation);
    subject.setCheatMenuActive(&h.st, true);
    try h.feed(&.{
        chordKey(device.config.KEY_X, EV_KEY_DOWN),
        chordKey(device.config.KEY_Y, EV_KEY_DOWN),
        chordKey(device.config.KEY_B, EV_KEY_DOWN),
        chordKey(device.config.KEY_A, EV_KEY_DOWN),
        chordKey(device.config.KEY_UP, EV_KEY_DOWN),
        chordKey(device.config.KEY_DOWN, EV_KEY_DOWN),
        chordKey(device.config.KEY_L, EV_KEY_DOWN),
        chordKey(device.config.KEY_R, EV_KEY_DOWN),
    });
    const CheatMenuEvent = subject.CheatMenuEvent;
    try std.testing.expectEqual(@as(?CheatMenuEvent, .reset_game), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, .filter), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, .toggle), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, .close), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, .up), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, .down), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, .page_up), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, .page_down), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(?CheatMenuEvent, null), subject.consumeCheatMenuEvent(&h.st));
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try std.testing.expectEqual(@as(usize, 0), h.st.save_state_menu_event_count);

    subject.setCheatMenuActive(&h.st, false);
    try std.testing.expectEqual(@as(?CheatMenuEvent, null), subject.consumeCheatMenuEvent(&h.st));
}

test "cheats chord does not trigger menu exit" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setCheatsAvailable(&h.st, true);
    try h.feed(&.{
        chordKey(device.config.KEY_MENU, EV_KEY_DOWN),
        chordKey(device.config.KEY_B, EV_KEY_DOWN),
        chordKey(device.config.KEY_MENU, EV_KEY_UP),
    });
    try std.testing.expect(h.st.menu_cheats_used);
    try std.testing.expect(!subject.menuCycleExits(&h.st, 100_000));
    try std.testing.expect(!subject.consumePendingSaveStateOpen(&h.st));
}

test "both sticks move the cheats menu" {
    for ([_]bool{ false, true }) |analog| {
        var h: ChordHarness = undefined;
        h.st = .{ .analog_sticks = analog };
        try h.begin();
        defer h.end();
        subject.setCheatMenuActive(&h.st, true);

        try h.feed(&.{ chordKey(stick_keys.left.up, EV_KEY_DOWN), chordKey(stick_keys.left.up, EV_KEY_UP) });
        try h.feed(&.{ chordKey(stick_keys.right.down, EV_KEY_DOWN), chordKey(stick_keys.right.down, EV_KEY_UP) });
        try std.testing.expectEqual(subject.CheatMenuEvent.up, subject.consumeCheatMenuEvent(&h.st).?);
        try std.testing.expectEqual(subject.CheatMenuEvent.down, subject.consumeCheatMenuEvent(&h.st).?);
        try std.testing.expectEqual(null, subject.consumeCheatMenuEvent(&h.st));
    }
}

test "a right stick held as the cheats menu closes leaves no direction pressed or blocked" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setCheatMenuActive(&h.st, true);
    try h.feed(&.{chordKey(stick_keys.right.down, EV_KEY_DOWN)});
    subject.setCheatMenuActive(&h.st, false);
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try h.feed(&.{ chordKey(stick_keys.right.down, EV_KEY_UP), chordKey(device.config.KEY_DOWN, EV_KEY_DOWN) });
    try std.testing.expectEqual(DOWN_BIT, h.st.button_state);
}

const bright_up = device.config.KEY_BRIGHTNESS_UP.?;
const bright_down = device.config.KEY_BRIGHTNESS_DOWN.?;

test "brightness keys step brightness in a game and never reach the core" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{ chordKey(bright_up, EV_KEY_DOWN), chordKey(bright_up, 2) });
    try std.testing.expectEqual(@as(?u8, 70), consumePendingBrightness(&h.st));
    try h.feed(&.{ chordKey(bright_up, EV_KEY_UP), chordKey(bright_down, EV_KEY_DOWN) });
    try std.testing.expectEqual(@as(?u8, 60), consumePendingBrightness(&h.st));
    try std.testing.expectEqual(@as(u32, 0), h.st.button_state);
    try std.testing.expectEqual(@as(u8, 5), vol_brt.vol_speaker);
}

test "a brightness key marks the Menu press used only while Menu is held" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    try h.feed(&.{ chordKey(bright_up, EV_KEY_DOWN), chordKey(bright_up, EV_KEY_UP) });
    try std.testing.expect(!h.st.menu_vol_used);
    try h.feed(&.{ chordKey(device.config.KEY_MENU, EV_KEY_DOWN), chordKey(device.config.KEY_MENU, EV_KEY_UP) });
    try std.testing.expect(!h.st.menu_vol_used);
    try h.feed(&.{ chordKey(device.config.KEY_MENU, EV_KEY_DOWN), chordKey(bright_down, EV_KEY_DOWN) });
    try std.testing.expect(h.st.menu_vol_used);
}

test "brightness keys show the level again at both ends" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    vol_brt.br_level = 0;
    try h.feed(&.{chordKey(bright_down, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(?u8, 0), consumePendingBrightness(&h.st));
    vol_brt.br_level = 10;
    try h.feed(&.{chordKey(bright_up, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(?u8, 100), consumePendingBrightness(&h.st));
}

test "brightness keys work in the Save States and Cheats cards without a late level" {
    inline for (.{ subject.setSaveStateMenuActive, subject.setCheatMenuActive }) |setActive| {
        var h: ChordHarness = undefined;
        h.st = .{};
        try h.begin();
        defer h.end();

        setActive(&h.st, true);
        try h.feed(&.{ chordKey(bright_up, EV_KEY_DOWN), chordKey(bright_up, EV_KEY_UP) });
        try std.testing.expectEqual(@as(u8, 6), vol_brt.br_level);
        try std.testing.expect(vol_brt.br_pending_write);
        try std.testing.expectEqual(@as(usize, 0), h.st.save_state_menu_event_count);
        try std.testing.expectEqual(@as(usize, 0), h.st.cheat_menu_event_count);
        setActive(&h.st, false);
        try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness(&h.st));
    }
}

test "brightness set while a card is open is saved before the card closes" {
    inline for (.{ subject.setSaveStateMenuActive, subject.setCheatMenuActive, subject.setSettingsOpen }) |setOpen| {
        var h: ChordHarness = undefined;
        h.st = .{};
        try h.begin();
        defer h.end();

        setOpen(&h.st, true);
        try h.feed(&.{chordKey(bright_up, EV_KEY_DOWN)});
        try std.testing.expect(vol_brt.br_pending_write);
        vol_brt.br_last_change_ns = vol_brt.currentMonoNs() - 500_000_000;
        inputPollCallback();
        try std.testing.expect(!vol_brt.br_pending_write);
    }
}

test "brightness keys leave no late level after the settings card closes" {
    var h: ChordHarness = undefined;
    h.st = .{};
    try h.begin();
    defer h.end();

    subject.setSettingsOpen(&h.st, true);
    try h.feed(&.{chordKey(bright_up, EV_KEY_DOWN)});
    try std.testing.expectEqual(@as(u8, 6), vol_brt.br_level);
    subject.setSettingsOpen(&h.st, false);
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness(&h.st));
}
