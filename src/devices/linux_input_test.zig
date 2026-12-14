const std = @import("std");
const config = @import("config.zig");
const translate = @import("linux_input/input_translate.zig");
const sticks = @import("linux_input/sticks.zig");
const jack = @import("linux_input/jack.zig");
const stick_reader = @import("linux_input/stick_reader.zig");

/// Scripts one input device and counts how it is used.
const Fake = struct {
    var node: []const u8 = "/dev/input/event3";
    var gone = false;
    var fail_open = false;
    var bits: ?[8]u8 = @splat(0);
    var now_ms: i64 = 0;
    var lookups: u32 = 0;
    var opens: u32 = 0;
    var closes: u32 = 0;
    var looked_up: []const u8 = "";
    var opened_buf: [32]u8 = undefined;
    var opened: []const u8 = "";

    fn reset() void {
        node = "/dev/input/event3";
        gone = false;
        fail_open = false;
        bits = @splat(0);
        now_ms = 0;
        lookups = 0;
        opens = 0;
        closes = 0;
        opened = "";
    }

    pub fn findByName(name: []const u8, path_buf: *[32]u8) ?[:0]const u8 {
        lookups += 1;
        looked_up = name;
        if (gone) return null;
        return std.fmt.bufPrintZ(path_buf, "{s}", .{node}) catch unreachable;
    }

    pub fn open(path: [:0]const u8) ?i32 {
        if (fail_open) return null;
        opens += 1;
        @memcpy(opened_buf[0..path.len], path);
        opened = opened_buf[0..path.len];
        return 7;
    }

    pub fn close(_: i32) void {
        closes += 1;
    }

    pub fn switchBits(_: i32) ?[8]u8 {
        return bits;
    }

    /// Reports each axis pushed fully towards its maximum, except code 1, which rests at its minimum.
    pub fn readAxis(_: i32, code: u16) ?sticks.AxisState {
        if (gone) return null;
        return .{ .value = if (code == 1) -100 else 100, .range = .{ .min = -100, .max = 100 } };
    }

    pub fn nowMs() i64 {
        return now_ms;
    }
};

const Normal = jack.Jack(Fake, .{ .name = "normal jack", .inverted = false });
const Inverted = jack.Jack(Fake, .{ .name = "inverted jack", .inverted = true });

const test_keys: config.StickKeys = .{
    .left = .{ .up = 1, .down = 2, .left = 3, .right = 4 },
    .right = .{ .up = 5, .down = 6, .left = 7, .right = 8 },
};
const layout: translate.Layout = .{
    .sources = &.{ .{ .name = "buttons", .source = .keyboard }, .{ .name = "pad", .source = .player } },
    .output_codes = &.{},
    .hat_to_dpad = false,
    .sticks = .{
        .left_x = .{ .code = 0 },
        .left_y = .{ .code = 1 },
        .right_x = .{ .code = 5, .invert = true },
        .right_y = .{ .code = 2 },
        .keys = test_keys,
    },
};

test "jack polarity" {
    try std.testing.expect(Normal.inserted(.{ 0b100, 0, 0, 0, 0, 0, 0, 0 }));
    try std.testing.expect(!Normal.inserted(.{ 0b010, 0, 0, 0, 0, 0, 0, 0 }));
    try std.testing.expect(!Inverted.inserted(.{ 0b100, 0, 0, 0, 0, 0, 0, 0 }));
    try std.testing.expect(Inverted.inserted(@splat(0)));
}

test "a jack that moved is looked up again" {
    Fake.reset();
    try std.testing.expect(Normal.read() != null);
    try std.testing.expectEqualStrings("normal jack", Fake.looked_up);
    Fake.node = "/dev/input/event5";
    Fake.fail_open = true;
    try std.testing.expectEqual(@as(?bool, null), Normal.read());
    Fake.fail_open = false;
    try std.testing.expect(Normal.read() != null);
    try std.testing.expectEqualStrings("/dev/input/event5", Fake.opened);
    try std.testing.expectEqual(@as(u32, 2), Fake.lookups);
    try std.testing.expectEqual(Fake.opens, Fake.closes);
}

test "an unreadable jack switch reports nothing and closes the device" {
    Fake.reset();
    Fake.bits = null;
    try std.testing.expectEqual(@as(?bool, null), Inverted.read());
    try std.testing.expectEqual(@as(u32, 1), Fake.closes);
}

test "stick axes are read in layout order with their own inversion" {
    const Reader = stick_reader.StickReader(Fake, layout);
    Fake.reset();
    const positions = Reader.read().?;
    try std.testing.expectEqualStrings("pad", Fake.looked_up);
    try std.testing.expectEqual(config.StickPositions{ .left_x = 32767, .left_y = -32767, .right_x = -32767, .right_y = 32767 }, positions);
    Reader.close();
    Reader.close();
    try std.testing.expectEqual(@as(u32, 1), Fake.closes);
}

test "a lost gamepad closes once and is looked up once a second" {
    // Another gamepad name gives this reader its own state.
    const Reader = stick_reader.StickReader(Fake, comptime blk: {
        var own = layout;
        own.sources = &.{.{ .name = "lost pad", .source = .player }};
        break :blk own;
    });
    Fake.reset();
    try std.testing.expect(Reader.read() != null);
    Fake.gone = true;
    try std.testing.expectEqual(@as(?config.StickPositions, null), Reader.read());
    try std.testing.expectEqual(@as(u32, 1), Fake.closes);
    Fake.now_ms += 1000;
    _ = Reader.read();
    const after = Fake.lookups;
    Fake.now_ms += 999;
    _ = Reader.read();
    try std.testing.expectEqual(after, Fake.lookups);
    Fake.now_ms += 1;
    _ = Reader.read();
    try std.testing.expectEqual(after + 1, Fake.lookups);
    try std.testing.expectEqual(@as(u32, 1), Fake.closes);
}
