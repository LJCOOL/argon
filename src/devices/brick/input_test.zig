const std = @import("std");
const t = @import("../linux_input/input_translate.zig");
const layout = @import("input_layout.zig").layout;

const EV_SYN = 0;
const EV_KEY = 1;
const EV_ABS = 3;

fn ev(ty: u16, code: u16, value: i32) t.Event {
    return .{ .type = ty, .code = code, .value = value };
}

/// Feeds events from one source and returns everything they emit.
fn run(tr: *t.Translator, source: t.Source, events: []const t.Event) t.Output {
    var out: t.Output = .{};
    for (events) |e| tr.feed(source, e, &out);
    return out;
}

fn expectOut(expected: []const t.Event, out: *const t.Output) !void {
    try std.testing.expectEqualSlices(t.Event, expected, out.slice());
}

const syn = ev(EV_SYN, 0, 0);

test "player face button passes through with its report" {
    var tr: t.Translator = t.Translator.init(layout);
    const out = run(&tr, .player, &.{ ev(EV_KEY, 305, 1), syn });
    try expectOut(&.{ ev(1, 305, 1), syn }, &out);
}

test "hat X left then right releases left before pressing right" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ ev(EV_ABS, 16, -1), syn });
    try expectOut(&.{ ev(1, 546, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 16, 1), syn });
    try expectOut(&.{ ev(1, 546, 0), ev(1, 547, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 16, 0), syn });
    try expectOut(&.{ ev(1, 547, 0), syn }, &out);
}

test "hat Y maps to up and down" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ev(EV_ABS, 17, -1)});
    try expectOut(&.{ev(1, 544, 1)}, &out);
    out = run(&tr, .player, &.{ev(EV_ABS, 17, 1)});
    try expectOut(&.{ ev(1, 544, 0), ev(1, 545, 1) }, &out);
}

test "trigger presses at 128 and releases below 64" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ev(EV_ABS, 2, 100)});
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ev(EV_ABS, 2, 128)});
    try expectOut(&.{ev(1, 312, 1)}, &out);
    out = run(&tr, .player, &.{ev(EV_ABS, 2, 90)});
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ev(EV_ABS, 2, 63)});
    try expectOut(&.{ev(1, 312, 0)}, &out);
    out = run(&tr, .player, &.{ev(EV_ABS, 5, 255)});
    try expectOut(&.{ev(1, 313, 1)}, &out);
}

test "face buttons come only from the gamepad and power only from its key" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .keyboard, &.{ev(EV_KEY, 305, 1)});
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ev(EV_KEY, 116, 1)});
    try expectOut(&.{}, &out);
    out = run(&tr, .power, &.{ev(EV_KEY, 116, 1)});
    try expectOut(&.{ev(1, 116, 1)}, &out);
}

test "volume from the keyboard alone presses and releases" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .keyboard, &.{ ev(EV_KEY, 115, 1), syn });
    try expectOut(&.{ ev(1, 115, 1), syn }, &out);
    out = run(&tr, .keyboard, &.{ ev(EV_KEY, 115, 0), syn });
    try expectOut(&.{ ev(1, 115, 0), syn }, &out);
}

test "volume from the gamepad alone presses and releases" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ ev(EV_KEY, 114, 1), syn });
    try expectOut(&.{ ev(1, 114, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_KEY, 114, 0), syn });
    try expectOut(&.{ ev(1, 114, 0), syn }, &out);
}

test "volume mirrored on both devices presses once and releases when both let go" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .keyboard, &.{ ev(EV_KEY, 115, 1), syn });
    try expectOut(&.{ ev(1, 115, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_KEY, 115, 1), syn });
    try expectOut(&.{}, &out);
    out = run(&tr, .keyboard, &.{ ev(EV_KEY, 115, 0), syn });
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ ev(EV_KEY, 115, 0), syn });
    try expectOut(&.{ ev(1, 115, 0), syn }, &out);
}

test "mirrored volume repeats are forwarded once" {
    var tr: t.Translator = t.Translator.init(layout);
    _ = run(&tr, .keyboard, &.{ev(EV_KEY, 115, 1)});
    _ = run(&tr, .player, &.{ev(EV_KEY, 115, 1)});
    var out = run(&tr, .keyboard, &.{ev(EV_KEY, 115, 2)});
    const from_keyboard = out.len;
    out = run(&tr, .player, &.{ev(EV_KEY, 115, 2)});
    try std.testing.expectEqual(@as(usize, 1), from_keyboard + out.len);
}

test "resyncing one device keeps volume the other device holds" {
    var tr: t.Translator = t.Translator.init(layout);
    _ = run(&tr, .keyboard, &.{ ev(EV_KEY, 114, 1), syn });
    var out: t.Output = .{};
    tr.resync(.player, .{}, &out);
    try expectOut(&.{}, &out);
    var held: t.SourceState = .{};
    held.keys[114 / 8] |= @as(u8, 1) << @intCast(114 % 8);
    tr.resync(.player, held, &out);
    try expectOut(&.{}, &out);
    tr.resync(.keyboard, .{}, &out);
    try expectOut(&.{}, &out);
    tr.resync(.player, .{}, &out);
    try expectOut(&.{ ev(1, 114, 0), syn }, &out);
}

test "repeat forwards only while held" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ev(EV_KEY, 305, 2)});
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ ev(EV_KEY, 305, 1), ev(EV_KEY, 305, 2) });
    try expectOut(&.{ ev(1, 305, 1), ev(1, 305, 2) }, &out);
}

test "brightness buttons pass from the gamepad and release after a drop" {
    for ([_]u16{ 317, 318 }) |code| {
        var tr: t.Translator = t.Translator.init(layout);
        var out = run(&tr, .player, &.{ ev(EV_KEY, code, 1), ev(EV_KEY, code, 2), syn });
        try expectOut(&.{ ev(1, code, 1), ev(1, code, 2), syn }, &out);
        _ = run(&tr, .player, &.{ev(EV_SYN, 3, 0)});
        out = .{};
        tr.resync(.player, .{}, &out);
        try expectOut(&.{ ev(1, code, 0), syn }, &out);
    }
}

test "a report with nothing translated emits no SYN" {
    var tr: t.Translator = t.Translator.init(layout);
    const out = run(&tr, .player, &.{syn});
    try expectOut(&.{}, &out);
}

test "dropped source is ignored until resync, which releases keys no longer held" {
    var tr: t.Translator = t.Translator.init(layout);
    var out = run(&tr, .player, &.{ ev(EV_KEY, 305, 1), syn });
    try expectOut(&.{ ev(1, 305, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_SYN, 3, 0), ev(EV_KEY, 305, 0), syn });
    try expectOut(&.{}, &out);
    try std.testing.expect(tr.needsResync(.player));

    out = .{};
    tr.resync(.player, .{}, &out);
    try expectOut(&.{ ev(1, 305, 0), syn }, &out);
    try std.testing.expect(!tr.needsResync(.player));
}

test "initial resync presses held keys, hats and triggers" {
    var tr: t.Translator = t.Translator.init(layout);
    var state: t.SourceState = .{ .hat_y = -1, .z = 255 };
    state.keys[316 / 8] |= @as(u8, 1) << @intCast(316 % 8);
    var out: t.Output = .{};
    tr.resync(.player, state, &out);

    // Expected order follows output_codes.
    var expected: [4]t.Event = undefined;
    var n: usize = 0;
    for (layout.output_codes) |code| {
        if (code == 316 or code == 544 or code == 312) {
            expected[n] = ev(1, code, 1);
            n += 1;
        }
    }
    expected[n] = syn;
    n += 1;
    try expectOut(expected[0..n], &out);
}

test "sourceForName matches the three Brick devices" {
    try std.testing.expectEqual(@as(?t.Source, .player), t.sourceForName(layout, "TRIMUI Player1"));
    try std.testing.expectEqual(@as(?t.Source, .keyboard), t.sourceForName(layout, "sunxi-keyboard"));
    try std.testing.expectEqual(@as(?t.Source, .power), t.sourceForName(layout, "axp2202-pek"));
    try std.testing.expectEqual(@as(?t.Source, null), t.sourceForName(layout, "audiocodec sunxi Audio Jack"));
}

const evdev = @import("../linux_input/evdev.zig");
const uinput = @import("../linux_input/uinput.zig");

test "evdev and uinput requests match the 64-bit kernel ABI" {
    const IOCTL = std.os.linux.IOCTL;
    try std.testing.expectEqual(IOCTL.IOR('E', 0x06, [256]u8), evdev.EVIOCGNAME_256);
    try std.testing.expectEqual(@as(u32, 0x81004506), evdev.EVIOCGNAME_256);
    try std.testing.expectEqual(IOCTL.IOR('E', 0x18, [96]u8), evdev.EVIOCGKEY_96);
    try std.testing.expectEqual(@as(u32, 0x80604518), evdev.EVIOCGKEY_96);
    try std.testing.expectEqual(IOCTL.IOR('E', 0x1b, [8]u8), evdev.EVIOCGSW_8);
    try std.testing.expectEqual(@as(u32, 0x8008451b), evdev.EVIOCGSW_8);
    try std.testing.expectEqual(IOCTL.IOR('E', 0x40 + 16, [24]u8), evdev.eviocgabs(16));
    try std.testing.expectEqual(@as(u32, 0x80184545), evdev.eviocgabs(5));

    try std.testing.expectEqual(IOCTL.IOW('U', 100, c_int), uinput.UI_SET_EVBIT);
    try std.testing.expectEqual(@as(u32, 0x40045564), uinput.UI_SET_EVBIT);
    try std.testing.expectEqual(IOCTL.IOW('U', 101, c_int), uinput.UI_SET_KEYBIT);
    try std.testing.expectEqual(@as(u32, 0x40045565), uinput.UI_SET_KEYBIT);
    try std.testing.expectEqual(IOCTL.IOW('U', 3, uinput.Setup), uinput.UI_DEV_SETUP);
    try std.testing.expectEqual(@as(u32, 0x405c5503), uinput.UI_DEV_SETUP);
    try std.testing.expectEqual(IOCTL.IO('U', 1), uinput.UI_DEV_CREATE);
    try std.testing.expectEqual(@as(u32, 0x5501), uinput.UI_DEV_CREATE);
    try std.testing.expectEqual(IOCTL.IOR('U', 44, [64]u8), uinput.UI_GET_SYSNAME_64);
    try std.testing.expectEqual(@as(u32, 0x8040552c), uinput.UI_GET_SYSNAME_64);
    try std.testing.expectEqual(@as(usize, 92), @sizeOf(uinput.Setup));
}

test "eventNode picks the event entry" {
    try std.testing.expectEqualStrings("event7", uinput.eventNode(&.{ "capabilities", "event7", "name" }).?);
    try std.testing.expectEqual(@as(?[]const u8, null), uinput.eventNode(&.{"name"}));
}
