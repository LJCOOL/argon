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

test "layout names the gamepad and power key" {
    try std.testing.expectEqual(t.Source.player, t.sourceForName(layout, "GO-Super Gamepad").?);
    try std.testing.expectEqual(t.Source.power, t.sourceForName(layout, "rk8xx_pwrkey").?);
    try std.testing.expect(layout.hat_to_dpad);
}

test "hat x -1 then +1 releases left and presses right" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, -1), syn });
    try expectOut(&.{ ev(EV_KEY, 546, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x10, 1), syn });
    try expectOut(&.{ ev(EV_KEY, 546, 0), ev(EV_KEY, 547, 1), syn }, &out);
}

test "hat y 0 releases held up" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ ev(EV_ABS, 0x11, -1), syn });
    try expectOut(&.{ ev(EV_KEY, 544, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 0x11, 0), syn });
    try expectOut(&.{ ev(EV_KEY, 544, 0), syn }, &out);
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
