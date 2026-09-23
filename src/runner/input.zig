//! Polls input and exposes libretro state.
const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const libretro = @import("libretro.zig");
const vol_brt = @import("vol_brt");
const dev_screenshot = @import("dev_screenshot");

const InputEvent = extern struct {
    time_sec: isize,
    time_usec: isize,
    type: u16,
    code: u16,
    value: i32,
};

const EV_KEY: u16 = 0x01;
const EV_KEY_DOWN: i32 = 1;
const EV_KEY_UP: i32 = 0;
const TRACKED_KEY_COUNT: usize = 512;

/// Actions produced by the modal Save States menu.
pub const SaveStateMenuEvent = enum { left, right, save, load, delete, close };

/// Open nonblocking Linux input descriptor, or -1 when closed.
pub var event_fd: i32 = -1;

/// Mapped libretro joypad bits.
pub var button_state: u32 = 0;

var stylus_x: u8 = 128;
var stylus_y: u8 = 96;
var touch_controls_enabled: bool = false;
var pending_volume: ?u8 = null;
var pending_brightness: ?u8 = null;
var physical_keys: [TRACKED_KEY_COUNT]bool = [_]bool{false} ** TRACKED_KEY_COUNT;
var suppressed_keys: [TRACKED_KEY_COUNT]bool = [_]bool{false} ** TRACKED_KEY_COUNT;
var save_state_menu_active: bool = false;
var save_state_menu_events: [16]SaveStateMenuEvent = undefined;
var save_state_menu_event_head: usize = 0;
var save_state_menu_event_count: usize = 0;

fn joypadBit(id: c_uint) u32 {
    return @as(u32, 1) << @as(u5, @intCast(id));
}

fn stylusMode() bool {
    return touch_controls_enabled and button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) != 0;
}

const PointerQuery = enum { x, y, pressed };

fn pointerCoordinate(value: u8, max: u8) i16 {
    const scaled = @divTrunc(@as(i32, value) * 0xfffe, @as(i32, max));
    return @intCast(-0x7fff + scaled);
}

fn pointerStateCallback(query: PointerQuery) i16 {
    return switch (query) {
        .x => pointerCoordinate(stylus_x, 255),
        .y => pointerCoordinate(stylus_y, 191),
        .pressed => if (stylusMode() and
            button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2) != 0) 1 else 0,
    };
}

fn advanceStylus() void {
    if (!stylusMode()) return;
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT) != 0) stylus_x -|= 4;
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT) != 0) stylus_x +|= 4;
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP) != 0) stylus_y -|= 4;
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN) != 0) stylus_y +|= 4;
}

fn keycodeToJoypadId(code: u16) ?u5 {
    return switch (code) {
        device.config.KEY_UP => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_UP),
        device.config.KEY_DOWN => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN),
        device.config.KEY_LEFT => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT),
        device.config.KEY_RIGHT => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT),
        device.config.KEY_A => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_A),
        device.config.KEY_B => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_B),
        device.config.KEY_X => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_X),
        device.config.KEY_Y => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_Y),
        device.config.KEY_L => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_L),
        device.config.KEY_R => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R),
        device.config.KEY_L2 => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_L2),
        device.config.KEY_R2 => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R2),
        device.config.KEY_SELECT => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_SELECT),
        device.config.KEY_START => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_START),

        else => null,
    };
}

fn monotonicNs() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}

/// Opens nonblocking input, configures optional touch controls, and resets input state.
pub fn init(touch_controls: bool) !void {
    pending_volume = null;
    pending_brightness = null;
    @memset(&physical_keys, false);
    @memset(&suppressed_keys, false);
    save_state_menu_active = false;
    clearSaveStateMenuEvents();
    touch_controls_enabled = touch_controls;
    const fd_raw = linux.open(
        device.config.input_device,
        .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true },
        0,
    );
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return error.InputOpenFailed;
    event_fd = @intCast(fd_i);

    button_state = 0;
    stylus_x = 128;
    stylus_y = 96;
    menu_held = false;
    menu_down_seen = false;
    menu_down_ts_sec = 0;
    menu_down_ts_usec = 0;
    menu_up_ts_sec = 0;
    menu_up_ts_usec = 0;
    menu_vol_used = false;
    menu_disc_used = false;
    menu_ff_used = false;
    menu_screenshot_used = false;
    menu_save_state_used = false;
    pending_save_state_open = false;
    r_chord_live = false;
    r_held = false;
    hold_edge_fired = false;
    pending_ff_toggle = false;
    pending_ff_hold = false;
    r_chord_release_ts_sec = 0;
    r_chord_release_ts_usec = 0;
    r_chord_release_pending = false;
    menu_down_mono_ns = 0;
    menu_up_pending = false;
    pending_disc_swap = false;
    pending_settings_open = false;
    any_event_seen = false;
}

/// Closes the descriptor when open and leaves event_fd at -1.
pub fn deinit() void {
    pending_volume = null;
    pending_brightness = null;
    save_state_menu_active = false;
    clearSaveStateMenuEvents();
    @memset(&physical_keys, false);
    @memset(&suppressed_keys, false);
    if (event_fd >= 0) {
        _ = linux.close(event_fd);
        event_fd = -1;
    }
}

/// Returns and clears the latest volume change observed by input polling.
pub fn consumePendingVolume() ?u8 {
    const value = pending_volume;
    pending_volume = null;
    return value;
}

/// Returns and clears the latest brightness change observed by input polling.
pub fn consumePendingBrightness() ?u8 {
    const value = pending_brightness;
    pending_brightness = null;
    return value;
}

var any_event_seen: bool = false;

/// Current physical Menu hold state.
pub var menu_held: bool = false;

/// Whether a valid Menu-down event was observed.
pub var menu_down_seen: bool = false;

/// Menu-down event timestamp seconds.
pub var menu_down_ts_sec: isize = 0;
/// Menu-down event timestamp microseconds.
pub var menu_down_ts_usec: isize = 0;

/// Menu-up event timestamp seconds.
pub var menu_up_ts_sec: isize = 0;
/// Menu-up event timestamp microseconds.
pub var menu_up_ts_usec: isize = 0;

/// Whether Menu+volume consumed this Menu cycle.
pub var menu_vol_used: bool = false;

/// Whether Menu+Select consumed this Menu cycle.
pub var menu_disc_used: bool = false;

/// Whether Menu+R consumed this Menu cycle.
pub var menu_ff_used: bool = false;

/// Whether Menu+Y consumed this Menu cycle.
pub var menu_screenshot_used: bool = false;

/// Whether Menu+X consumed this Menu cycle.
pub var menu_save_state_used: bool = false;

/// Whether an R+Menu chord is awaiting completion.
pub var r_chord_live: bool = false;

var r_held: bool = false;

var menu_up_pending: bool = false;

var pending_disc_swap: bool = false;

var pending_settings_open: bool = false;

var pending_save_state_open: bool = false;

var hold_edge_fired: bool = false;

var pending_ff_toggle: bool = false;
var pending_ff_hold: bool = false;

var r_chord_release_ts_sec: isize = 0;
var r_chord_release_ts_usec: isize = 0;

var r_chord_release_pending: bool = false;

var menu_down_mono_ns: i64 = 0;

/// Returns and clears the pending disc-swap edge.
pub fn consumePendingDiscSwap() bool {
    const p = pending_disc_swap;
    pending_disc_swap = false;
    return p;
}

/// Returns and clears the pending sticky fast-forward toggle.
pub fn consumePendingFfToggle() bool {
    const p = pending_ff_toggle;
    pending_ff_toggle = false;
    return p;
}

/// Returns and clears the pending momentary fast-forward edge.
pub fn consumePendingFfHold() bool {
    const p = pending_ff_hold;
    pending_ff_hold = false;
    return p;
}

/// Returns and clears the pending settings-open edge.
pub fn consumePendingSettingsOpen() bool {
    const p = pending_settings_open;
    pending_settings_open = false;
    return p;
}

/// Returns and clears the pending Menu+X Save States menu-open edge.
pub fn consumePendingSaveStateOpen() bool {
    const p = pending_save_state_open;
    pending_save_state_open = false;
    return p;
}

/// Reports whether the Save States menu owns input routing.
pub fn saveStateMenuIsActive() bool {
    return save_state_menu_active;
}

fn clearSaveStateMenuEvents() void {
    save_state_menu_event_head = 0;
    save_state_menu_event_count = 0;
}

/// Activates or deactivates modal routing and suppresses currently held keys across the transition.
pub fn setSaveStateMenuActive(active: bool) void {
    if (save_state_menu_active == active) return;

    clearSaveStateMenuEvents();
    save_state_menu_active = active;
    button_state = 0;

    for (&suppressed_keys, 0..) |*suppressed, index| {
        suppressed.* = physical_keys[index];
    }

    if (active) {
        pending_save_state_open = false;
        pending_disc_swap = false;
        pending_settings_open = false;
        pending_ff_toggle = false;
        pending_ff_hold = false;
        pending_volume = null;
        pending_brightness = null;
        r_chord_live = false;
        r_chord_release_pending = false;
        menu_up_pending = false;
        menu_save_state_used = menu_held or menu_save_state_used;
    } else {
        pending_save_state_open = false;
        pending_disc_swap = false;
        pending_settings_open = false;
        pending_ff_toggle = false;
        pending_ff_hold = false;
        menu_up_pending = false;
    }
}

/// Returns and clears the oldest queued modal menu action.
pub fn consumeSaveStateMenuEvent() ?SaveStateMenuEvent {
    if (save_state_menu_event_count == 0) return null;
    const event = save_state_menu_events[save_state_menu_event_head];
    save_state_menu_event_head = (save_state_menu_event_head + 1) % save_state_menu_events.len;
    save_state_menu_event_count -= 1;
    return event;
}

fn queueSaveStateMenuEvent(event: SaveStateMenuEvent) void {
    if (save_state_menu_event_count == save_state_menu_events.len) return;
    const index = (save_state_menu_event_head + save_state_menu_event_count) % save_state_menu_events.len;
    save_state_menu_events[index] = event;
    save_state_menu_event_count += 1;
}

fn trackPhysicalKey(code: u16, value: i32) void {
    if (@as(usize, code) >= physical_keys.len) return;
    const index: usize = code;
    if (value == EV_KEY_UP) {
        physical_keys[index] = false;
    } else if (value == EV_KEY_DOWN or value == 2) {
        physical_keys[index] = true;
    }
}

fn isSuppressedKey(code: u16, value: i32) bool {
    if (@as(usize, code) >= suppressed_keys.len) return false;
    const index: usize = code;
    if (!suppressed_keys[index]) return false;
    if (value == EV_KEY_UP) suppressed_keys[index] = false;
    return true;
}

fn saveStateMenuEventForKey(code: u16) ?SaveStateMenuEvent {
    return switch (code) {
        device.config.KEY_LEFT => .left,
        device.config.KEY_RIGHT => .right,
        device.config.KEY_Y => .save,
        device.config.KEY_A => .load,
        device.config.KEY_X => .delete,
        device.config.KEY_B => .close,
        else => null,
    };
}

/// Menu-release exit threshold in microseconds.
pub const HOLD_THRESHOLD_US: i64 = 500_000;

/// Fast-forward tap threshold in microseconds.
pub const FF_TAP_THRESHOLD_US: i64 = 250_000;

/// Fast-forward R-release grace window in microseconds.
pub const FF_CHORD_RELEASE_GRACE_US: i64 = 100_000;

/// Returns true only for a short, observed Menu press unused by protected chords.
pub fn menuExitHolds(
    hold_us: i64,
    down_seen: bool,
    vol_chord_used: bool,
    disc_chord_used: bool,
    ff_chord_used: bool,
    screenshot_chord_used: bool,
    save_state_chord_used: bool,
) bool {
    return down_seen and hold_us < HOLD_THRESHOLD_US and !vol_chord_used and !disc_chord_used and !ff_chord_used and !screenshot_chord_used and !save_state_chord_used;
}

/// Fast-forward edge produced by a completed chord.
pub const FfEdgeKind = enum { none, toggle, hold };

/// Returns at most one fast-forward edge when the chord budget is unused.
pub fn ffEdgeForHold(hold_us: i64, budget_spent: bool) FfEdgeKind {
    if (budget_spent) return .none;
    if (ffChordIsTap(hold_us)) return .toggle;
    return .hold;
}

fn emitFfEdge() void {
    const hold_us = (@as(i64, menu_up_ts_sec) - @as(i64, menu_down_ts_sec)) * 1_000_000 +
        (@as(i64, menu_up_ts_usec) - @as(i64, menu_down_ts_usec));
    switch (ffEdgeForHold(hold_us, hold_edge_fired)) {
        .none => {},
        .toggle => pending_ff_toggle = true,
        .hold => {
            hold_edge_fired = true;
            pending_ff_hold = true;
        },
    }
}

fn ffAbortChord() void {
    menu_ff_used = false;
    pending_ff_hold = false;
}

fn ffProbeMenuDown() void {
    if (!r_held) return;
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    button_state &= ~(@as(u32, 1) << r_id);
    menu_ff_used = true;
    r_chord_live = true;
}

/// Returns whether a Menu+R hold duration in microseconds is below the tap threshold.
pub fn ffChordIsTap(menu_hold_us: i64) bool {
    return menu_hold_us < FF_TAP_THRESHOLD_US;
}

/// Returns whether R stayed held or released within the Menu-up grace window.
pub fn ffChordCompletes(r_held_through_release: bool, r_up_to_menu_up_us: i64) bool {
    return r_held_through_release or r_up_to_menu_up_us <= FF_CHORD_RELEASE_GRACE_US;
}

/// Returns and clears the pending Menu-release edge.
pub fn consumeMenuReleased() bool {
    const p = menu_up_pending;
    menu_up_pending = false;
    return p;
}

fn isDevScreenshotChord(menu_is_held: bool, code: u16, value: i32, enabled: bool) bool {
    return enabled and menu_is_held and code == device.config.KEY_Y and value == EV_KEY_DOWN;
}

fn handleDevScreenshotEvent(
    menu_is_held: bool,
    code: u16,
    value: i32,
    enabled: bool,
    used: *bool,
) bool {
    if (!enabled or !menu_is_held or code != device.config.KEY_Y) return false;
    if (isDevScreenshotChord(menu_is_held, code, value, enabled) and !used.*) {
        used.* = true;
        dev_screenshot.request();
    }
    return true;
}

/// Consumes Menu+X without feature gating and queues one menu-open edge per Menu cycle.
pub fn handleSaveStateOpenEvent(
    menu_is_held: bool,
    code: u16,
    value: i32,
    used: *bool,
) bool {
    if (!menu_is_held or code != device.config.KEY_X) return false;
    if (!used.* and value == EV_KEY_DOWN and !pending_save_state_open) pending_save_state_open = true;
    used.* = true;
    return true;
}

/// C callback that drains Linux key events and queues protected actions.
pub fn inputPollCallback() callconv(.c) void {
    if (event_fd < 0) return;

    var ev: InputEvent = undefined;
    while (true) {
        const n_i = std.c.read(event_fd, @ptrCast(&ev), @sizeOf(InputEvent));
        if (n_i < 0) break;
        if (n_i == 0) break;
        if (n_i != @sizeOf(InputEvent)) break;
        if (ev.type != EV_KEY) continue;

        any_event_seen = true;
        trackPhysicalKey(ev.code, ev.value);

        if (!save_state_menu_active and isSuppressedKey(ev.code, ev.value)) {
            if (ev.code == device.config.KEY_MENU and ev.value == EV_KEY_UP) {
                menu_held = false;
                menu_up_pending = false;
                menu_down_seen = false;
                menu_vol_used = false;
                menu_disc_used = false;
                menu_ff_used = false;
                menu_screenshot_used = false;
                menu_save_state_used = false;
            }
            continue;
        }

        if (ev.code == device.config.KEY_MENU) {
            if (save_state_menu_active) {
                if (ev.value == EV_KEY_DOWN) {
                    menu_held = true;
                    menu_save_state_used = true;
                    menu_down_seen = true;
                    menu_down_ts_sec = ev.time_sec;
                    menu_down_ts_usec = ev.time_usec;
                    menu_down_mono_ns = monotonicNs();
                    hold_edge_fired = false;
                } else if (ev.value == EV_KEY_UP) {
                    menu_held = false;
                    menu_up_ts_sec = ev.time_sec;
                    menu_up_ts_usec = ev.time_usec;
                    menu_down_seen = false;
                    menu_vol_used = false;
                    menu_disc_used = false;
                    menu_ff_used = false;
                    menu_screenshot_used = false;
                    menu_save_state_used = false;
                }
                continue;
            }

            if (ev.value == EV_KEY_DOWN) {
                menu_held = true;
                menu_screenshot_used = false;
                menu_down_seen = true;
                menu_down_ts_sec = ev.time_sec;
                menu_down_ts_usec = ev.time_usec;

                menu_down_mono_ns = monotonicNs();
                hold_edge_fired = false;

                ffProbeMenuDown();
            }
            if (ev.value == EV_KEY_UP) {
                menu_held = false;
                menu_up_ts_sec = ev.time_sec;
                menu_up_ts_usec = ev.time_usec;
                menu_up_pending = true;

                if (r_chord_live) {
                    r_chord_live = false;
                    emitFfEdge();
                } else if (r_chord_release_pending) {
                    const delta_us = (@as(i64, ev.time_sec) - @as(i64, r_chord_release_ts_sec)) * 1_000_000 +
                        (@as(i64, ev.time_usec) - @as(i64, r_chord_release_ts_usec));
                    if (ffChordCompletes(false, delta_us)) {
                        emitFfEdge();
                    } else {
                        ffAbortChord();
                    }
                    r_chord_release_pending = false;
                }
            }

            continue;
        }

        if (save_state_menu_active) {
            if (menu_held and ev.code == device.config.KEY_X) menu_save_state_used = true;
            if (!menu_held and ev.value == EV_KEY_DOWN) {
                if (saveStateMenuEventForKey(ev.code)) |event| queueSaveStateMenuEvent(event);
            }
            continue;
        }

        if (handleDevScreenshotEvent(
            menu_held,
            ev.code,
            ev.value,
            dev_screenshot.devModeEnabled(),
            &menu_screenshot_used,
        )) continue;

        if (handleSaveStateOpenEvent(menu_held, ev.code, ev.value, &menu_save_state_used)) continue;

        if (ev.value == EV_KEY_DOWN and ev.code == device.config.KEY_SELECT and menu_held) {
            pending_disc_swap = true;
            menu_disc_used = true;
            const select_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_SELECT);
            button_state &= ~(@as(u32, 1) << select_id);
            continue;
        }

        if (ev.value == EV_KEY_DOWN and ev.code == device.config.KEY_START and menu_held) {
            pending_settings_open = true;
            const start_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_START);
            button_state &= ~(@as(u32, 1) << start_id);
            continue;
        }

        if (ev.value == EV_KEY_DOWN and ev.code == device.config.KEY_R and menu_held) {
            menu_ff_used = true;
            r_chord_live = true;
            r_held = true;
            const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
            button_state &= ~(@as(u32, 1) << r_id);
            r_chord_release_pending = false;
            continue;
        }

        if (ev.code == device.config.KEY_R and r_chord_live) {
            if (ev.value == EV_KEY_UP) {
                r_held = false;
                r_chord_release_ts_sec = ev.time_sec;
                r_chord_release_ts_usec = ev.time_usec;
                r_chord_release_pending = true;
                r_chord_live = false;
            }
            continue;
        }

        if ((ev.value == EV_KEY_DOWN or ev.value == 2) and menu_held and
            (ev.code == device.config.KEY_VOL_UP or ev.code == device.config.KEY_VOL_DOWN))
        {
            menu_vol_used = true;

            const sign: i32 = if (ev.code == device.config.KEY_VOL_UP) 1 else -1;
            switch (vol_brt.adjustBrightness(sign)) {
                .changed => |level| pending_brightness = level,
                else => {},
            }
            continue;
        }

        if ((ev.value == EV_KEY_DOWN or ev.value == 2) and !menu_held and
            (ev.code == device.config.KEY_VOL_UP or ev.code == device.config.KEY_VOL_DOWN))
        {
            const sign: i32 = if (ev.code == device.config.KEY_VOL_UP) 1 else -1;
            switch (vol_brt.adjustVolume(sign)) {
                .changed => |level| pending_volume = level,
                else => {},
            }
        }

        if (ev.value == EV_KEY_DOWN) {
            if (keycodeToJoypadId(ev.code)) |id| {
                if (ev.code == device.config.KEY_R) r_held = true;
                button_state |= (@as(u32, 1) << id);
            }
        } else if (ev.value == EV_KEY_UP) {
            if (keycodeToJoypadId(ev.code)) |id| {
                if (ev.code == device.config.KEY_R) r_held = false;
                button_state &= ~(@as(u32, 1) << id);
            }
        }
    }

    advanceStylus();

    if (r_chord_live and !hold_edge_fired and menu_down_mono_ns != 0 and
        monotonicNs() - menu_down_mono_ns >= FF_TAP_THRESHOLD_US * 1_000)
    {
        hold_edge_fired = true;
        pending_ff_hold = true;
    }
}

/// Returns and clears whether the last poll observed a complete key event.
pub fn consumeAnyEventSeen() bool {
    const seen = any_event_seen;
    any_event_seen = false;
    return seen;
}

/// C callback exposing port-zero joypad and pointer state; unsupported ports, devices, and IDs return zero.
pub fn inputStateCallback(
    port: c_uint,
    dev_type: c_uint,
    index: c_uint,
    id: c_uint,
) callconv(.c) i16 {
    if (port != 0) return 0;

    if (dev_type == libretro.RETRO_DEVICE_JOYPAD) {
        if (id >= 32) return 0;
        if (stylusMode() and (id == libretro.RETRO_DEVICE_ID_JOYPAD_UP or
            id == libretro.RETRO_DEVICE_ID_JOYPAD_DOWN or
            id == libretro.RETRO_DEVICE_ID_JOYPAD_LEFT or
            id == libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT)) return 0;

        return if ((button_state >> @as(u5, @intCast(id))) & 1 != 0) 1 else 0;
    }

    if (dev_type != libretro.RETRO_DEVICE_POINTER or index != 0) return 0;
    return switch (id) {
        libretro.RETRO_DEVICE_ID_POINTER_X => pointerStateCallback(.x),
        libretro.RETRO_DEVICE_ID_POINTER_Y => pointerStateCallback(.y),
        libretro.RETRO_DEVICE_ID_POINTER_PRESSED => pointerStateCallback(.pressed),
        else => 0,
    };
}

test "pointer callback maps the centered stylus" {
    const old_button_state = button_state;
    const old_stylus_x = stylus_x;
    const old_stylus_y = stylus_y;
    defer {
        button_state = old_button_state;
        stylus_x = old_stylus_x;
        stylus_y = old_stylus_y;
    }

    stylus_x = 128;
    stylus_y = 96;
    button_state = 0;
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

    const old_event_fd = event_fd;
    const old_button_state = button_state;
    const old_menu_held = menu_held;
    const old_volume = vol_brt.vol_speaker;
    const old_brightness = vol_brt.br_level;
    const old_usb_audio_card = vol_brt.usb_audio_card;
    defer {
        event_fd = old_event_fd;
        button_state = old_button_state;
        menu_held = old_menu_held;
        vol_brt.vol_speaker = old_volume;
        vol_brt.br_level = old_brightness;
        vol_brt.usb_audio_card = old_usb_audio_card;
    }

    event_fd = pipe_fds[0];
    button_state = 0;
    menu_held = false;
    vol_brt.vol_speaker = 2;
    vol_brt.br_level = 5;
    vol_brt.usb_audio_card = -1;
    pending_volume = null;
    pending_brightness = null;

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

    pending_volume = 70;
    pending_brightness = 80;
    _ = init(false) catch {};
    deinit();
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume());
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness());

    pending_volume = 70;
    pending_brightness = 80;
    deinit();
    try std.testing.expectEqual(@as(?u8, null), consumePendingVolume());
    try std.testing.expectEqual(@as(?u8, null), consumePendingBrightness());
}

test "pointer callback maps stylus endpoints" {
    const old_button_state = button_state;
    const old_stylus_x = stylus_x;
    const old_stylus_y = stylus_y;
    defer {
        button_state = old_button_state;
        stylus_x = old_stylus_x;
        stylus_y = old_stylus_y;
    }

    button_state = 0;
    stylus_x = 0;
    stylus_y = 0;
    try std.testing.expectEqual(@as(i16, -0x7fff), pointerStateCallback(.x));
    try std.testing.expectEqual(@as(i16, -0x7fff), pointerStateCallback(.y));

    stylus_x = 255;
    stylus_y = 191;
    try std.testing.expectEqual(@as(i16, 0x7fff), pointerStateCallback(.x));
    try std.testing.expectEqual(@as(i16, 0x7fff), pointerStateCallback(.y));
}

test "pointer callback rejects unsupported requests" {
    const old_button_state = button_state;
    const old_stylus_x = stylus_x;
    const old_stylus_y = stylus_y;
    defer {
        button_state = old_button_state;
        stylus_x = old_stylus_x;
        stylus_y = old_stylus_y;
    }

    button_state = 0;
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
    const old_button_state = button_state;
    const old_stylus_x = stylus_x;
    const old_stylus_y = stylus_y;
    const old_touch_controls_enabled = touch_controls_enabled;
    defer {
        button_state = old_button_state;
        stylus_x = old_stylus_x;
        stylus_y = old_stylus_y;
        touch_controls_enabled = old_touch_controls_enabled;
    }

    touch_controls_enabled = true;
    button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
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
    const old_button_state = button_state;
    const old_stylus_x = stylus_x;
    const old_stylus_y = stylus_y;
    const old_touch_controls_enabled = touch_controls_enabled;
    defer {
        button_state = old_button_state;
        stylus_x = old_stylus_x;
        stylus_y = old_stylus_y;
        touch_controls_enabled = old_touch_controls_enabled;
    }

    touch_controls_enabled = false;
    button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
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
    const old_button_state = button_state;
    const old_stylus_x = stylus_x;
    const old_stylus_y = stylus_y;
    const old_touch_controls_enabled = touch_controls_enabled;
    defer {
        button_state = old_button_state;
        stylus_x = old_stylus_x;
        stylus_y = old_stylus_y;
        touch_controls_enabled = old_touch_controls_enabled;
    }

    touch_controls_enabled = true;
    stylus_x = 255;
    stylus_y = 0;
    button_state = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT) |
        joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP);
    advanceStylus();
    try std.testing.expectEqual(@as(u8, 255), stylus_x);
    try std.testing.expectEqual(@as(u8, 0), stylus_y);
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
    const old_button_state = button_state;
    defer button_state = old_button_state;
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
    button_state = 0;
    if (!handleDevScreenshotEvent(true, device.config.KEY_Y, EV_KEY_DOWN, false, &disabled_used)) {
        if (keycodeToJoypadId(device.config.KEY_Y)) |id| {
            button_state |= @as(u32, 1) << id;
        }
    }
    try std.testing.expect(button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y) != 0);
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
    menu_down_ts_sec = 1_000_000;
    menu_down_ts_usec = 0;
    menu_up_ts_sec = 1_000_000;
    menu_up_ts_usec = 280_000;
    hold_edge_fired = false;
    pending_ff_toggle = false;
    pending_ff_hold = false;
    emitFfEdge();
    try std.testing.expect(pending_ff_hold);
    try std.testing.expect(hold_edge_fired);
    try std.testing.expect(!pending_ff_toggle);
}

test "emitFfEdge: completed 200ms tap sets toggle flag only" {
    menu_down_ts_sec = 1_000_000;
    menu_down_ts_usec = 0;
    menu_up_ts_sec = 1_000_000;
    menu_up_ts_usec = 200_000;
    hold_edge_fired = false;
    pending_ff_toggle = false;
    pending_ff_hold = false;
    emitFfEdge();
    try std.testing.expect(pending_ff_toggle);
    try std.testing.expect(!pending_ff_hold);
    try std.testing.expect(!hold_edge_fired);
}

test "emitFfEdge: budget spent emits nothing (one edge max)" {
    menu_down_ts_sec = 1_000_000;
    menu_down_ts_usec = 0;
    menu_up_ts_sec = 1_000_000;
    menu_up_ts_usec = 280_000;
    hold_edge_fired = ffEdgeForHold(280_000, false) == .hold;
    pending_ff_toggle = false;
    pending_ff_hold = false;
    emitFfEdge();
    try std.testing.expect(!pending_ff_toggle);
    try std.testing.expect(!pending_ff_hold);
}

test "ffAbortChord: retracts pending hold edge and clears chord-used flag (WR-01)" {
    menu_ff_used = ffChordIsTap(0);
    pending_ff_hold = ffEdgeForHold(300_000, false) == .hold;
    hold_edge_fired = ffEdgeForHold(300_000, false) == .hold;
    ffAbortChord();
    try std.testing.expect(!menu_ff_used);
    try std.testing.expect(!pending_ff_hold);
    try std.testing.expect(hold_edge_fired);
}

test "ffProbeMenuDown: latched R held across presses forms chord with bit clear (WR-02)" {
    button_state = 0;
    r_held = ffChordIsTap(0);
    menu_ff_used = !ffChordIsTap(0);
    r_chord_live = !ffChordIsTap(0);
    ffProbeMenuDown();
    try std.testing.expect(menu_ff_used);
    try std.testing.expect(r_chord_live);
}

test "ffProbeMenuDown: latched R held with bit set forms chord and clears bit (D-04)" {
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    button_state |= (@as(u32, 1) << r_id);
    r_held = ffChordIsTap(0);
    menu_ff_used = !ffChordIsTap(0);
    r_chord_live = !ffChordIsTap(0);
    ffProbeMenuDown();
    try std.testing.expect(menu_ff_used);
    try std.testing.expect(r_chord_live);
    try std.testing.expect(button_state & (@as(u32, 1) << r_id) == 0);
}

test "ffProbeMenuDown: no latch is a no-op" {
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    button_state |= (@as(u32, 1) << r_id);
    r_held = !ffChordIsTap(0);
    menu_ff_used = !ffChordIsTap(0);
    r_chord_live = !ffChordIsTap(0);
    ffProbeMenuDown();
    try std.testing.expect(!menu_ff_used);
    try std.testing.expect(!r_chord_live);
    try std.testing.expect(button_state & (@as(u32, 1) << r_id) != 0);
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

    const old_event_fd = event_fd;
    const old_button_state = button_state;
    const old_menu_held = menu_held;
    const old_menu_down_seen = menu_down_seen;
    const old_menu_down_ts_sec = menu_down_ts_sec;
    const old_menu_down_ts_usec = menu_down_ts_usec;
    const old_menu_up_ts_sec = menu_up_ts_sec;
    const old_menu_up_ts_usec = menu_up_ts_usec;
    const old_menu_vol_used = menu_vol_used;
    const old_menu_disc_used = menu_disc_used;
    const old_menu_ff_used = menu_ff_used;
    const old_r_chord_live = r_chord_live;
    const old_r_held = r_held;
    const old_menu_up_pending = menu_up_pending;
    const old_pending_disc_swap = pending_disc_swap;
    const old_pending_settings_open = pending_settings_open;
    const old_hold_edge_fired = hold_edge_fired;
    const old_pending_ff_toggle = pending_ff_toggle;
    const old_pending_ff_hold = pending_ff_hold;
    const old_r_chord_release_ts_sec = r_chord_release_ts_sec;
    const old_r_chord_release_ts_usec = r_chord_release_ts_usec;
    const old_r_chord_release_pending = r_chord_release_pending;
    const old_menu_down_mono_ns = menu_down_mono_ns;
    const old_any_event_seen = any_event_seen;
    const old_br_level = vol_brt.br_level;
    const old_br_last_change_ns = vol_brt.br_last_change_ns;
    const old_br_pending_write = vol_brt.br_pending_write;
    const old_vol_speaker = vol_brt.vol_speaker;
    const old_vol_headphone = vol_brt.vol_headphone;
    const old_usb_audio_card = vol_brt.usb_audio_card;
    defer {
        event_fd = old_event_fd;
        button_state = old_button_state;
        menu_held = old_menu_held;
        menu_down_seen = old_menu_down_seen;
        menu_down_ts_sec = old_menu_down_ts_sec;
        menu_down_ts_usec = old_menu_down_ts_usec;
        menu_up_ts_sec = old_menu_up_ts_sec;
        menu_up_ts_usec = old_menu_up_ts_usec;
        menu_vol_used = old_menu_vol_used;
        menu_disc_used = old_menu_disc_used;
        menu_ff_used = old_menu_ff_used;
        r_chord_live = old_r_chord_live;
        r_held = old_r_held;
        menu_up_pending = old_menu_up_pending;
        pending_disc_swap = old_pending_disc_swap;
        pending_settings_open = old_pending_settings_open;
        hold_edge_fired = old_hold_edge_fired;
        pending_ff_toggle = old_pending_ff_toggle;
        pending_ff_hold = old_pending_ff_hold;
        r_chord_release_ts_sec = old_r_chord_release_ts_sec;
        r_chord_release_ts_usec = old_r_chord_release_ts_usec;
        r_chord_release_pending = old_r_chord_release_pending;
        menu_down_mono_ns = old_menu_down_mono_ns;
        any_event_seen = old_any_event_seen;
        vol_brt.br_level = old_br_level;
        vol_brt.br_last_change_ns = old_br_last_change_ns;
        vol_brt.br_pending_write = old_br_pending_write;
        vol_brt.vol_speaker = old_vol_speaker;
        vol_brt.vol_headphone = old_vol_headphone;
        vol_brt.usb_audio_card = old_usb_audio_card;
    }

    event_fd = pipe_fds[0];
    button_state = 0;
    menu_held = false;
    menu_down_seen = false;
    menu_vol_used = false;
    menu_disc_used = false;
    menu_ff_used = false;
    r_chord_live = false;
    r_held = false;
    menu_up_pending = false;
    pending_disc_swap = false;
    pending_settings_open = false;
    hold_edge_fired = false;
    pending_ff_toggle = false;
    pending_ff_hold = false;
    r_chord_release_pending = false;
    any_event_seen = false;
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
    try std.testing.expect(menu_vol_used);
    try std.testing.expectEqual(@as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_A)), button_state);
    try std.testing.expect(!menuExitHolds(100_000, menu_down_seen, menu_vol_used, menu_disc_used, menu_ff_used, menu_screenshot_used, menu_save_state_used));

    menu_held = false;
    menu_down_seen = false;
    menu_vol_used = false;
    menu_up_pending = false;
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
    try std.testing.expect(!menu_vol_used);
}
