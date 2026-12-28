//! Folds analog stick directions into d-pad key events, so menus and games see one d-pad.

const std = @import("std");
const device = @import("device");
const input = @import("input.zig");
const buttons = input.buttons;
const InputEvent = input.InputEvent;

/// Selects the sticks that act as the d-pad; the d-pad itself always counts.
pub const Sources = packed struct { left: bool = false, right: bool = false };

const Direction = enum { up, down, left, right };
const Source = enum { dpad, left, right };
const directions = std.enums.values(Direction);
const sources = std.enums.values(Source);

/// Tracks which of the d-pad and sticks hold each direction.
pub const StickNav = struct {
    held: [sources.len][directions.len]bool = @splat(@splat(false)),

    /// Returns the event to act on: d-pad and stick directions as the d-pad's codes, other events
    /// unchanged, and null when another enabled source already holds the direction or `on` excludes the stick.
    pub fn translate(self: *StickNav, ev: InputEvent, on: Sources) ?InputEvent {
        if (device.config.stick_keys == null or ev.type != input.EV_KEY) return ev;
        const source, const direction = find(ev.code) orelse return ev;
        self.held[@intFromEnum(source)][@intFromEnum(direction)] = ev.value != input.EV_KEY_UP;
        if (!enabled(source, on)) return null;
        for (sources) |other| {
            if (other == source or !enabled(other, on)) continue;
            if (!self.held[@intFromEnum(other)][@intFromEnum(direction)]) continue;
            // The first holding source owns kernel repeats.
            if (ev.value == 2 and @intFromEnum(other) > @intFromEnum(source)) continue;
            return null;
        }
        var out = ev;
        out.code = code(.dpad, direction);
        return out;
    }

    /// Reports whether the d-pad or an enabled stick holds a direction button; false for any other button.
    pub fn isHeld(self: *const StickNav, button: buttons.Button, on: Sources) bool {
        const direction: Direction = switch (button) {
            .up => .up,
            .down => .down,
            .left => .left,
            .right => .right,
            else => return false,
        };
        for (sources) |source| {
            if (enabled(source, on) and self.held[@intFromEnum(source)][@intFromEnum(direction)]) return true;
        }
        return false;
    }

    /// Rebuilds the held directions from the merged device's key bitmap.
    pub fn fromBitmap(bitmap: [input.EVIOCGKEY_BITMAP_BYTES]u8) StickNav {
        var nav: StickNav = .{};
        for (sources) |source| {
            if (source != .dpad and device.config.stick_keys == null) continue;
            for (directions) |direction| {
                const c = code(source, direction);
                nav.held[@intFromEnum(source)][@intFromEnum(direction)] = bitmap[c / 8] & (@as(u8, 1) << @intCast(c % 8)) != 0;
            }
        }
        return nav;
    }
};

fn enabled(source: Source, on: Sources) bool {
    return switch (source) {
        .dpad => true,
        .left => on.left,
        .right => on.right,
    };
}

fn find(c: u16) ?struct { Source, Direction } {
    for (sources) |source| {
        for (directions) |direction| if (code(source, direction) == c) return .{ source, direction };
    }
    return null;
}

// Zero codes stand in for a device without sticks; callers never look those up.
const no_stick = std.mem.zeroes(device.StickKeys);
const stick_keys: device.StickKeys = device.config.stick_keys orelse no_stick;

fn code(source: Source, direction: Direction) u16 {
    const stick = switch (source) {
        .dpad => return switch (direction) {
            .up => buttons.keycode(.up),
            .down => buttons.keycode(.down),
            .left => buttons.keycode(.left),
            .right => buttons.keycode(.right),
        },
        .left => stick_keys.left,
        .right => stick_keys.right,
    };
    return switch (direction) {
        .up => stick.up,
        .down => stick.down,
        .left => stick.left,
        .right => stick.right,
    };
}
