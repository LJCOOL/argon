const std = @import("std");
const t = @import("brick/input_translate.zig");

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
    var tr: t.Translator = .{};
    const out = run(&tr, .player, &.{ ev(EV_KEY, 305, 1), syn });
    try expectOut(&.{ ev(1, 305, 1), syn }, &out);
}

test "hat X left then right releases left before pressing right" {
    var tr: t.Translator = .{};
    var out = run(&tr, .player, &.{ ev(EV_ABS, 16, -1), syn });
    try expectOut(&.{ ev(1, 546, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 16, 1), syn });
    try expectOut(&.{ ev(1, 546, 0), ev(1, 547, 1), syn }, &out);
    out = run(&tr, .player, &.{ ev(EV_ABS, 16, 0), syn });
    try expectOut(&.{ ev(1, 547, 0), syn }, &out);
}

test "hat Y maps to up and down" {
    var tr: t.Translator = .{};
    var out = run(&tr, .player, &.{ev(EV_ABS, 17, -1)});
    try expectOut(&.{ev(1, 544, 1)}, &out);
    out = run(&tr, .player, &.{ev(EV_ABS, 17, 1)});
    try expectOut(&.{ ev(1, 544, 0), ev(1, 545, 1) }, &out);
}

test "trigger presses at 128 and releases below 64" {
    var tr: t.Translator = .{};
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

test "volume and power come only from their own devices" {
    var tr: t.Translator = .{};
    var out = run(&tr, .player, &.{ev(EV_KEY, 115, 1)});
    try expectOut(&.{}, &out);
    out = run(&tr, .keyboard, &.{ev(EV_KEY, 115, 1)});
    try expectOut(&.{ev(1, 115, 1)}, &out);
    out = run(&tr, .keyboard, &.{ev(EV_KEY, 305, 1)});
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ev(EV_KEY, 116, 1)});
    try expectOut(&.{}, &out);
    out = run(&tr, .power, &.{ev(EV_KEY, 116, 1)});
    try expectOut(&.{ev(1, 116, 1)}, &out);
}

test "repeat forwards only while held" {
    var tr: t.Translator = .{};
    var out = run(&tr, .player, &.{ev(EV_KEY, 305, 2)});
    try expectOut(&.{}, &out);
    out = run(&tr, .player, &.{ ev(EV_KEY, 305, 1), ev(EV_KEY, 305, 2) });
    try expectOut(&.{ ev(1, 305, 1), ev(1, 305, 2) }, &out);
}

test "a report with nothing translated emits no SYN" {
    var tr: t.Translator = .{};
    const out = run(&tr, .player, &.{syn});
    try expectOut(&.{}, &out);
}

test "dropped source is ignored until resync, which releases keys no longer held" {
    var tr: t.Translator = .{};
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
    var tr: t.Translator = .{};
    var state: t.SourceState = .{ .hat_y = -1, .z = 255 };
    state.keys[316 / 8] |= @as(u8, 1) << @intCast(316 % 8);
    var out: t.Output = .{};
    tr.resync(.player, state, &out);

    // Expected order follows output_codes.
    var expected: [4]t.Event = undefined;
    var n: usize = 0;
    for (t.output_codes) |code| {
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
    try std.testing.expectEqual(@as(?t.Source, .player), t.sourceForName("TRIMUI Player1"));
    try std.testing.expectEqual(@as(?t.Source, .keyboard), t.sourceForName("sunxi-keyboard"));
    try std.testing.expectEqual(@as(?t.Source, .power), t.sourceForName("axp2202-pek"));
    try std.testing.expectEqual(@as(?t.Source, null), t.sourceForName("audiocodec sunxi Audio Jack"));
}
