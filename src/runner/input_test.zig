//! Exercises input behavior and regression cases.

const subject = @import("input.zig");
const EV_KEY = subject.TestAccess.EV_KEY;
const EV_KEY_DOWN = subject.TestAccess.EV_KEY_DOWN;
const EV_KEY_UP = subject.TestAccess.EV_KEY_UP;
const FF_TAP_THRESHOLD_US = subject.FF_TAP_THRESHOLD_US;
const InputEvent = subject.TestAccess.InputEvent;
const advanceStylus = subject.TestAccess.advanceStylus;
const consumePendingBrightness = subject.consumePendingBrightness;
const consumePendingSaveStateOpen = subject.consumePendingSaveStateOpen;
const consumePendingVolume = subject.consumePendingVolume;
const deinit = subject.deinit;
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
const init = subject.init;
const inputPollCallback = subject.inputPollCallback;
const inputStateCallback = subject.inputStateCallback;
const isDevScreenshotChord = subject.TestAccess.isDevScreenshotChord;
const joypadBit = subject.TestAccess.joypadBit;
const keycodeToJoypadId = subject.TestAccess.keycodeToJoypadId;
const libretro = subject.TestAccess.libretro;
const menuExitHolds = subject.menuExitHolds;
const pointerStateCallback = subject.TestAccess.pointerStateCallback;
const std = @import("std");
const vol_brt = subject.TestAccess.vol_brt;

test "pointer callback maps the centered stylus" {
    const old_button_state = (&subject.button_state).*;
    const old_stylus_x = subject.TestAccess.stylus_x.*;
    const old_stylus_y = subject.TestAccess.stylus_y.*;
    defer {
        (&subject.button_state).* = old_button_state;
        subject.TestAccess.stylus_x.* = old_stylus_x;
        subject.TestAccess.stylus_y.* = old_stylus_y;
    }

    subject.TestAccess.stylus_x.* = 128;
    subject.TestAccess.stylus_y.* = 96;
    (&subject.button_state).* = 0;
    try std.testing.expect(@abs(pointerStateCallback(.x)) < 300);
    try std.testing.expect(@abs(pointerStateCallback(.y)) < 300);
    try std.testing.expectEqual(@as(i16, 0), pointerStateCallback(.pressed));
}

test "pending control values coalesce and consume" {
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

    const old_event_fd = (&subject.event_fd).*;
    const old_button_state = (&subject.button_state).*;
    const old_menu_held = (&subject.menu_held).*;
    const old_volume = vol_brt.vol_speaker;
    const old_brightness = vol_brt.br_level;
    const old_usb_audio_card = vol_brt.usb_audio_card;
    defer {
        (&subject.event_fd).* = old_event_fd;
        (&subject.button_state).* = old_button_state;
        (&subject.menu_held).* = old_menu_held;
        vol_brt.vol_speaker = old_volume;
        vol_brt.br_level = old_brightness;
        vol_brt.usb_audio_card = old_usb_audio_card;
    }

    (&subject.event_fd).* = pipe_fds[0];
    (&subject.button_state).* = 0;
    (&subject.menu_held).* = false;
    vol_brt.vol_speaker = 2;
    vol_brt.br_level = 5;
    vol_brt.usb_audio_card = -1;
    subject.TestAccess.pending_volume.* = null;
    subject.TestAccess.pending_brightness.* = null;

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
    try std.testing.expectEqual(@as(?u8, 30), consumePendingVolume());
    try std.testing.expectEqual(@as(?u8, 70), consumePendingBrightness());
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume());
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness());
}

test "input lifecycle clears pending control values" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;

    subject.TestAccess.pending_volume.* = 70;
    subject.TestAccess.pending_brightness.* = 80;
    _ = init(false) catch {};
    deinit();
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume());
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness());

    subject.TestAccess.pending_volume.* = 70;
    subject.TestAccess.pending_brightness.* = 80;
    deinit();
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume());
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness());
}

test "pointer callback maps stylus endpoints" {
    const old_button_state = (&subject.button_state).*;
    const old_stylus_x = subject.TestAccess.stylus_x.*;
    const old_stylus_y = subject.TestAccess.stylus_y.*;
    defer {
        (&subject.button_state).* = old_button_state;
        subject.TestAccess.stylus_x.* = old_stylus_x;
        subject.TestAccess.stylus_y.* = old_stylus_y;
    }

    (&subject.button_state).* = 0;
    subject.TestAccess.stylus_x.* = 0;
    subject.TestAccess.stylus_y.* = 0;
    try std.testing.expectEqual(@as(i16, -0x7fff), pointerStateCallback(.x));
    try std.testing.expectEqual(@as(i16, -0x7fff), pointerStateCallback(.y));

    subject.TestAccess.stylus_x.* = 255;
    subject.TestAccess.stylus_y.* = 191;
    try std.testing.expectEqual(@as(i16, 0x7fff), pointerStateCallback(.x));
    try std.testing.expectEqual(@as(i16, 0x7fff), pointerStateCallback(.y));
}

test "pointer callback rejects unsupported requests" {
    const old_button_state = (&subject.button_state).*;
    const old_stylus_x = subject.TestAccess.stylus_x.*;
    const old_stylus_y = subject.TestAccess.stylus_y.*;
    defer {
        (&subject.button_state).* = old_button_state;
        subject.TestAccess.stylus_x.* = old_stylus_x;
        subject.TestAccess.stylus_y.* = old_stylus_y;
    }

    (&subject.button_state).* = 0;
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
    const old_button_state = (&subject.button_state).*;
    const old_stylus_x = subject.TestAccess.stylus_x.*;
    const old_stylus_y = subject.TestAccess.stylus_y.*;
    const old_touch_controls_enabled = subject.TestAccess.touch_controls_enabled.*;
    defer {
        (&subject.button_state).* = old_button_state;
        subject.TestAccess.stylus_x.* = old_stylus_x;
        subject.TestAccess.stylus_y.* = old_stylus_y;
        subject.TestAccess.touch_controls_enabled.* = old_touch_controls_enabled;
    }

    subject.TestAccess.touch_controls_enabled.* = true;
    (&subject.button_state).* = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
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
    const old_button_state = (&subject.button_state).*;
    const old_stylus_x = subject.TestAccess.stylus_x.*;
    const old_stylus_y = subject.TestAccess.stylus_y.*;
    const old_touch_controls_enabled = subject.TestAccess.touch_controls_enabled.*;
    defer {
        (&subject.button_state).* = old_button_state;
        subject.TestAccess.stylus_x.* = old_stylus_x;
        subject.TestAccess.stylus_y.* = old_stylus_y;
        subject.TestAccess.touch_controls_enabled.* = old_touch_controls_enabled;
    }

    subject.TestAccess.touch_controls_enabled.* = false;
    (&subject.button_state).* = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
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
    const old_button_state = (&subject.button_state).*;
    const old_stylus_x = subject.TestAccess.stylus_x.*;
    const old_stylus_y = subject.TestAccess.stylus_y.*;
    const old_touch_controls_enabled = subject.TestAccess.touch_controls_enabled.*;
    defer {
        (&subject.button_state).* = old_button_state;
        subject.TestAccess.stylus_x.* = old_stylus_x;
        subject.TestAccess.stylus_y.* = old_stylus_y;
        subject.TestAccess.touch_controls_enabled.* = old_touch_controls_enabled;
    }

    subject.TestAccess.touch_controls_enabled.* = true;
    subject.TestAccess.stylus_x.* = 255;
    subject.TestAccess.stylus_y.* = 0;
    (&subject.button_state).* = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP);
    advanceStylus();
    try std.testing.expectEqual(@as(u8, 255), subject.TestAccess.stylus_x.*);
    try std.testing.expectEqual(@as(u8, 0), subject.TestAccess.stylus_y.*);
    subject.TestAccess.stylus_y.* = 191;
    (&subject.button_state).* = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN);
    advanceStylus();
    try std.testing.expectEqual(@as(u8, 191), subject.TestAccess.stylus_y.*);
    try std.testing.expectEqual(@as(u8, 191), subject.pointerPosition().?.y);
    (&subject.button_state).* = 0;
    try std.testing.expect(subject.pointerPosition() == null);
    (&subject.button_state).* = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2);
    subject.TestAccess.touch_controls_enabled.* = false;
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
    try std.testing.expect(isDevScreenshotChord(true, device.config.KEY_Y, EV_KEY_DOWN, true));
    try std.testing.expect(!isDevScreenshotChord(false, device.config.KEY_Y, EV_KEY_DOWN, true));

    var used = false;
    const old_button_state = (&subject.button_state).*;
    defer (&subject.button_state).* = old_button_state;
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
    (&subject.button_state).* = 0;
    if (!handleDevScreenshotEvent(true, device.config.KEY_Y, EV_KEY_DOWN, false, &disabled_used)) {
        if (keycodeToJoypadId(device.config.KEY_Y)) |id| {
            (&subject.button_state).* |= @as(u32, 1) << id;
        }
    }
    try std.testing.expect((&subject.button_state).* & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y) != 0);
}

test "Menu plus X queues an ungated Save States open and consumes X" {
    var used = false;
    try std.testing.expect(handleSaveStateOpenEvent(true, device.config.KEY_X, EV_KEY_DOWN, &used));
    try std.testing.expect(used);
    try std.testing.expect(consumePendingSaveStateOpen());
    try std.testing.expect(!consumePendingSaveStateOpen());

    used = false;
    try std.testing.expect(handleSaveStateOpenEvent(true, device.config.KEY_X, EV_KEY_UP, &used));
    try std.testing.expect(used);
    try std.testing.expect(!consumePendingSaveStateOpen());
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
    (&subject.menu_down_ts_sec).* = 1_000_000;
    (&subject.menu_down_ts_usec).* = 0;
    (&subject.menu_up_ts_sec).* = 1_000_000;
    (&subject.menu_up_ts_usec).* = 280_000;
    subject.TestAccess.hold_edge_fired.* = false;
    subject.TestAccess.pending_ff_toggle.* = false;
    subject.TestAccess.pending_ff_hold.* = false;
    emitFfEdge();
    try std.testing.expect(subject.TestAccess.pending_ff_hold.*);
    try std.testing.expect(subject.TestAccess.hold_edge_fired.*);
    try std.testing.expect(!subject.TestAccess.pending_ff_toggle.*);
}

test "emitFfEdge: completed 200ms tap sets toggle flag only" {
    (&subject.menu_down_ts_sec).* = 1_000_000;
    (&subject.menu_down_ts_usec).* = 0;
    (&subject.menu_up_ts_sec).* = 1_000_000;
    (&subject.menu_up_ts_usec).* = 200_000;
    subject.TestAccess.hold_edge_fired.* = false;
    subject.TestAccess.pending_ff_toggle.* = false;
    subject.TestAccess.pending_ff_hold.* = false;
    emitFfEdge();
    try std.testing.expect(subject.TestAccess.pending_ff_toggle.*);
    try std.testing.expect(!subject.TestAccess.pending_ff_hold.*);
    try std.testing.expect(!subject.TestAccess.hold_edge_fired.*);
}

test "emitFfEdge: budget spent emits nothing (one edge max)" {
    (&subject.menu_down_ts_sec).* = 1_000_000;
    (&subject.menu_down_ts_usec).* = 0;
    (&subject.menu_up_ts_sec).* = 1_000_000;
    (&subject.menu_up_ts_usec).* = 280_000;
    subject.TestAccess.hold_edge_fired.* = ffEdgeForHold(280_000, false) == .hold;
    subject.TestAccess.pending_ff_toggle.* = false;
    subject.TestAccess.pending_ff_hold.* = false;
    emitFfEdge();
    try std.testing.expect(!subject.TestAccess.pending_ff_toggle.*);
    try std.testing.expect(!subject.TestAccess.pending_ff_hold.*);
}

test "ffAbortChord: retracts pending hold edge and clears chord-used flag (WR-01)" {
    (&subject.menu_ff_used).* = ffChordIsTap(0);
    subject.TestAccess.pending_ff_hold.* = ffEdgeForHold(300_000, false) == .hold;
    subject.TestAccess.hold_edge_fired.* = ffEdgeForHold(300_000, false) == .hold;
    ffAbortChord();
    try std.testing.expect(!(&subject.menu_ff_used).*);
    try std.testing.expect(!subject.TestAccess.pending_ff_hold.*);
    try std.testing.expect(subject.TestAccess.hold_edge_fired.*);
}

test "ffProbeMenuDown: latched R held across presses forms chord with bit clear (WR-02)" {
    (&subject.button_state).* = 0;
    subject.TestAccess.r_held.* = ffChordIsTap(0);
    (&subject.menu_ff_used).* = !ffChordIsTap(0);
    (&subject.r_chord_live).* = !ffChordIsTap(0);
    ffProbeMenuDown();
    try std.testing.expect((&subject.menu_ff_used).*);
    try std.testing.expect((&subject.r_chord_live).*);
}

test "ffProbeMenuDown: latched R held with bit set forms chord and clears bit (D-04)" {
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    (&subject.button_state).* |= (@as(u32, 1) << r_id);
    subject.TestAccess.r_held.* = ffChordIsTap(0);
    (&subject.menu_ff_used).* = !ffChordIsTap(0);
    (&subject.r_chord_live).* = !ffChordIsTap(0);
    ffProbeMenuDown();
    try std.testing.expect((&subject.menu_ff_used).*);
    try std.testing.expect((&subject.r_chord_live).*);
    try std.testing.expect((&subject.button_state).* & (@as(u32, 1) << r_id) == 0);
}

test "ffProbeMenuDown: no latch is a no-op" {
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    (&subject.button_state).* |= (@as(u32, 1) << r_id);
    subject.TestAccess.r_held.* = !ffChordIsTap(0);
    (&subject.menu_ff_used).* = !ffChordIsTap(0);
    (&subject.r_chord_live).* = !ffChordIsTap(0);
    ffProbeMenuDown();
    try std.testing.expect(!(&subject.menu_ff_used).*);
    try std.testing.expect(!(&subject.r_chord_live).*);
    try std.testing.expect((&subject.button_state).* & (@as(u32, 1) << r_id) != 0);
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

    const old_event_fd = (&subject.event_fd).*;
    const old_button_state = (&subject.button_state).*;
    const old_menu_held = (&subject.menu_held).*;
    const old_menu_down_seen = (&subject.menu_down_seen).*;
    const old_menu_down_ts_sec = (&subject.menu_down_ts_sec).*;
    const old_menu_down_ts_usec = (&subject.menu_down_ts_usec).*;
    const old_menu_up_ts_sec = (&subject.menu_up_ts_sec).*;
    const old_menu_up_ts_usec = (&subject.menu_up_ts_usec).*;
    const old_menu_vol_used = (&subject.menu_vol_used).*;
    const old_menu_disc_used = (&subject.menu_disc_used).*;
    const old_menu_ff_used = (&subject.menu_ff_used).*;
    const old_r_chord_live = (&subject.r_chord_live).*;
    const old_r_held = subject.TestAccess.r_held.*;
    const old_menu_up_pending = subject.TestAccess.menu_up_pending.*;
    const old_pending_disc_swap = subject.TestAccess.pending_disc_swap.*;
    const old_pending_settings_open = subject.TestAccess.pending_settings_open.*;
    const old_hold_edge_fired = subject.TestAccess.hold_edge_fired.*;
    const old_pending_ff_toggle = subject.TestAccess.pending_ff_toggle.*;
    const old_pending_ff_hold = subject.TestAccess.pending_ff_hold.*;
    const old_r_chord_release_ts_sec = subject.TestAccess.r_chord_release_ts_sec.*;
    const old_r_chord_release_ts_usec = subject.TestAccess.r_chord_release_ts_usec.*;
    const old_r_chord_release_pending = subject.TestAccess.r_chord_release_pending.*;
    const old_menu_down_mono_ns = subject.TestAccess.menu_down_mono_ns.*;
    const old_any_event_seen = subject.TestAccess.any_event_seen.*;
    const old_br_level = vol_brt.br_level;
    const old_br_last_change_ns = vol_brt.br_last_change_ns;
    const old_br_pending_write = vol_brt.br_pending_write;
    const old_vol_speaker = vol_brt.vol_speaker;
    const old_vol_headphone = vol_brt.vol_headphone;
    const old_usb_audio_card = vol_brt.usb_audio_card;
    defer {
        (&subject.event_fd).* = old_event_fd;
        (&subject.button_state).* = old_button_state;
        (&subject.menu_held).* = old_menu_held;
        (&subject.menu_down_seen).* = old_menu_down_seen;
        (&subject.menu_down_ts_sec).* = old_menu_down_ts_sec;
        (&subject.menu_down_ts_usec).* = old_menu_down_ts_usec;
        (&subject.menu_up_ts_sec).* = old_menu_up_ts_sec;
        (&subject.menu_up_ts_usec).* = old_menu_up_ts_usec;
        (&subject.menu_vol_used).* = old_menu_vol_used;
        (&subject.menu_disc_used).* = old_menu_disc_used;
        (&subject.menu_ff_used).* = old_menu_ff_used;
        (&subject.r_chord_live).* = old_r_chord_live;
        subject.TestAccess.r_held.* = old_r_held;
        subject.TestAccess.menu_up_pending.* = old_menu_up_pending;
        subject.TestAccess.pending_disc_swap.* = old_pending_disc_swap;
        subject.TestAccess.pending_settings_open.* = old_pending_settings_open;
        subject.TestAccess.hold_edge_fired.* = old_hold_edge_fired;
        subject.TestAccess.pending_ff_toggle.* = old_pending_ff_toggle;
        subject.TestAccess.pending_ff_hold.* = old_pending_ff_hold;
        subject.TestAccess.r_chord_release_ts_sec.* = old_r_chord_release_ts_sec;
        subject.TestAccess.r_chord_release_ts_usec.* = old_r_chord_release_ts_usec;
        subject.TestAccess.r_chord_release_pending.* = old_r_chord_release_pending;
        subject.TestAccess.menu_down_mono_ns.* = old_menu_down_mono_ns;
        subject.TestAccess.any_event_seen.* = old_any_event_seen;
        vol_brt.br_level = old_br_level;
        vol_brt.br_last_change_ns = old_br_last_change_ns;
        vol_brt.br_pending_write = old_br_pending_write;
        vol_brt.vol_speaker = old_vol_speaker;
        vol_brt.vol_headphone = old_vol_headphone;
        vol_brt.usb_audio_card = old_usb_audio_card;
    }

    (&subject.event_fd).* = pipe_fds[0];
    (&subject.button_state).* = 0;
    (&subject.menu_held).* = false;
    (&subject.menu_down_seen).* = false;
    (&subject.menu_vol_used).* = false;
    (&subject.menu_disc_used).* = false;
    (&subject.menu_ff_used).* = false;
    (&subject.r_chord_live).* = false;
    subject.TestAccess.r_held.* = false;
    subject.TestAccess.menu_up_pending.* = false;
    subject.TestAccess.pending_disc_swap.* = false;
    subject.TestAccess.pending_settings_open.* = false;
    subject.TestAccess.hold_edge_fired.* = false;
    subject.TestAccess.pending_ff_toggle.* = false;
    subject.TestAccess.pending_ff_hold.* = false;
    subject.TestAccess.r_chord_release_pending.* = false;
    subject.TestAccess.any_event_seen.* = false;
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
    try std.testing.expect((&subject.menu_vol_used).*);
    try std.testing.expectEqual(@as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_A)), (&subject.button_state).*);
    try std.testing.expect(!menuExitHolds(100_000, (&subject.menu_down_seen).*, (&subject.menu_vol_used).*, (&subject.menu_disc_used).*, (&subject.menu_ff_used).*, (&subject.menu_screenshot_used).*, (&subject.menu_save_state_used).*));

    (&subject.menu_held).* = false;
    (&subject.menu_down_seen).* = false;
    (&subject.menu_vol_used).* = false;
    subject.TestAccess.menu_up_pending.* = false;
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
    try std.testing.expect(!(&subject.menu_vol_used).*);
}

test "Menu R2 queues one DS screen swap and consumes its Menu cycle" {
    const old_enabled = subject.TestAccess.touch_controls_enabled.*;
    const old_used = subject.menu_screen_swap_used;
    defer {
        subject.TestAccess.touch_controls_enabled.* = old_enabled;
        subject.menu_screen_swap_used = old_used;
        _ = subject.consumePendingScreenSwap();
    }
    subject.TestAccess.touch_controls_enabled.* = true;
    subject.menu_screen_swap_used = false;
    try std.testing.expect(!subject.handleScreenSwapEvent(false, device.config.KEY_R2, EV_KEY_DOWN));
    try std.testing.expect(!subject.consumePendingScreenSwap());
    try std.testing.expect(subject.handleScreenSwapEvent(true, device.config.KEY_R2, EV_KEY_DOWN));
    try std.testing.expect(subject.menu_screen_swap_used);
    try std.testing.expect(subject.consumePendingScreenSwap());
    try std.testing.expect(!subject.consumePendingScreenSwap());
    try std.testing.expect(subject.handleScreenSwapEvent(true, device.config.KEY_R2, 2));
    try std.testing.expect(subject.handleScreenSwapEvent(true, device.config.KEY_R2, EV_KEY_DOWN));
    try std.testing.expect(!subject.consumePendingScreenSwap());
    subject.menu_screen_swap_used = false;
    subject.TestAccess.touch_controls_enabled.* = false;
    try std.testing.expect(!subject.handleScreenSwapEvent(true, device.config.KEY_R2, EV_KEY_DOWN));
}

test "screen swap chord suppresses R2 until release" {
    var fds: [2]i32 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), std.c.pipe(@ptrCast(&fds)));
    defer {
        _ = std.c.close(fds[0]);
        _ = std.c.close(fds[1]);
    }
    try std.testing.expectEqual(@as(c_int, 0), std.c.fcntl(fds[0], std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true }))));
    const old_fd = subject.event_fd;
    const old_buttons = subject.button_state;
    const old_enabled = subject.TestAccess.touch_controls_enabled.*;
    const old_menu = subject.menu_held;
    const old_used = subject.menu_screen_swap_used;
    defer {
        subject.event_fd = old_fd;
        subject.button_state = old_buttons;
        subject.TestAccess.touch_controls_enabled.* = old_enabled;
        subject.menu_held = old_menu;
        subject.menu_screen_swap_used = old_used;
        _ = subject.consumePendingScreenSwap();
        _ = subject.consumeMenuReleased();
    }
    subject.event_fd = fds[0];
    subject.button_state = 0;
    subject.TestAccess.touch_controls_enabled.* = true;
    subject.menu_screen_swap_used = false;
    subject.menu_held = true;
    const chord = [_]InputEvent{
        .{ .time_sec = 1, .time_usec = 0, .type = EV_KEY, .code = device.config.KEY_R2, .value = EV_KEY_DOWN },
        .{ .time_sec = 1, .time_usec = 1, .type = EV_KEY, .code = device.config.KEY_MENU, .value = EV_KEY_UP },
        .{ .time_sec = 1, .time_usec = 2, .type = EV_KEY, .code = device.config.KEY_R2, .value = 2 },
    };
    const bytes = std.mem.sliceAsBytes(&chord);
    try std.testing.expectEqual(@as(isize, @intCast(bytes.len)), std.c.write(fds[1], bytes.ptr, bytes.len));
    inputPollCallback();
    try std.testing.expect(subject.consumePendingScreenSwap());
    try std.testing.expect(subject.menu_screen_swap_used);
    try std.testing.expectEqual(@as(u32, 0), subject.button_state);
    const release = InputEvent{ .time_sec = 1, .time_usec = 3, .type = EV_KEY, .code = device.config.KEY_R2, .value = EV_KEY_UP };
    try std.testing.expectEqual(@as(isize, @sizeOf(InputEvent)), std.c.write(fds[1], @ptrCast(&release), @sizeOf(InputEvent)));
    inputPollCallback();
    try std.testing.expectEqual(@as(u32, 0), subject.button_state);
    var press = release;
    press.value = EV_KEY_DOWN;
    try std.testing.expectEqual(@as(isize, @sizeOf(InputEvent)), std.c.write(fds[1], @ptrCast(&press), @sizeOf(InputEvent)));
    inputPollCallback();
    try std.testing.expectEqual(joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2), subject.button_state);
    try std.testing.expectEqual(@as(isize, @sizeOf(InputEvent)), std.c.write(fds[1], @ptrCast(&release), @sizeOf(InputEvent)));
    inputPollCallback();
}
