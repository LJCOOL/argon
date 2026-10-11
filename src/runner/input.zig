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

/// Returns the current stylus position only while DS pointer movement is active.
pub fn pointerPosition() ?struct { x: u8, y: u8 } {
    if (!stylusMode()) return null;
    return .{ .x = stylus_x, .y = stylus_y };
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
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT) != 0) stylus_x -|= 2;
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT) != 0) stylus_x +|= 2;
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP) != 0) stylus_y -|= 2;
    if (button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN) != 0) stylus_y = @min(stylus_y +| 2, 191);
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
    menu_screen_swap_used = false;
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
    pending_screen_swap = false;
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
var pending_screen_swap: bool = false;

/// Records whether Menu+R2 consumed the current Menu cycle.
pub var menu_screen_swap_used: bool = false;

/// Returns and clears the pending DS screen swap.
pub fn consumePendingScreenSwap() bool {
    const pending = pending_screen_swap;
    pending_screen_swap = false;
    return pending;
}

/// Consumes Menu+R2 events for DS games and queues at most one swap per Menu cycle.
pub fn handleScreenSwapEvent(menu_is_held: bool, code: u16, value: i32) bool {
    if (!touch_controls_enabled or !menu_is_held or code != device.config.KEY_R2) return false;
    if (value == EV_KEY_DOWN and !menu_screen_swap_used) {
        pending_screen_swap = true;
        menu_screen_swap_used = true;
    }
    return true;
}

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
        pending_screen_swap = false;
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
        pending_screen_swap = false;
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
                menu_screen_swap_used = false;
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
                    menu_screen_swap_used = false;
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

        if (handleScreenSwapEvent(menu_held, ev.code, ev.value)) {
            button_state &= ~joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2);
            if (ev.value == EV_KEY_DOWN) suppressed_keys[device.config.KEY_R2] = true;
            continue;
        }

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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const EV_KEY = ModuleTestOwner.EV_KEY;
    /// Provides the original declaration for regression tests.
    pub const EV_KEY_DOWN = ModuleTestOwner.EV_KEY_DOWN;
    /// Provides the original declaration for regression tests.
    pub const EV_KEY_UP = ModuleTestOwner.EV_KEY_UP;
    /// Provides the original declaration for regression tests.
    pub const InputEvent = ModuleTestOwner.InputEvent;
    /// Provides the original declaration for regression tests.
    pub const advanceStylus = ModuleTestOwner.advanceStylus;
    /// Borrows original mutable storage for regression tests.
    pub const any_event_seen = &ModuleTestOwner.any_event_seen;
    /// Provides the original declaration for regression tests.
    pub const dev_screenshot = ModuleTestOwner.dev_screenshot;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const emitFfEdge = ModuleTestOwner.emitFfEdge;
    /// Provides the original declaration for regression tests.
    pub const ffAbortChord = ModuleTestOwner.ffAbortChord;
    /// Provides the original declaration for regression tests.
    pub const ffProbeMenuDown = ModuleTestOwner.ffProbeMenuDown;
    /// Provides the original declaration for regression tests.
    pub const handleDevScreenshotEvent = ModuleTestOwner.handleDevScreenshotEvent;
    /// Borrows original mutable storage for regression tests.
    pub const hold_edge_fired = &ModuleTestOwner.hold_edge_fired;
    /// Provides the original declaration for regression tests.
    pub const isDevScreenshotChord = ModuleTestOwner.isDevScreenshotChord;
    /// Provides the original declaration for regression tests.
    pub const joypadBit = ModuleTestOwner.joypadBit;
    /// Provides the original declaration for regression tests.
    pub const keycodeToJoypadId = ModuleTestOwner.keycodeToJoypadId;
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
    /// Borrows original mutable storage for regression tests.
    pub const menu_down_mono_ns = &ModuleTestOwner.menu_down_mono_ns;
    /// Borrows original mutable storage for regression tests.
    pub const menu_up_pending = &ModuleTestOwner.menu_up_pending;
    /// Borrows original mutable storage for regression tests.
    pub const pending_brightness = &ModuleTestOwner.pending_brightness;
    /// Borrows original mutable storage for regression tests.
    pub const pending_disc_swap = &ModuleTestOwner.pending_disc_swap;
    /// Borrows original mutable storage for regression tests.
    pub const pending_ff_hold = &ModuleTestOwner.pending_ff_hold;
    /// Borrows original mutable storage for regression tests.
    pub const pending_ff_toggle = &ModuleTestOwner.pending_ff_toggle;
    /// Borrows original mutable storage for regression tests.
    pub const pending_settings_open = &ModuleTestOwner.pending_settings_open;
    /// Borrows original mutable storage for regression tests.
    pub const pending_volume = &ModuleTestOwner.pending_volume;
    /// Provides the original declaration for regression tests.
    pub const pointerStateCallback = ModuleTestOwner.pointerStateCallback;
    /// Borrows original mutable storage for regression tests.
    pub const r_chord_release_pending = &ModuleTestOwner.r_chord_release_pending;
    /// Borrows original mutable storage for regression tests.
    pub const r_chord_release_ts_sec = &ModuleTestOwner.r_chord_release_ts_sec;
    /// Borrows original mutable storage for regression tests.
    pub const r_chord_release_ts_usec = &ModuleTestOwner.r_chord_release_ts_usec;
    /// Borrows original mutable storage for regression tests.
    pub const r_held = &ModuleTestOwner.r_held;
    /// Borrows original mutable storage for regression tests.
    pub const stylus_x = &ModuleTestOwner.stylus_x;
    /// Borrows original mutable storage for regression tests.
    pub const stylus_y = &ModuleTestOwner.stylus_y;
    /// Borrows original mutable storage for regression tests.
    pub const touch_controls_enabled = &ModuleTestOwner.touch_controls_enabled;
    /// Provides the original declaration for regression tests.
    pub const vol_brt = ModuleTestOwner.vol_brt;
} else struct {};
