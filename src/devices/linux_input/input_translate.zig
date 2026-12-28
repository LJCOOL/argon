//! Translates gamepad, keyboard and power-key evdev events into one key stream, driven by a comptime `Layout`.

const std = @import("std");
const sticks = @import("sticks.zig");

const EV_SYN = 0;
const EV_KEY = 1;
const EV_ABS = 3;
const SYN_REPORT = 0;
const SYN_DROPPED = 3;
const ABS_Z = 2;
const ABS_RZ = 5;
const ABS_HAT0X = 16;
const ABS_HAT0Y = 17;

// Standard Linux key codes the translator treats specially.
const KEY_VOL_DOWN = 114;
const KEY_VOL_UP = 115;
const KEY_POWER = 116;
const BTN_TL2 = 312;
const BTN_TR2 = 313;
const BTN_DPAD_UP = 544;
const BTN_DPAD_DOWN = 545;
const BTN_DPAD_LEFT = 546;
const BTN_DPAD_RIGHT = 547;

/// Analog trigger value at which an up trigger presses.
const trigger_press = 128;
/// Analog trigger value below which a down trigger releases.
const trigger_release = 64;

/// Names the input devices the merger reads.
pub const Source = enum { player, keyboard, power };

/// Names one evdev device and the source it feeds.
pub const SourceName = struct { name: []const u8, source: Source };

/// Describes a device's input sources and merged key codes as comptime data.
pub const Layout = struct {
    /// Lists the evdev device names to read and the source each feeds.
    sources: []const SourceName,
    /// Lists every key code the merged device emits.
    output_codes: []const u16,
    /// Maps ABS_HAT0X/ABS_HAT0Y to the d-pad keys; when false, hat axes are ignored.
    hat_to_dpad: bool,
    /// Reads hat axes with up and left positive, as some joypad drivers report them.
    hat_inverted: bool = false,
    /// Names the analog sticks; when set, ABS_Z and ABS_RZ are stick axes, not triggers.
    sticks: ?sticks.Layout = null,
};

/// Maps an evdev device name to the source `layout` feeds from it, or null for any other device.
pub fn sourceForName(layout: Layout, name: []const u8) ?Source {
    for (layout.sources) |s| if (std.mem.eql(u8, s.name, name)) return s.source;
    return null;
}

/// Holds one evdev event without its timestamp.
pub const Event = struct { type: u16, code: u16, value: i32 };

/// Collects the events one call emits. Holds a full 16-event read in which every event flips a stick.
pub const Output = struct {
    /// Bounds the events one call emits.
    pub const max_events = 64;

    events: [max_events]Event = undefined,
    len: usize = 0,

    /// Returns the emitted events.
    pub fn slice(self: *const Output) []const Event {
        return self.events[0..self.len];
    }

    fn append(self: *Output, e: Event) void {
        if (self.len == self.events.len) return;
        self.events[self.len] = e;
        self.len += 1;
    }
};

/// Sizes an `EVIOCGKEY` bitmap (`KEY_MAX` 0x2ff).
pub const key_bitmap_bytes = 96;

/// Holds a source's current kernel state, read after it opens or drops events.
pub const SourceState = struct {
    keys: [key_bitmap_bytes]u8 = @splat(0),
    hat_x: i32 = 0,
    hat_y: i32 = 0,
    z: i32 = 0,
    rz: i32 = 0,
    /// Holds the stick axes in `sticks.Layout.axes` order.
    sticks: [4]sticks.AxisState = @splat(.{}),
};

/// Reports whether `source` may deliver `code`. Volume comes from sunxi-keyboard, and
/// trimui_inputd may mirror it on Player1 or take the keyboard for itself, so both count.
fn accepts(layout: *const Layout, source: Source, code: u16) bool {
    if (code == KEY_VOL_UP or code == KEY_VOL_DOWN) return source != .power;
    if (code == KEY_POWER) return source == .power;
    for (layout.output_codes) |o| if (o == code) return source == .player;
    return false;
}

fn bitSet(keys: []const u8, code: u16) bool {
    return keys[code / 8] & (@as(u8, 1) << @intCast(code % 8)) != 0;
}

const KeySet = std.StaticBitSet(key_bitmap_bytes * 8);

/// Keeps the merged key state and turns source events into merged events.
pub const Translator = struct {
    layout: *const Layout,
    /// Holds each code while any source holds it.
    pressed: KeySet = .initEmpty(),
    held: [3]KeySet = @splat(.initEmpty()),
    dropped: [3]bool = @splat(false),
    pending: [3]bool = @splat(false),
    /// Keeps each stick axis's range from the last resync.
    stick_ranges: [4]sticks.AxisRange = @splat(.{}),

    /// Starts with nothing held for `layout`.
    pub fn init(comptime layout: Layout) Translator {
        return .{ .layout = &layout };
    }

    /// Translates one event from `source`, appending what it emits to `out`.
    pub fn feed(self: *Translator, source: Source, ev: Event, out: *Output) void {
        const s = @intFromEnum(source);
        if (self.dropped[s]) return;
        switch (ev.type) {
            EV_SYN => switch (ev.code) {
                SYN_REPORT => if (self.pending[s]) {
                    out.append(.{ .type = EV_SYN, .code = SYN_REPORT, .value = 0 });
                    self.pending[s] = false;
                },
                SYN_DROPPED => self.dropped[s] = true,
                else => {},
            },
            EV_KEY => {
                if (!accepts(self.layout, source, ev.code)) return;
                if (ev.value == 2) {
                    if (self.repeatsFrom(source, ev.code)) self.emit(source, ev.code, 2, out);
                } else {
                    self.setKey(source, ev.code, ev.value != 0, out);
                }
            },
            EV_ABS => {
                if (source != .player) return;
                if (self.layout.sticks) |layout| {
                    for (layout.axes(), 0..) |axis, i| {
                        if (axis.code == ev.code) return self.setStick(source, i, ev.value, out);
                    }
                }
                switch (ev.code) {
                    ABS_HAT0X => if (self.layout.hat_to_dpad) self.setHat(source, BTN_DPAD_LEFT, BTN_DPAD_RIGHT, self.hatSign(ev.value), out),
                    ABS_HAT0Y => if (self.layout.hat_to_dpad) self.setHat(source, BTN_DPAD_UP, BTN_DPAD_DOWN, self.hatSign(ev.value), out),
                    ABS_Z => if (self.layout.sticks == null) self.setKey(source, BTN_TL2, self.triggerDown(BTN_TL2, ev.value), out),
                    ABS_RZ => if (self.layout.sticks == null) self.setKey(source, BTN_TR2, self.triggerDown(BTN_TR2, ev.value), out),
                    else => {},
                }
            },
            else => {},
        }
    }

    /// Reports whether `source` dropped events and waits for `resync`.
    pub fn needsResync(self: *const Translator, source: Source) bool {
        return self.dropped[@intFromEnum(source)];
    }

    /// Makes `source`'s held state of the codes it delivers equal `state`, and clears its dropped mark.
    pub fn resync(self: *Translator, source: Source, state: SourceState, out: *Output) void {
        const s = @intFromEnum(source);
        const triggers = self.layout.sticks == null;
        const hat_x = self.hatSign(state.hat_x);
        const hat_y = self.hatSign(state.hat_y);
        for (self.layout.output_codes) |code| {
            if (!accepts(self.layout, source, code)) continue;
            if (self.isStickCode(code)) continue;
            const hat = self.layout.hat_to_dpad;
            const want = if (hat and code == BTN_DPAD_UP)
                hat_y < 0
            else if (hat and code == BTN_DPAD_DOWN)
                hat_y > 0
            else if (hat and code == BTN_DPAD_LEFT)
                hat_x < 0
            else if (hat and code == BTN_DPAD_RIGHT)
                hat_x > 0
            else if (triggers and code == BTN_TL2)
                self.triggerDown(code, state.z)
            else if (triggers and code == BTN_TR2)
                self.triggerDown(code, state.rz)
            else
                bitSet(&state.keys, code);
            self.setKey(source, code, want, out);
        }
        if (source == .player and self.layout.sticks != null) {
            for (state.sticks, 0..) |axis, i| {
                self.stick_ranges[i] = axis.range;
                self.setStick(source, i, axis.value, out);
            }
        }
        if (self.pending[s]) {
            out.append(.{ .type = EV_SYN, .code = SYN_REPORT, .value = 0 });
            self.pending[s] = false;
        }
        self.dropped[s] = false;
    }

    // Reduces a hat value to -1, 0 or +1 in Linux orientation (up and left negative).
    fn hatSign(self: *const Translator, value: i32) i32 {
        const sign: i32 = std.math.sign(value);
        return if (self.layout.hat_inverted) -sign else sign;
    }

    fn triggerDown(self: *const Translator, code: u16, value: i32) bool {
        return if (self.pressed.isSet(code)) value >= trigger_release else value >= trigger_press;
    }

    fn isStickCode(self: *const Translator, code: u16) bool {
        const layout = self.layout.sticks orelse return false;
        for (0..4) |i| {
            const keys = layout.directionKeys(i);
            if (code == keys.neg or code == keys.pos) return true;
        }
        return false;
    }

    // Moves stick axis `index` to a raw value, pressing and releasing its two directions.
    fn setStick(self: *Translator, source: Source, index: usize, value: i32, out: *Output) void {
        const layout = self.layout.sticks.?;
        const keys = layout.directionKeys(index);
        const position = sticks.scale(.{ .value = value, .range = self.stick_ranges[index] }, layout.axes()[index].invert);
        const previous: i2 = if (self.pressed.isSet(keys.neg)) -1 else @intFromBool(self.pressed.isSet(keys.pos));
        self.setHat(source, keys.neg, keys.pos, sticks.direction(position, previous), out);
    }

    fn setHat(self: *Translator, source: Source, neg: u16, pos: u16, value: i32, out: *Output) void {
        // Release the old direction before pressing the new one.
        if (value >= 0) self.setKey(source, neg, false, out);
        if (value <= 0) self.setKey(source, pos, false, out);
        if (value < 0) self.setKey(source, neg, true, out);
        if (value > 0) self.setKey(source, pos, true, out);
    }

    // Only the first source holding a mirrored key forwards its repeats.
    fn repeatsFrom(self: *const Translator, source: Source, code: u16) bool {
        for (self.held, 0..) |held, s| {
            if (held.isSet(code)) return s == @intFromEnum(source);
        }
        return false;
    }

    fn setKey(self: *Translator, source: Source, code: u16, down: bool, out: *Output) void {
        self.held[@intFromEnum(source)].setValue(code, down);
        var any = false;
        for (self.held) |held| any = any or held.isSet(code);
        if (self.pressed.isSet(code) == any) return;
        self.pressed.setValue(code, any);
        self.emit(source, code, @intFromBool(any), out);
    }

    fn emit(self: *Translator, source: Source, code: u16, value: i32, out: *Output) void {
        out.append(.{ .type = EV_KEY, .code = code, .value = value });
        self.pending[@intFromEnum(source)] = true;
    }
};
