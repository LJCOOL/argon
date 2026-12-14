//! Checks how stick directions fold into the d-pad.

const std = @import("std");
const input = @import("input.zig");
const device = input.TestAccess.device;
const buttons = input.buttons;
const StickNav = input.StickNav;
const Sources = input.StickSources;

const both: Sources = .{ .left = true, .right = true };
const left_only: Sources = .{ .left = true, .right = false };
const keys = device.config.stick_keys.?;
const c = device.config;

fn key(code: u16, value: i32) input.InputEvent {
    return .{ .time_sec = 3, .time_usec = 4, .type = input.EV_KEY, .code = code, .value = value };
}

fn expectKey(code: u16, value: i32, got: ?input.InputEvent) !void {
    try std.testing.expectEqual(key(code, value), got.?);
}

test "each stick direction becomes the d-pad direction" {
    for ([_]@TypeOf(keys.left){ keys.left, keys.right }) |stick| {
        const pairs = [_][2]u16{
            .{ stick.up, c.KEY_UP },
            .{ stick.down, c.KEY_DOWN },
            .{ stick.left, c.KEY_LEFT },
            .{ stick.right, c.KEY_RIGHT },
        };
        for (pairs) |pair| {
            var nav: StickNav = .{};
            try expectKey(pair[1], 1, nav.translate(key(pair[0], 1), both));
            try expectKey(pair[1], 0, nav.translate(key(pair[0], 0), both));
        }
    }
}

test "d-pad and stick together count as one press, released with the last" {
    var nav: StickNav = .{};
    try expectKey(c.KEY_UP, 1, nav.translate(key(c.KEY_UP, 1), both));
    try std.testing.expectEqual(null, nav.translate(key(keys.left.up, 1), both));
    try std.testing.expectEqual(null, nav.translate(key(c.KEY_UP, 0), both));
    try std.testing.expect(nav.isHeld(.up, both));
    try expectKey(c.KEY_UP, 0, nav.translate(key(keys.left.up, 0), both));
    try std.testing.expect(!nav.isHeld(.up, both));
}

test "a disabled stick emits nothing but is remembered" {
    var nav: StickNav = .{};
    try std.testing.expectEqual(null, nav.translate(key(keys.right.down, 1), left_only));
    try std.testing.expect(!nav.isHeld(.down, left_only));
    try std.testing.expect(nav.isHeld(.down, both));
    // It must not hide the d-pad's own press and release.
    try expectKey(c.KEY_DOWN, 1, nav.translate(key(c.KEY_DOWN, 1), left_only));
    try expectKey(c.KEY_DOWN, 0, nav.translate(key(c.KEY_DOWN, 0), left_only));
}

test "repeated downs from one source still pass" {
    var nav: StickNav = .{};
    try expectKey(c.KEY_LEFT, 1, nav.translate(key(c.KEY_LEFT, 1), both));
    try expectKey(c.KEY_LEFT, 1, nav.translate(key(c.KEY_LEFT, 1), both));
    try expectKey(c.KEY_LEFT, 2, nav.translate(key(c.KEY_LEFT, 2), both));
    _ = nav.translate(key(keys.left.left, 1), both);
    try std.testing.expectEqual(null, nav.translate(key(keys.left.left, 2), both));
}

test "other keys and event types pass unchanged" {
    var nav: StickNav = .{};
    try expectKey(c.KEY_A, 1, nav.translate(key(c.KEY_A, 1), both));
    const syn: input.InputEvent = .{ .time_sec = 0, .time_usec = 0, .type = input.EV_SYN, .code = 0, .value = 0 };
    try std.testing.expectEqual(syn, nav.translate(syn, both).?);
}

test "fromBitmap restores held sticks" {
    var bitmap: [input.EVIOCGKEY_BITMAP_BYTES]u8 = @splat(0);
    for ([_]u16{ keys.right.left, c.KEY_UP }) |code| bitmap[code / 8] |= @as(u8, 1) << @intCast(code % 8);
    var nav = StickNav.fromBitmap(bitmap);
    try std.testing.expect(nav.isHeld(.left, both));
    try std.testing.expect(!nav.isHeld(.left, left_only));
    try std.testing.expect(nav.isHeld(.up, left_only));
    try std.testing.expect(!nav.isHeld(.right, both));
    try expectKey(c.KEY_LEFT, 0, nav.translate(key(keys.right.left, 0), both));
}

test "isHeld is false for buttons that are not directions" {
    const nav: StickNav = .{};
    try std.testing.expect(!nav.isHeld(buttons.Button.a, both));
}
