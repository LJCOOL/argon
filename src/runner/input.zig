//! Polls input and exposes libretro state.
const std = @import("std");
const clock = @import("clock");
const linux = std.os.linux;
const device = @import("device");
const buttons = @import("input").buttons;
const libretro = @import("libretro");
const vol_brt = @import("vol_brt");
const dev_screenshot = @import("dev_screenshot");
const input_map = @import("input_map");

const input = @import("input");
const InputEvent = input.InputEvent;
const EV_KEY = input.EV_KEY;
const EV_KEY_DOWN = input.EV_KEY_DOWN;
const EV_KEY_UP = input.EV_KEY_UP;
const chord_codes = input.ChordCodes{
    .vol_up = buttons.keycode(.volume_up),
    .vol_down = buttons.keycode(.volume_down),
    .screenshot = buttons.keycode(.y),
    .record = buttons.keycode(.l1),
};
const TRACKED_KEY_COUNT: usize = input.EVIOCGKEY_BITMAP_BYTES * 8;

/// Actions produced by the modal Save States menu.
pub const SaveStateMenuEvent = enum { left, right, save, load, delete, close };

/// Actions produced by the modal Cheats menu.
pub const CheatMenuEvent = enum { up, down, page_up, page_down, toggle, filter, reset_game, close };

/// Runner-owned input state passed by reference; only the runner thread, including libretro callbacks, touches it.
pub const State = struct {
    /// Open nonblocking Linux input descriptor, or -1 when closed.
    event_fd: i32 = -1,
    /// Mapped libretro joypad bits.
    button_state: u32 = 0,
    /// Emulated DS stylus horizontal position.
    stylus_x: u8 = 128,
    /// Emulated DS stylus vertical position.
    stylus_y: u8 = 96,
    /// Whether DS stylus emulation is enabled for this game.
    touch_controls_enabled: bool = false,
    /// Whether L2 layout switching, the A remap, and R2 C buttons are enabled.
    n64_control_layouts_enabled: bool = false,
    /// Whether the D-pad drives the N64 stick and L acts as Z.
    n64_stick_layout: bool = true,
    /// Pending N64 layout-switch edge for the on-screen notice.
    pending_control_layout_change: bool = false,
    /// Latest volume change awaiting consumption.
    pending_volume: ?u8 = null,
    /// Latest brightness change awaiting consumption.
    pending_brightness: ?u8 = null,
    /// Physical key-down state by keycode.
    physical_keys: [TRACKED_KEY_COUNT]bool = [_]bool{false} ** TRACKED_KEY_COUNT,
    /// Keys held across a modal transition whose events are swallowed until release.
    suppressed_keys: [TRACKED_KEY_COUNT]bool = [_]bool{false} ** TRACKED_KEY_COUNT,
    /// Whether the Save States menu owns input routing.
    save_state_menu_active: bool = false,
    /// Whether the settings card owns the sticks.
    settings_open: bool = false,
    /// Whether the core takes stick positions, so neither stick acts as the d-pad in games.
    analog_sticks: bool = false,
    /// Directions the d-pad and sticks hold.
    nav: input.StickNav = .{},
    /// Stick positions from the last poll, centred when unreadable.
    sticks: device.StickPositions = .{},
    /// Stick positions when they last counted as activity.
    active_sticks: device.StickPositions = .{},
    /// Ring buffer of queued modal menu actions.
    save_state_menu_events: [16]SaveStateMenuEvent = [_]SaveStateMenuEvent{.close} ** 16,
    /// Index of the oldest queued modal menu action.
    save_state_menu_event_head: usize = 0,
    /// Number of queued modal menu actions.
    save_state_menu_event_count: usize = 0,
    /// Whether the Cheats menu owns input routing.
    cheat_menu_active: bool = false,
    /// Ring buffer of queued Cheats menu actions.
    cheat_menu_events: [16]CheatMenuEvent = [_]CheatMenuEvent{.close} ** 16,
    /// Index of the oldest queued Cheats menu action.
    cheat_menu_event_head: usize = 0,
    /// Number of queued Cheats menu actions.
    cheat_menu_event_count: usize = 0,
    /// Whether the loaded game has cheats to show.
    cheats_available: bool = false,
    /// Pending Cheats menu-open edge.
    pending_cheats_open: bool = false,
    /// Whether Menu+Back consumed this Menu cycle.
    menu_cheats_used: bool = false,
    /// Face-button convention for modal menu actions.
    button_layout: input_map.ButtonLayout = .nintendo,
    /// Whether the last poll observed a complete key event.
    any_event_seen: bool = false,
    /// Current physical Menu hold state.
    menu_held: bool = false,
    /// Whether a valid Menu-down event was observed.
    menu_down_seen: bool = false,
    /// Menu-down event timestamp seconds.
    menu_down_ts_sec: isize = 0,
    /// Menu-down event timestamp microseconds.
    menu_down_ts_usec: isize = 0,
    /// Menu-up event timestamp seconds.
    menu_up_ts_sec: isize = 0,
    /// Menu-up event timestamp microseconds.
    menu_up_ts_usec: isize = 0,
    /// Whether Menu+volume consumed this Menu cycle.
    menu_vol_used: bool = false,
    /// Whether Menu+Select consumed this Menu cycle.
    menu_disc_used: bool = false,
    /// Whether Menu+R consumed this Menu cycle.
    menu_ff_used: bool = false,
    /// Whether Menu+Y consumed this Menu cycle.
    menu_screenshot_used: bool = false,
    /// Marks a Menu+L1 recording chord in this Menu cycle so release does not exit.
    menu_record_used: bool = false,
    /// Queues one development recording toggle for the runner loop.
    pending_record_toggle: bool = false,
    /// Whether Menu+X consumed this Menu cycle.
    menu_save_state_used: bool = false,
    /// Whether Menu+R2 consumed this Menu cycle.
    menu_screen_swap_used: bool = false,
    /// Whether an R+Menu chord is awaiting completion.
    r_chord_live: bool = false,
    /// Whether R is physically held.
    r_held: bool = false,
    /// Whether a Menu release awaits consumption.
    menu_up_pending: bool = false,
    /// Pending disc-swap edge.
    pending_disc_swap: bool = false,
    /// Pending DS screen-swap edge.
    pending_screen_swap: bool = false,
    /// Pending settings-open edge.
    pending_settings_open: bool = false,
    /// Pending Save States menu-open edge.
    pending_save_state_open: bool = false,
    /// Whether the momentary fast-forward edge fired this Menu cycle.
    hold_edge_fired: bool = false,
    /// Pending sticky fast-forward toggle edge.
    pending_ff_toggle: bool = false,
    /// Pending momentary fast-forward edge.
    pending_ff_hold: bool = false,
    /// R-release timestamp seconds within a Menu chord.
    r_chord_release_ts_sec: isize = 0,
    /// R-release timestamp microseconds within a Menu chord.
    r_chord_release_ts_usec: isize = 0,
    /// Whether an R release awaits the Menu release.
    r_chord_release_pending: bool = false,
    /// Monotonic Menu-down time in nanoseconds.
    menu_down_mono_ns: i64 = 0,
};

/// State targeted by the context-free libretro callbacks; set by bind, touched only on the runner thread.
var bound: ?*State = null;

/// Routes the libretro poll and state callbacks to the given state until unbind.
pub fn bind(state: *State) void {
    bound = state;
}

/// Detaches the libretro callbacks so they become no-ops.
pub fn unbind() void {
    bound = null;
}

fn joypadBit(id: c_uint) u32 {
    return @as(u32, 1) << @as(u5, @intCast(id));
}

fn faceJoypadBit(face: input_map.FaceButton) u32 {
    return joypadBit(switch (face) {
        .a => libretro.RETRO_DEVICE_ID_JOYPAD_A,
        .b => libretro.RETRO_DEVICE_ID_JOYPAD_B,
        .x => libretro.RETRO_DEVICE_ID_JOYPAD_X,
        .y => libretro.RETRO_DEVICE_ID_JOYPAD_Y,
    });
}

fn stylusMode(s: *State) bool {
    return s.touch_controls_enabled and s.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2) != 0;
}

/// Returns the bound state's stylus position only while DS pointer movement is active.
pub fn pointerPosition() ?struct { x: u8, y: u8 } {
    const s = bound orelse return null;
    if (!stylusMode(s)) return null;
    return .{ .x = s.stylus_x, .y = s.stylus_y };
}

const PointerQuery = enum { x, y, pressed };

fn pointerCoordinate(value: u8, max: u8) i16 {
    const scaled = @divTrunc(@as(i32, value) * 0xfffe, @as(i32, max));
    return @intCast(-0x7fff + scaled);
}

fn pointerStateCallback(s: *State, query: PointerQuery) i16 {
    return switch (query) {
        .x => pointerCoordinate(s.stylus_x, 255),
        .y => pointerCoordinate(s.stylus_y, 191),
        .pressed => if (stylusMode(s) and
            s.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2) != 0) 1 else 0,
    };
}

fn advanceStylus(s: *State) void {
    if (!stylusMode(s)) return;
    if (s.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT) != 0) s.stylus_x -|= 2;
    if (s.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT) != 0) s.stylus_x +|= 2;
    if (s.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP) != 0) s.stylus_y -|= 2;
    if (s.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN) != 0) s.stylus_y = @min(s.stylus_y +| 2, 191);
}

fn keycodeToJoypadId(code: u16) ?u5 {
    return switch (buttons.fromKeycode(code)) {
        .up => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_UP),
        .down => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN),
        .left => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT),
        .right => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT),
        .a => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_A),
        .b => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_B),
        .x => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_X),
        .y => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_Y),
        .l1 => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_L),
        .r1 => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R),
        .l2 => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_L2),
        .r2 => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R2),
        .select => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_SELECT),
        .start => @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_START),

        else => null,
    };
}

const monotonicNs = clock.monotonicNsSigned;

/// Per-system optional input mappings selected at launch.
pub const Mode = struct {
    /// Enables the DS L2 stylus mapping.
    touch_controls: bool = false,
    /// Enables the N64 L2 layout switch, A remap, and R2 C buttons.
    n64_control_layouts: bool = false,
    /// Feeds the core stick positions when the device has sticks.
    analog_sticks: bool = false,
};

/// Reports whether the core gets stick positions: the system must ask and the device must have sticks.
pub fn wantsAnalog(system_wants: bool, keys: ?device.StickKeys) bool {
    return system_wants and keys != null;
}

/// Resets state, enables the optional mappings, and opens nonblocking input.
pub fn init(s: *State, mode: Mode) !void {
    s.* = .{
        .touch_controls_enabled = mode.touch_controls,
        .n64_control_layouts_enabled = mode.n64_control_layouts,
        .analog_sticks = wantsAnalog(mode.analog_sticks, device.config.stick_keys),
    };
    const fd_raw = linux.open(
        device.config.input_device,
        .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true },
        0,
    );
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return error.InputOpenFailed;
    s.event_fd = @intCast(fd_i);
}

/// Closes the descriptor when open and leaves event_fd at -1.
pub fn deinit(s: *State) void {
    s.pending_volume = null;
    s.pending_brightness = null;
    s.save_state_menu_active = false;
    device.closeSticks();
    clearSaveStateMenuEvents(s);
    s.cheat_menu_active = false;
    clearCheatMenuEvents(s);
    s.pending_cheats_open = false;
    @memset(&s.physical_keys, false);
    @memset(&s.suppressed_keys, false);
    if (s.event_fd >= 0) {
        _ = linux.close(s.event_fd);
        s.event_fd = -1;
    }
}

/// Returns and clears the latest volume change observed by input polling.
pub fn consumePendingVolume(s: *State) ?u8 {
    const value = s.pending_volume;
    s.pending_volume = null;
    return value;
}

/// Returns and clears the latest brightness change observed by input polling.
pub fn consumePendingBrightness(s: *State) ?u8 {
    const value = s.pending_brightness;
    s.pending_brightness = null;
    return value;
}

/// Returns and clears the pending DS screen swap.
pub fn consumePendingScreenSwap(s: *State) bool {
    const pending = s.pending_screen_swap;
    s.pending_screen_swap = false;
    return pending;
}

/// Consumes Menu+R2 events for DS games and queues at most one swap per Menu cycle.
pub fn handleScreenSwapEvent(s: *State, menu_is_held: bool, code: u16, value: i32) bool {
    if (!s.touch_controls_enabled or !menu_is_held or buttons.fromKeycode(code) != .r2) return false;
    if (value == EV_KEY_DOWN and !s.menu_screen_swap_used) {
        s.pending_screen_swap = true;
        s.menu_screen_swap_used = true;
    }
    return true;
}

/// Consumes N64 L2 events; each press switches layouts and queues the layout notice.
pub fn handleN64LayoutEvent(s: *State, code: u16, value: i32) bool {
    if (!s.n64_control_layouts_enabled or buttons.fromKeycode(code) != .l2) return false;
    if (value == EV_KEY_DOWN) {
        s.n64_stick_layout = !s.n64_stick_layout;
        s.pending_control_layout_change = true;
    }
    return true;
}

/// Returns and clears the pending N64 layout-switch edge.
pub fn consumePendingControlLayoutChange(s: *State) bool {
    const p = s.pending_control_layout_change;
    s.pending_control_layout_change = false;
    return p;
}

const DPAD_BITS = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_UP) |
    joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN) |
    joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT) |
    joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT);

const FACE_BITS = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_A) |
    joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_B) |
    joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_X) |
    joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_Y);

fn n64CMode(s: *State) bool {
    return s.button_state & joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2) != 0;
}

// Holding R2 hands the face buttons to the right-stick C buttons.
fn n64JoypadBits(s: *State) u32 {
    const l = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L);
    const l2 = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L2);
    const a = joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_A);
    var bits = s.button_state & ~(l2 | joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2));
    if (n64CMode(s)) bits &= ~FACE_BITS;
    const a_held = bits & a != 0;
    bits &= ~a;
    if (s.n64_stick_layout) {
        if (bits & l != 0) bits |= l2;
        bits &= ~(DPAD_BITS | l);
        if (a_held) bits |= l;
    } else if (a_held) {
        bits |= l2;
    }
    return bits;
}

fn axis(s: *State, negative: c_uint, positive: c_uint) i16 {
    const neg: i16 = if (s.button_state & joypadBit(negative) != 0) 1 else 0;
    const pos: i16 = if (s.button_state & joypadBit(positive) != 0) 1 else 0;
    return (pos - neg) * 0x7fff;
}

// Core reads right-stick X<0 as C-Right, Y<0 as C-Up.
fn n64Analog(s: *State, index: c_uint, id: c_uint) i16 {
    return switch (index) {
        libretro.RETRO_DEVICE_INDEX_ANALOG_LEFT => if (!s.n64_stick_layout) 0 else switch (id) {
            libretro.RETRO_DEVICE_ID_ANALOG_X => axis(s, libretro.RETRO_DEVICE_ID_JOYPAD_LEFT, libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT),
            libretro.RETRO_DEVICE_ID_ANALOG_Y => axis(s, libretro.RETRO_DEVICE_ID_JOYPAD_UP, libretro.RETRO_DEVICE_ID_JOYPAD_DOWN),
            else => 0,
        },
        libretro.RETRO_DEVICE_INDEX_ANALOG_RIGHT => if (!n64CMode(s)) 0 else switch (id) {
            libretro.RETRO_DEVICE_ID_ANALOG_X => axis(s, libretro.RETRO_DEVICE_ID_JOYPAD_A, libretro.RETRO_DEVICE_ID_JOYPAD_Y),
            libretro.RETRO_DEVICE_ID_ANALOG_Y => axis(s, libretro.RETRO_DEVICE_ID_JOYPAD_X, libretro.RETRO_DEVICE_ID_JOYPAD_B),
            else => 0,
        },
        else => 0,
    };
}

/// Returns and clears the pending disc-swap edge.
pub fn consumePendingDiscSwap(s: *State) bool {
    const p = s.pending_disc_swap;
    s.pending_disc_swap = false;
    return p;
}

/// Returns and clears the pending sticky fast-forward toggle.
pub fn consumePendingFfToggle(s: *State) bool {
    const p = s.pending_ff_toggle;
    s.pending_ff_toggle = false;
    return p;
}

/// Returns and clears the pending momentary fast-forward edge.
pub fn consumePendingFfHold(s: *State) bool {
    const p = s.pending_ff_hold;
    s.pending_ff_hold = false;
    return p;
}

/// Returns and clears the pending settings-open edge.
pub fn consumePendingSettingsOpen(s: *State) bool {
    const p = s.pending_settings_open;
    s.pending_settings_open = false;
    return p;
}

/// Returns and clears the pending Menu+X Save States menu-open edge.
pub fn consumePendingSaveStateOpen(s: *State) bool {
    const p = s.pending_save_state_open;
    s.pending_save_state_open = false;
    return p;
}

/// Reports whether the Save States menu owns input routing.
pub fn saveStateMenuIsActive(s: *State) bool {
    return s.save_state_menu_active;
}

fn clearSaveStateMenuEvents(s: *State) void {
    s.save_state_menu_event_head = 0;
    s.save_state_menu_event_count = 0;
}

fn menuOpen(s: *const State) bool {
    return modalActive(s) or s.settings_open;
}

/// Smallest position change that counts as activity. It exceeds the jump at the edge of the 12% dead
/// zone, so a stick resting there cannot block the idle power-off.
const STICK_ACTIVITY = 4096;

fn pollSticks(s: *State) void {
    if (!s.analog_sticks) return;
    s.sticks = device.readSticks() orelse .{};
    inline for (std.meta.fields(device.StickPositions)) |field| {
        const moved = @as(i32, @field(s.sticks, field.name)) - @field(s.active_sticks, field.name);
        if (@abs(moved) >= STICK_ACTIVITY) {
            s.any_event_seen = true;
            s.active_sticks = s.sticks;
            return;
        }
    }
}

fn stickAnalog(s: *const State, index: c_uint, id: c_uint) i16 {
    if (!s.analog_sticks or menuOpen(s)) return 0;
    const x, const y = switch (index) {
        libretro.RETRO_DEVICE_INDEX_ANALOG_LEFT => .{ s.sticks.left_x, s.sticks.left_y },
        libretro.RETRO_DEVICE_INDEX_ANALOG_RIGHT => .{ s.sticks.right_x, s.sticks.right_y },
        else => return 0,
    };
    return switch (id) {
        libretro.RETRO_DEVICE_ID_ANALOG_X => x,
        libretro.RETRO_DEVICE_ID_ANALOG_Y => y,
        else => 0,
    };
}

// Menus take both sticks; games take the left one unless the core reads its position.
fn enabledSticks(s: *const State) input.StickSources {
    if (menuOpen(s)) return input.menu_sticks;
    return .{ .left = !s.analog_sticks };
}

/// Recomputes the d-pad after the enabled sticks change, so a held stick neither sticks on nor blocks a later press.
fn refreshDirections(s: *State) void {
    if (device.config.stick_keys == null) return;
    const on = enabledSticks(s);
    inline for (.{ buttons.Button.up, buttons.Button.down, buttons.Button.left, buttons.Button.right }) |button| {
        const code = buttons.keycode(button);
        const held = s.nav.isHeld(button, on);
        s.physical_keys[code] = held;
        if (!held) s.suppressed_keys[code] = false;
        const bit = @as(u32, 1) << keycodeToJoypadId(code).?;
        if (held and !s.suppressed_keys[code]) s.button_state |= bit else s.button_state &= ~bit;
    }
}

const EVIOCGKEY = linux.IOCTL.IOR('E', 0x18, [input.EVIOCGKEY_BITMAP_BYTES]u8);

/// Re-reads the held directions after the kernel drops events, so a lost stick release cannot keep the player moving.
fn resyncDirections(s: *State) void {
    if (device.config.stick_keys == null) return;
    var bitmap: [input.EVIOCGKEY_BITMAP_BYTES]u8 = @splat(0);
    if (std.c.ioctl(s.event_fd, @bitCast(@as(u32, EVIOCGKEY)), &bitmap) < 0) bitmap = @splat(0);
    s.nav = input.StickNav.fromBitmap(bitmap);
    refreshDirections(s);
}

/// Gives both sticks to the settings card while it is open and returns them to the game after.
pub fn setSettingsOpen(s: *State, open: bool) void {
    if (s.settings_open == open) return;
    s.settings_open = open;
    refreshDirections(s);
}

/// Activates or deactivates modal routing and suppresses currently held keys across the transition.
pub fn setSaveStateMenuActive(s: *State, active: bool) void {
    if (s.save_state_menu_active == active) return;

    clearSaveStateMenuEvents(s);
    s.save_state_menu_active = active;
    modalTransition(s, active);
}

/// Activates or deactivates Cheats menu routing and suppresses currently held keys across the transition.
pub fn setCheatMenuActive(s: *State, active: bool) void {
    if (s.cheat_menu_active == active) return;

    clearCheatMenuEvents(s);
    s.cheat_menu_active = active;
    modalTransition(s, active);
}

fn modalActive(s: *const State) bool {
    return s.save_state_menu_active or s.cheat_menu_active;
}

fn modalTransition(s: *State, active: bool) void {
    refreshDirections(s);
    s.button_state = 0;

    for (&s.suppressed_keys, 0..) |*suppressed, index| {
        suppressed.* = s.physical_keys[index];
    }

    s.pending_cheats_open = false;
    if (active) {
        s.pending_save_state_open = false;
        s.pending_disc_swap = false;
        s.pending_screen_swap = false;
        s.pending_settings_open = false;
        s.pending_ff_toggle = false;
        s.pending_ff_hold = false;
        s.pending_volume = null;
        s.pending_brightness = null;
        s.r_chord_live = false;
        s.r_chord_release_pending = false;
        s.menu_up_pending = false;
        s.menu_save_state_used = s.menu_held or s.menu_save_state_used;
        s.menu_cheats_used = s.menu_held or s.menu_cheats_used;
    } else {
        s.pending_save_state_open = false;
        s.pending_disc_swap = false;
        s.pending_screen_swap = false;
        s.pending_settings_open = false;
        s.pending_ff_toggle = false;
        s.pending_ff_hold = false;
        s.menu_up_pending = false;
    }
}

/// Returns and clears the oldest queued modal menu action.
pub fn consumeSaveStateMenuEvent(s: *State) ?SaveStateMenuEvent {
    if (s.save_state_menu_event_count == 0) return null;
    const event = s.save_state_menu_events[s.save_state_menu_event_head];
    s.save_state_menu_event_head = (s.save_state_menu_event_head + 1) % s.save_state_menu_events.len;
    s.save_state_menu_event_count -= 1;
    return event;
}

fn queueSaveStateMenuEvent(s: *State, event: SaveStateMenuEvent) void {
    if (s.save_state_menu_event_count == s.save_state_menu_events.len) return;
    const index = (s.save_state_menu_event_head + s.save_state_menu_event_count) % s.save_state_menu_events.len;
    s.save_state_menu_events[index] = event;
    s.save_state_menu_event_count += 1;
}

/// Records whether the loaded game has cheats; the Cheats chord is ignored without them.
pub fn setCheatsAvailable(s: *State, available: bool) void {
    s.cheats_available = available;
    if (!available) s.pending_cheats_open = false;
}

/// Sets the face-button convention used for Menu+Back and Cheats menu actions.
pub fn setButtonLayout(s: *State, layout: input_map.ButtonLayout) void {
    s.button_layout = layout;
}

/// Returns and clears the pending Cheats menu-open edge.
pub fn consumePendingCheatsOpen(s: *State) bool {
    const p = s.pending_cheats_open;
    s.pending_cheats_open = false;
    return p;
}

/// Returns whether the Cheats menu owns input routing.
pub fn cheatMenuIsActive(s: *const State) bool {
    return s.cheat_menu_active;
}

fn clearCheatMenuEvents(s: *State) void {
    s.cheat_menu_event_head = 0;
    s.cheat_menu_event_count = 0;
}

/// Returns and clears the oldest queued Cheats menu action.
pub fn consumeCheatMenuEvent(s: *State) ?CheatMenuEvent {
    if (s.cheat_menu_event_count == 0) return null;
    const event = s.cheat_menu_events[s.cheat_menu_event_head];
    s.cheat_menu_event_head = (s.cheat_menu_event_head + 1) % s.cheat_menu_events.len;
    s.cheat_menu_event_count -= 1;
    return event;
}

fn queueCheatMenuEvent(s: *State, event: CheatMenuEvent) void {
    if (s.cheat_menu_event_count == s.cheat_menu_events.len) return;
    const index = (s.cheat_menu_event_head + s.cheat_menu_event_count) % s.cheat_menu_events.len;
    s.cheat_menu_events[index] = event;
    s.cheat_menu_event_count += 1;
}

fn faceButton(code: u16) ?input_map.FaceButton {
    return switch (buttons.fromKeycode(code)) {
        .a => .a,
        .b => .b,
        .x => .x,
        .y => .y,
        else => null,
    };
}

fn isActionKey(layout: input_map.ButtonLayout, action: input_map.Action, code: u16) bool {
    const face = faceButton(code) orelse return false;
    return face == input_map.buttonForAction(layout, action);
}

fn cheatMenuEventForKey(layout: input_map.ButtonLayout, code: u16) ?CheatMenuEvent {
    switch (buttons.fromKeycode(code)) {
        .up => return .up,
        .down => return .down,
        .l1 => return .page_up,
        .r1 => return .page_down,
        else => {},
    }
    if (isActionKey(layout, .confirm, code)) return .toggle;
    if (isActionKey(layout, .back, code)) return .close;
    if (isActionKey(layout, .auxiliary, code)) return .filter;
    if (isActionKey(layout, .secondary, code)) return .reset_game;
    return null;
}

/// Consumes Menu+Back when cheats are available and queues one Cheats open per Menu cycle.
pub fn handleCheatsOpenEvent(
    s: *State,
    menu_is_held: bool,
    code: u16,
    value: i32,
    used: *bool,
    layout: input_map.ButtonLayout,
) bool {
    if (!s.cheats_available or !menu_is_held or !isActionKey(layout, .back, code)) return false;
    if (!used.* and value == EV_KEY_DOWN) s.pending_cheats_open = true;
    used.* = true;
    return true;
}

/// Reports whether a Menu release after `hold_us` microseconds should exit the game.
pub fn menuCycleExits(s: *const State, hold_us: i64) bool {
    return !modalActive(s) and !s.menu_screen_swap_used and !s.menu_record_used and !s.menu_cheats_used and
        menuExitHolds(hold_us, s.menu_down_seen, s.menu_vol_used, s.menu_disc_used, s.menu_ff_used, s.menu_screenshot_used, s.menu_save_state_used);
}

fn trackPhysicalKey(s: *State, code: u16, value: i32) void {
    if (@as(usize, code) >= s.physical_keys.len) return;
    const index: usize = code;
    if (value == EV_KEY_UP) {
        s.physical_keys[index] = false;
    } else if (value == EV_KEY_DOWN or value == 2) {
        s.physical_keys[index] = true;
    }
}

fn isSuppressedKey(s: *State, code: u16, value: i32) bool {
    if (@as(usize, code) >= s.suppressed_keys.len) return false;
    const index: usize = code;
    if (!s.suppressed_keys[index]) return false;
    if (value == EV_KEY_UP) s.suppressed_keys[index] = false;
    return true;
}

fn saveStateMenuEventForKey(code: u16) ?SaveStateMenuEvent {
    return switch (buttons.fromKeycode(code)) {
        .left => .left,
        .right => .right,
        .y => .save,
        .a => .load,
        .x => .delete,
        .b => .close,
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

fn emitFfEdge(s: *State) void {
    const hold_us = (@as(i64, s.menu_up_ts_sec) - @as(i64, s.menu_down_ts_sec)) * 1_000_000 +
        (@as(i64, s.menu_up_ts_usec) - @as(i64, s.menu_down_ts_usec));
    switch (ffEdgeForHold(hold_us, s.hold_edge_fired)) {
        .none => {},
        .toggle => s.pending_ff_toggle = true,
        .hold => {
            s.hold_edge_fired = true;
            s.pending_ff_hold = true;
        },
    }
}

fn ffAbortChord(s: *State) void {
    s.menu_ff_used = false;
    s.pending_ff_hold = false;
}

fn ffProbeMenuDown(s: *State) void {
    if (!s.r_held) return;
    const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
    s.button_state &= ~(@as(u32, 1) << r_id);
    s.menu_ff_used = true;
    s.r_chord_live = true;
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
pub fn consumeMenuReleased(s: *State) bool {
    const p = s.menu_up_pending;
    s.menu_up_pending = false;
    return p;
}

fn isDevScreenshotChord(menu_is_held: bool, code: u16, value: i32, enabled: bool) bool {
    return enabled and menu_is_held and buttons.fromKeycode(code) == .y and value == EV_KEY_DOWN;
}

fn handleDevScreenshotEvent(
    menu_is_held: bool,
    code: u16,
    value: i32,
    enabled: bool,
    used: *bool,
) bool {
    if (!enabled or !menu_is_held or buttons.fromKeycode(code) != .y) return false;
    if (isDevScreenshotChord(menu_is_held, code, value, enabled) and !used.*) {
        used.* = true;
        dev_screenshot.request();
    }
    return true;
}

/// Consumes Menu+L1 in dev mode: one toggle per Menu cycle, L1 held from the core until released.
fn handleDevRecordEvent(s: *State, code: u16, value: i32, enabled: bool) bool {
    if (!enabled or !s.menu_held or buttons.fromKeycode(code) != .l1) return false;
    if (value == EV_KEY_DOWN and !s.menu_record_used) s.pending_record_toggle = true;
    s.menu_record_used = true;
    s.button_state &= ~joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_L);
    s.suppressed_keys[buttons.keycode(.l1)] = value != EV_KEY_UP;
    return true;
}

/// Returns and clears the pending recording toggle.
pub fn consumePendingRecordToggle(s: *State) bool {
    const p = s.pending_record_toggle;
    s.pending_record_toggle = false;
    return p;
}

/// Consumes Menu+X without feature gating and queues one menu-open edge per Menu cycle.
pub fn handleSaveStateOpenEvent(
    s: *State,
    menu_is_held: bool,
    code: u16,
    value: i32,
    used: *bool,
) bool {
    if (!menu_is_held or buttons.fromKeycode(code) != .x) return false;
    if (!used.* and value == EV_KEY_DOWN and !s.pending_save_state_open) s.pending_save_state_open = true;
    used.* = true;
    return true;
}

/// Steps brightness and queues its on-screen level, except while a card covers the game.
fn stepBrightness(s: *State, sign: i32) void {
    // Set without Menu held, this would swallow the next Menu tap.
    if (s.menu_held) s.menu_vol_used = true;
    const level = switch (vol_brt.adjustBrightness(sign)) {
        .changed => |level| level,
        .unchanged => vol_brt.currentBrightnessPercent(),
        .failed => return,
    };
    if (!menuOpen(s)) s.pending_brightness = level;
}

/// C callback that drains Linux key events and queues protected actions.
pub fn inputPollCallback() callconv(.c) void {
    const s = bound orelse return;
    if (s.event_fd < 0) return;

    var ev: InputEvent = undefined;
    while (true) {
        const n_i = std.c.read(s.event_fd, @ptrCast(&ev), @sizeOf(InputEvent));
        if (n_i < 0) break;
        if (n_i == 0) break;
        if (n_i != @sizeOf(InputEvent)) break;
        if (ev.type == input.EV_SYN and ev.code == input.SYN_DROPPED) resyncDirections(s);
        if (ev.type != EV_KEY) continue;

        s.any_event_seen = true;
        ev = s.nav.translate(ev, enabledSticks(s)) orelse continue;
        trackPhysicalKey(s, ev.code, ev.value);

        if (!modalActive(s) and isSuppressedKey(s, ev.code, ev.value)) {
            if (buttons.fromKeycode(ev.code) == .menu and ev.value == EV_KEY_UP) {
                s.menu_held = false;
                s.menu_up_pending = false;
                s.menu_down_seen = false;
                s.menu_vol_used = false;
                s.menu_disc_used = false;
                s.menu_ff_used = false;
                s.menu_screenshot_used = false;
                s.menu_record_used = false;
                s.menu_save_state_used = false;
                s.menu_cheats_used = false;
                s.menu_screen_swap_used = false;
            }
            continue;
        }

        if (buttons.fromKeycode(ev.code) == .menu) {
            if (modalActive(s)) {
                if (ev.value == EV_KEY_DOWN) {
                    s.menu_held = true;
                    s.menu_save_state_used = true;
                    s.menu_cheats_used = true;
                    s.menu_down_seen = true;
                    s.menu_down_ts_sec = ev.time_sec;
                    s.menu_down_ts_usec = ev.time_usec;
                    s.menu_down_mono_ns = monotonicNs();
                    s.hold_edge_fired = false;
                } else if (ev.value == EV_KEY_UP) {
                    s.menu_held = false;
                    s.menu_up_ts_sec = ev.time_sec;
                    s.menu_up_ts_usec = ev.time_usec;
                    s.menu_down_seen = false;
                    s.menu_vol_used = false;
                    s.menu_disc_used = false;
                    s.menu_ff_used = false;
                    s.menu_screenshot_used = false;
                    s.menu_record_used = false;
                    s.menu_save_state_used = false;
                    s.menu_cheats_used = false;
                    s.menu_screen_swap_used = false;
                }
                continue;
            }

            if (ev.value == EV_KEY_DOWN) {
                s.menu_held = true;
                s.menu_screenshot_used = false;
                s.menu_record_used = false;
                s.menu_down_seen = true;
                s.menu_down_ts_sec = ev.time_sec;
                s.menu_down_ts_usec = ev.time_usec;

                s.menu_down_mono_ns = monotonicNs();
                s.hold_edge_fired = false;

                ffProbeMenuDown(s);
            }
            if (ev.value == EV_KEY_UP) {
                s.menu_held = false;
                s.menu_up_ts_sec = ev.time_sec;
                s.menu_up_ts_usec = ev.time_usec;
                s.menu_up_pending = true;

                if (s.r_chord_live) {
                    s.r_chord_live = false;
                    emitFfEdge(s);
                } else if (s.r_chord_release_pending) {
                    const delta_us = (@as(i64, ev.time_sec) - @as(i64, s.r_chord_release_ts_sec)) * 1_000_000 +
                        (@as(i64, ev.time_usec) - @as(i64, s.r_chord_release_ts_usec));
                    if (ffChordCompletes(false, delta_us)) {
                        emitFfEdge(s);
                    } else {
                        ffAbortChord(s);
                    }
                    s.r_chord_release_pending = false;
                }
            }

            continue;
        }

        if (input.brightnessKeyStep(ev, device.config.KEY_BRIGHTNESS_UP, device.config.KEY_BRIGHTNESS_DOWN)) |step| {
            stepBrightness(s, step);
            continue;
        }

        if (modalActive(s)) {
            if (buttons.fromKeycode(ev.code) == .l1 and isSuppressedKey(s, ev.code, ev.value)) continue;
            if (handleDevRecordEvent(s, ev.code, ev.value, dev_screenshot.devModeEnabled())) continue;
            if (handleDevScreenshotEvent(
                s.menu_held,
                ev.code,
                ev.value,
                dev_screenshot.devModeEnabled(),
                &s.menu_screenshot_used,
            )) continue;
            if (s.menu_held and buttons.fromKeycode(ev.code) == .x) s.menu_save_state_used = true;
            if (s.menu_held and isActionKey(s.button_layout, .back, ev.code)) s.menu_cheats_used = true;
            if (!s.menu_held and ev.value == EV_KEY_DOWN) {
                if (s.cheat_menu_active) {
                    if (cheatMenuEventForKey(s.button_layout, ev.code)) |event| queueCheatMenuEvent(s, event);
                } else if (saveStateMenuEventForKey(ev.code)) |event| queueSaveStateMenuEvent(s, event);
            }
            continue;
        }

        if (handleDevScreenshotEvent(
            s.menu_held,
            ev.code,
            ev.value,
            dev_screenshot.devModeEnabled(),
            &s.menu_screenshot_used,
        )) continue;

        if (handleDevRecordEvent(s, ev.code, ev.value, dev_screenshot.devModeEnabled())) continue;

        if (handleSaveStateOpenEvent(s, s.menu_held, ev.code, ev.value, &s.menu_save_state_used)) continue;

        if (handleCheatsOpenEvent(s, s.menu_held, ev.code, ev.value, &s.menu_cheats_used, s.button_layout)) {
            if (faceButton(ev.code)) |face| s.button_state &= ~faceJoypadBit(face);
            if (ev.value == EV_KEY_DOWN) s.suppressed_keys[ev.code] = true;
            continue;
        }

        if (handleScreenSwapEvent(s, s.menu_held, ev.code, ev.value)) {
            s.button_state &= ~joypadBit(libretro.RETRO_DEVICE_ID_JOYPAD_R2);
            if (ev.value == EV_KEY_DOWN) s.suppressed_keys[buttons.keycode(.r2)] = true;
            continue;
        }

        if (handleN64LayoutEvent(s, ev.code, ev.value)) continue;

        if (ev.value == EV_KEY_DOWN and buttons.fromKeycode(ev.code) == .select and s.menu_held) {
            s.pending_disc_swap = true;
            s.menu_disc_used = true;
            const select_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_SELECT);
            s.button_state &= ~(@as(u32, 1) << select_id);
            continue;
        }

        if (ev.value == EV_KEY_DOWN and buttons.fromKeycode(ev.code) == .start and s.menu_held) {
            s.pending_settings_open = true;
            const start_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_START);
            s.button_state &= ~(@as(u32, 1) << start_id);
            continue;
        }

        if (ev.value == EV_KEY_DOWN and buttons.fromKeycode(ev.code) == .r1 and s.menu_held) {
            s.menu_ff_used = true;
            s.r_chord_live = true;
            s.r_held = true;
            const r_id: u5 = @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_R);
            s.button_state &= ~(@as(u32, 1) << r_id);
            s.r_chord_release_pending = false;
            continue;
        }

        if (buttons.fromKeycode(ev.code) == .r1 and s.r_chord_live) {
            if (ev.value == EV_KEY_UP) {
                s.r_held = false;
                s.r_chord_release_ts_sec = ev.time_sec;
                s.r_chord_release_ts_usec = ev.time_usec;
                s.r_chord_release_pending = true;
                s.r_chord_live = false;
            }
            continue;
        }

        switch (input.classifySystemChord(ev, s.menu_held, chord_codes, false)) {
            .brightness => |sign| {
                stepBrightness(s, sign);
                continue;
            },
            .volume => |sign| switch (vol_brt.adjustVolume(sign)) {
                .changed => |level| s.pending_volume = level,
                .unchanged => s.pending_volume = vol_brt.currentVolumePercent(),
                .failed => {},
            },
            .none, .screenshot, .record => {},
        }

        if (ev.value == EV_KEY_DOWN) {
            if (keycodeToJoypadId(ev.code)) |id| {
                if (buttons.fromKeycode(ev.code) == .r1) s.r_held = true;
                s.button_state |= (@as(u32, 1) << id);
            }
        } else if (ev.value == EV_KEY_UP) {
            if (keycodeToJoypadId(ev.code)) |id| {
                if (buttons.fromKeycode(ev.code) == .r1) s.r_held = false;
                s.button_state &= ~(@as(u32, 1) << id);
            }
        }
    }

    // The runner saves brightness only on game frames, which stop while a card is open.
    if (menuOpen(s)) vol_brt.checkBrightnessPersist();

    pollSticks(s);
    advanceStylus(s);

    if (s.r_chord_live and !s.hold_edge_fired and s.menu_down_mono_ns != 0 and
        monotonicNs() - s.menu_down_mono_ns >= FF_TAP_THRESHOLD_US * 1_000)
    {
        s.hold_edge_fired = true;
        s.pending_ff_hold = true;
    }
}

/// Returns and clears whether the last poll observed a complete key event.
pub fn consumeAnyEventSeen(s: *State) bool {
    const seen = s.any_event_seen;
    s.any_event_seen = false;
    return seen;
}

/// C callback exposing port-zero joypad and pointer state; unsupported ports, devices, and IDs return zero.
pub fn inputStateCallback(
    port: c_uint,
    dev_type: c_uint,
    index: c_uint,
    id: c_uint,
) callconv(.c) i16 {
    const s = bound orelse return 0;
    if (port != 0) return 0;

    if (dev_type == libretro.RETRO_DEVICE_JOYPAD) {
        if (id >= 32) return 0;
        if (s.n64_control_layouts_enabled) return if ((n64JoypadBits(s) >> @as(u5, @intCast(id))) & 1 != 0) 1 else 0;
        if (stylusMode(s) and (id == libretro.RETRO_DEVICE_ID_JOYPAD_UP or
            id == libretro.RETRO_DEVICE_ID_JOYPAD_DOWN or
            id == libretro.RETRO_DEVICE_ID_JOYPAD_LEFT or
            id == libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT)) return 0;

        return if ((s.button_state >> @as(u5, @intCast(id))) & 1 != 0) 1 else 0;
    }

    if (dev_type == libretro.RETRO_DEVICE_ANALOG) {
        return if (s.n64_control_layouts_enabled) n64Analog(s, index, id) else stickAnalog(s, index, id);
    }

    if (dev_type != libretro.RETRO_DEVICE_POINTER or index != 0) return 0;
    return switch (id) {
        libretro.RETRO_DEVICE_ID_POINTER_X => pointerStateCallback(s, .x),
        libretro.RETRO_DEVICE_ID_POINTER_Y => pointerStateCallback(s, .y),
        libretro.RETRO_DEVICE_ID_POINTER_PRESSED => pointerStateCallback(s, .pressed),
        else => 0,
    };
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const trackPhysicalKey = ModuleTestOwner.trackPhysicalKey;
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
    /// Provides the original declaration for regression tests.
    pub const isDevScreenshotChord = ModuleTestOwner.isDevScreenshotChord;
    /// Provides the original declaration for regression tests.
    pub const joypadBit = ModuleTestOwner.joypadBit;
    /// Provides the original declaration for regression tests.
    pub const keycodeToJoypadId = ModuleTestOwner.keycodeToJoypadId;
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
    /// Provides the original declaration for regression tests.
    pub const pointerStateCallback = ModuleTestOwner.pointerStateCallback;
    /// Provides the original declaration for regression tests.
    pub const vol_brt = ModuleTestOwner.vol_brt;
} else struct {};
