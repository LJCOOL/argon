const std = @import("std");
const t = @import("linux_input/input_translate.zig");
const merger = @import("linux_input/input_merger.zig");
const layout = @import("xu_mini_m/input_layout.zig").layout;

const EV_SYN = 0;
const EV_KEY = 1;
const EV_ABS = 3;

fn ev(ty: u16, code: u16, value: i32) t.Event {
    return .{ .type = ty, .code = code, .value = value };
}

fn run(tr: *t.Translator, source: t.Source, events: []const t.Event) t.Output {
    var out: t.Output = .{};
    for (events) |e| tr.feed(source, e, &out);
    return out;
}

fn expectOut(expected: []const t.Event, out: *const t.Output) !void {
    try std.testing.expectEqualSlices(t.Event, expected, out.slice());
}

const syn = ev(EV_SYN, 0, 0);

test "layout names the gamepad, volume keys and power key" {
    try std.testing.expectEqual(t.Source.player, t.sourceForName(layout, "GO-Super Gamepad").?);
    try std.testing.expectEqual(t.Source.keyboard, t.sourceForName(layout, "rg351-keys").?);
    try std.testing.expectEqual(t.Source.power, t.sourceForName(layout, "rk8xx_pwrkey").?);
    try std.testing.expect(layout.hat_to_dpad);
    try std.testing.expect(layout.hat_inverted);
}

const uinput = @import("linux_input/uinput.zig");
const xu = @import("xu_mini_m.zig");

test "inverted hat: +32767 is left and up, - is right and down" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, 32767), syn });
    try expectOut(&.{ ev(EV_KEY, 546, 1), syn }, &out);
    // Direct + to - transition releases left before pressing right.
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, -32767), syn });
    try expectOut(&.{ ev(EV_KEY, 546, 0), ev(EV_KEY, 547, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, 0), syn });
    try expectOut(&.{ ev(EV_KEY, 547, 0), syn }, &out);

    out = run(&tr, .player, &.{ ev(EV_ABS, 0x11, 32767), syn });
    try expectOut(&.{ ev(EV_KEY, 544, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x11, -32767), syn });
    try expectOut(&.{ ev(EV_KEY, 544, 0), ev(EV_KEY, 545, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x11, 0), syn });
    try expectOut(&.{ ev(EV_KEY, 545, 0), syn }, &out);
}

test "inverted hat resync reads state signs" {
    var tr: t.Translator = t.Translator.init(layout);
    var out: t.Output = .{};
    tr.resync(.player, .{ .hat_x = 32767, .hat_y = -32767 }, &out);
    try expectOut(&.{ ev(EV_KEY, 545, 1), ev(EV_KEY, 546, 1), syn }, &out);
}

const plain_sources = [_]t.SourceName{.{ .name = "pad", .source = .player }};
const plain_codes = [_]u16{ 544, 545, 546, 547 };
const plain: t.Layout = .{ .sources = &plain_sources, .output_codes = &plain_codes, .hat_to_dpad = true };

test "default hat keeps Linux orientation and treats any magnitude by sign" {
    try std.testing.expect(!plain.hat_inverted);
    var tr: t.Translator = t.Translator.init(plain);
    var out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, -1), syn });
    try expectOut(&.{ ev(EV_KEY, 546, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, 32767), syn });
    try expectOut(&.{ ev(EV_KEY, 546, 0), ev(EV_KEY, 547, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x11, -32767), syn });
    try expectOut(&.{ ev(EV_KEY, 544, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x11, 0), syn });
    try expectOut(&.{ ev(EV_KEY, 544, 0), syn }, &out);
}

test "probe key codes pass through, including menu 704" {
    const codes = [_]u16{ 308, 305, 307, 304, 310, 311, 313, 312, 314, 315, 704 };
    for (codes) |code| {
        var tr: t.Translator = t.Translator.init(layout);
        var out = run(&tr, .player, &.{ ev(EV_KEY, code, 1), syn });
        try expectOut(&.{ ev(EV_KEY, code, 1), syn }, &out);
    }
    const c = xu.config;
    try std.testing.expectEqual(@as(u16, 308), c.KEY_A);
    try std.testing.expectEqual(@as(u16, 305), c.KEY_B);
    try std.testing.expectEqual(@as(u16, 307), c.KEY_X);
    try std.testing.expectEqual(@as(u16, 304), c.KEY_Y);
    try std.testing.expectEqual(@as(u16, 313), c.KEY_L2);
    try std.testing.expectEqual(@as(u16, 312), c.KEY_R2);
    try std.testing.expectEqual(@as(u16, 704), c.KEY_MENU);
}

test "legacy uinput_user_dev matches the kernel layout and setup identity" {
    try std.testing.expectEqual(@as(usize, 1116), @sizeOf(uinput.UserDev));
    try std.testing.expectEqual(@as(usize, 80), @offsetOf(uinput.UserDev, "bustype"));
    try std.testing.expectEqual(@as(usize, 92), @offsetOf(uinput.UserDev, "absmax"));
    const setup = uinput.setupFor("Argon Input");
    const dev = uinput.userDevFor("Argon Input");
    try std.testing.expectEqualSlices(u8, &setup.name, &dev.name);
    try std.testing.expectEqual(setup.bustype, dev.bustype);
    try std.testing.expectEqual(setup.vendor, dev.vendor);
    try std.testing.expectEqual(setup.product, dev.product);
    try std.testing.expectEqual(setup.version, dev.version);
    for (dev.absmax) |v| try std.testing.expectEqual(@as(i32, 0), v);
    for (dev.absflat) |v| try std.testing.expectEqual(@as(i32, 0), v);
}

test "UI_DEV_SETUP fallback only on EINVAL or ENOTTY" {
    const neg = struct {
        fn rc(e: std.os.linux.E) usize {
            return @bitCast(-@as(isize, @intFromEnum(e)));
        }
    };
    try std.testing.expect(uinput.setupUnsupported(neg.rc(.INVAL)));
    try std.testing.expect(uinput.setupUnsupported(neg.rc(.NOTTY)));
    try std.testing.expect(!uinput.setupUnsupported(neg.rc(.PERM)));
}

const no_hat_sources = [_]t.SourceName{.{ .name = "pad", .source = .player }};
const no_hat_codes = [_]u16{ 544, 545, 546, 547 };
const no_hat: t.Layout = .{ .sources = &no_hat_sources, .output_codes = &no_hat_codes, .hat_to_dpad = false };

test "hat ignored when hat_to_dpad false" {
    var tr: t.Translator = t.Translator.init(no_hat);
    var out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, -1), ev(EV_ABS, 0x11, 1), syn });
    try expectOut(&.{}, &out);
    // D-pad keys still pass through as keys.
    out = run(&tr, .player, &.{ ev(EV_KEY, 544, 1), syn });
    try expectOut(&.{ ev(EV_KEY, 544, 1), syn }, &out);
}

test "power source maps KEY_POWER" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ ev(EV_KEY, 116, 1), syn });
    try expectOut(&.{}, &out);
    out = run(&tr, .power, &.{ ev(EV_KEY, 116, 1), syn });
    try expectOut(&.{ ev(EV_KEY, 116, 1), syn }, &out);
}

var lookups: u32 = 0;
var succeed_on: u32 = 0;
var slept_ms: u32 = 0;

fn fakeLookup(name: []const u8, buf: *[32]u8) ?[:0]const u8 {
    _ = name;
    lookups += 1;
    if (succeed_on != 0 and lookups >= succeed_on) return std.fmt.bufPrintZ(buf, "/dev/input/event2", .{}) catch null;
    return null;
}

fn fakeSleep(ms: u32) void {
    slept_ms += ms;
}

test "merger gives up after 2 s" {
    lookups = 0;
    succeed_on = 0;
    slept_ms = 0;
    var buf: [32]u8 = undefined;
    try std.testing.expectError(error.InputUnavailable, merger.awaitSource("GO-Super Gamepad", &buf, fakeLookup, fakeSleep));
    try std.testing.expectEqual(@as(u32, 20), lookups);
    try std.testing.expect(slept_ms <= 2000);
}

test "merger succeeds on 5th lookup" {
    lookups = 0;
    succeed_on = 5;
    slept_ms = 0;
    var buf: [32]u8 = undefined;
    const path = try merger.awaitSource("GO-Super Gamepad", &buf, fakeLookup, fakeSleep);
    try std.testing.expectEqualStrings("/dev/input/event2", path);
    try std.testing.expectEqual(@as(u32, 5), lookups);
    try std.testing.expectEqual(@as(u32, 400), slept_ms);
}

const sticks = @import("linux_input/sticks.zig");
const stick_layout = layout.sticks.?;
const up = stick_layout.keys.left.up;
const down = stick_layout.keys.left.down;
const left = stick_layout.keys.left.left;
const right = stick_layout.keys.left.right;

const full_range: sticks.AxisRange = .{ .min = -32768, .max = 32767 };

fn centredState() t.SourceState {
    return .{ .sticks = @splat(.{ .range = full_range }) };
}

/// Starts a translator that knows the sticks' ranges and has nothing held.
fn centred() t.Translator {
    var tr: t.Translator = t.Translator.init(layout);
    var out: t.Output = .{};
    tr.resync(.player, centredState(), &out);
    std.debug.assert(out.len == 0);
    return tr;
}

/// Reports `axis` at `value`, where positive is right or down whatever the axis's own sign.
fn push(axis: sticks.Axis, value: i32) t.Event {
    return ev(EV_ABS, axis.code, if (axis.invert) -value else value);
}

test "scale centres, inverts and applies the dead zone" {
    const range: sticks.AxisRange = .{ .min = 0, .max = 1023 };
    try std.testing.expectEqual(@as(i16, 0), sticks.scale(.{ .value = 512, .range = range }, false));
    try std.testing.expectEqual(@as(i16, 32767), sticks.scale(.{ .value = 1023, .range = range }, false));
    try std.testing.expectEqual(@as(i16, -32767), sticks.scale(.{ .value = 0, .range = range }, false));
    try std.testing.expectEqual(@as(i16, 32767), sticks.scale(.{ .value = 0, .range = range }, true));
    // 10% of travel sits inside the 12% dead zone; 15% does not.
    try std.testing.expectEqual(@as(i16, 0), sticks.scale(.{ .value = 562, .range = range }, false));
    try std.testing.expect(sticks.scale(.{ .value = 589, .range = range }, false) > 4000);
    try std.testing.expectEqual(@as(i16, 0), sticks.scale(.{ .value = 700 }, false));
    // A value outside the reported range clamps instead of overflowing.
    try std.testing.expectEqual(@as(i16, 32767), sticks.scale(.{ .value = 5000, .range = range }, false));
}

test "left stick presses at half travel and releases below a third" {
    var tr = centred();
    const x = stick_layout.left_x;
    var out = run(&tr, .player, &.{ push(x, 16000), syn });
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ push(x, 17000), syn });
    try expectOut(&.{ ev(EV_KEY, right, 1), syn }, &out);
    out = run(&tr, .player, &.{ push(x, 12000), syn });
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ push(x, 11000), syn });
    try expectOut(&.{ ev(EV_KEY, right, 0), syn }, &out);
}

test "a diagonal holds two directions" {
    var tr = centred();
    const out = run(&tr, .player, &.{ push(stick_layout.left_x, -30000), push(stick_layout.left_y, -30000), syn });
    try expectOut(&.{ ev(EV_KEY, left, 1), ev(EV_KEY, up, 1), syn }, &out);
}

test "crossing sides releases before pressing" {
    var tr = centred();
    _ = run(&tr, .player, &.{ push(stick_layout.left_y, -30000), syn });
    const out = run(&tr, .player, &.{ push(stick_layout.left_y, 30000), syn });
    try expectOut(&.{ ev(EV_KEY, up, 0), ev(EV_KEY, down, 1), syn }, &out);
}

test "right stick no longer presses L2 or R2" {
    var tr = centred();
    const out = run(&tr, .player, &.{ ev(EV_ABS, 2, 32767), ev(EV_ABS, 5, 32767), syn });
    try std.testing.expectEqual(@as(usize, 3), out.len);
    const keys = stick_layout.keys.right;
    for (out.slice()[0..2]) |e| {
        try std.testing.expect(e.code == keys.up or e.code == keys.down or e.code == keys.left or e.code == keys.right);
    }
}

test "resync keeps held L2 and R2" {
    var tr: t.Translator = t.Translator.init(layout);
    var state = centredState();
    state.keys[312 / 8] |= 1 << (312 % 8);
    state.keys[313 / 8] |= 1 << (313 % 8);
    var out: t.Output = .{};
    tr.resync(.player, state, &out);
    try expectOut(&.{ ev(EV_KEY, 313, 1), ev(EV_KEY, 312, 1), syn }, &out);
}

test "resync presses a stick that is already pushed" {
    var tr: t.Translator = t.Translator.init(layout);
    var state = centredState();
    state.sticks[0].value = if (stick_layout.left_x.invert) -32767 else 32767;
    var out: t.Output = .{};
    tr.resync(.player, state, &out);
    try expectOut(&.{ ev(EV_KEY, right, 1), syn }, &out);
}

test "losing the gamepad releases stick directions" {
    var tr = centred();
    _ = run(&tr, .player, &.{ push(stick_layout.left_x, 30000), push(stick_layout.right_y, 30000), syn });
    var out: t.Output = .{};
    tr.resync(.player, .{}, &out);
    try expectOut(&.{ ev(EV_KEY, right, 0), ev(EV_KEY, stick_layout.keys.right.down, 0), syn }, &out);
}

test "sixteen axis events fit one output" {
    var tr = centred();
    _ = run(&tr, .player, &.{ push(stick_layout.left_x, -32767), syn });
    var out: t.Output = .{};
    for (0..16) |i| tr.feed(.player, push(stick_layout.left_x, if (i % 2 == 0) 32767 else -32767), &out);
    tr.feed(.player, syn, &out);
    try std.testing.expectEqual(@as(usize, 33), out.len);
    try std.testing.expectEqual(syn, out.slice()[32]);
}

test "the merged device can emit every stick direction" {
    for ([_]@TypeOf(stick_layout.keys.left){ stick_layout.keys.left, stick_layout.keys.right }) |keys| {
        for ([_]u16{ keys.up, keys.down, keys.left, keys.right }) |code| {
            try std.testing.expect(std.mem.indexOfScalar(u16, layout.output_codes, code) != null);
        }
    }
}

test "right stick reports vertical on ABS_Z and horizontal on ABS_RZ" {
    const keys = stick_layout.keys.right;
    var tr = centred();
    var out = run(&tr, .player, &.{ ev(EV_ABS, 2, 30000), syn });
    try std.testing.expect(out.slice()[0].code == keys.up or out.slice()[0].code == keys.down);
    tr = centred();
    out = run(&tr, .player, &.{ ev(EV_ABS, 5, 30000), syn });
    try std.testing.expect(out.slice()[0].code == keys.left or out.slice()[0].code == keys.right);
}
