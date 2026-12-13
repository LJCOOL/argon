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
