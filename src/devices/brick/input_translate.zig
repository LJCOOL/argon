//! Translates the Brick's gamepad, keyboard and power-key events into one key stream.

const std = @import("std");
const brick = @import("../brick.zig");

const EV_SYN = 0;
const EV_KEY = 1;
const EV_ABS = 3;
const SYN_REPORT = 0;
const SYN_DROPPED = 3;
const ABS_Z = 2;
const ABS_RZ = 5;
const ABS_HAT0X = 16;
const ABS_HAT0Y = 17;

/// Analog trigger value at which an up trigger presses.
const trigger_press = 128;
/// Analog trigger value below which a down trigger releases.
const trigger_release = 64;

/// Names the input devices the merger reads.
pub const Source = enum { player, keyboard, power };

/// Maps an evdev device name to the source it feeds, or null for any other device.
pub fn sourceForName(name: []const u8) ?Source {
    if (std.mem.eql(u8, name, "TRIMUI Player1")) return .player;
    if (std.mem.eql(u8, name, "sunxi-keyboard")) return .keyboard;
    if (std.mem.eql(u8, name, "axp2202-pek")) return .power;
    return null;
}

/// Holds one evdev event without its timestamp.
pub const Event = struct { type: u16, code: u16, value: i32 };

/// Collects the events one call emits.
pub const Output = struct {
    events: [32]Event = undefined,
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
};

const c = brick.config;

/// Lists every key code the merged device emits.
pub const output_codes = [18]u16{
    c.KEY_A,        c.KEY_B,     c.KEY_X,    c.KEY_Y,
    c.KEY_L,        c.KEY_R,     c.KEY_L2,   c.KEY_R2,
    c.KEY_SELECT,   c.KEY_START, c.KEY_MENU, c.KEY_VOL_UP,
    c.KEY_VOL_DOWN, c.KEY_POWER, c.KEY_UP,   c.KEY_DOWN,
    c.KEY_LEFT,     c.KEY_RIGHT,
};

/// Reports whether `source` may deliver `code`. Volume comes from sunxi-keyboard, and
/// trimui_inputd may mirror it on Player1 or take the keyboard for itself, so both count.
fn accepts(source: Source, code: u16) bool {
    if (code == c.KEY_VOL_UP or code == c.KEY_VOL_DOWN) return source != .power;
    if (code == c.KEY_POWER) return source == .power;
    for (output_codes) |o| if (o == code) return source == .player;
    return false;
}

fn bitSet(keys: []const u8, code: u16) bool {
    return keys[code / 8] & (@as(u8, 1) << @intCast(code % 8)) != 0;
}

const KeySet = std.StaticBitSet(key_bitmap_bytes * 8);

/// Keeps the merged key state and turns source events into merged events.
pub const Translator = struct {
    /// Holds each code while any source holds it.
    pressed: KeySet = .initEmpty(),
    held: [3]KeySet = @splat(.initEmpty()),
    dropped: [3]bool = @splat(false),
    pending: [3]bool = @splat(false),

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
                if (!accepts(source, ev.code)) return;
                if (ev.value == 2) {
                    if (self.repeatsFrom(source, ev.code)) self.emit(source, ev.code, 2, out);
                } else {
                    self.setKey(source, ev.code, ev.value != 0, out);
                }
            },
            EV_ABS => {
                if (source != .player) return;
                switch (ev.code) {
                    ABS_HAT0X => self.setHat(source, c.KEY_LEFT, c.KEY_RIGHT, ev.value, out),
                    ABS_HAT0Y => self.setHat(source, c.KEY_UP, c.KEY_DOWN, ev.value, out),
                    ABS_Z => self.setKey(source, c.KEY_L2, self.triggerDown(c.KEY_L2, ev.value), out),
                    ABS_RZ => self.setKey(source, c.KEY_R2, self.triggerDown(c.KEY_R2, ev.value), out),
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
        for (output_codes) |code| {
            if (!accepts(source, code)) continue;
            const want = if (code == c.KEY_UP)
                state.hat_y < 0
            else if (code == c.KEY_DOWN)
                state.hat_y > 0
            else if (code == c.KEY_LEFT)
                state.hat_x < 0
            else if (code == c.KEY_RIGHT)
                state.hat_x > 0
            else if (code == c.KEY_L2)
                self.triggerDown(code, state.z)
            else if (code == c.KEY_R2)
                self.triggerDown(code, state.rz)
            else
                bitSet(&state.keys, code);
            self.setKey(source, code, want, out);
        }
        if (self.pending[s]) {
            out.append(.{ .type = EV_SYN, .code = SYN_REPORT, .value = 0 });
            self.pending[s] = false;
        }
        self.dropped[s] = false;
    }

    fn triggerDown(self: *const Translator, code: u16, value: i32) bool {
        return if (self.pressed.isSet(code)) value >= trigger_release else value >= trigger_press;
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
