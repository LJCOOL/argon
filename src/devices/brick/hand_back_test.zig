//! Exercises the power daemon's request for the Brick launcher's screen.

const std = @import("std");
const hand_back = @import("hand_back.zig");
const HandBack = @import("../hand_back.zig").HandBack;

/// Stands in for fb0 and the launcher process.
const Fake = struct {
    open_ok: bool = true,
    signal_ok: bool = true,
    yoffset: u32 = 0,
    /// Is when the launcher moves fb0 back to its first page; null never answers.
    returns_after_ms: ?u32 = null,
    signals: u32 = 0,
    slept_ms: u32 = 0,
    open_count: i32 = 0,

    pub fn open(self: *Fake) bool {
        if (self.open_ok) self.open_count += 1;
        return self.open_ok;
    }
    pub fn close(self: *Fake) void {
        self.open_count -= 1;
    }
    pub fn page(self: *Fake) ?hand_back.Page {
        const back = if (self.returns_after_ms) |ms| self.signals > 0 and self.slept_ms >= ms else false;
        return .{ .yoffset = if (back) 0 else self.yoffset, .yres = 768 };
    }
    pub fn signalOwner(self: *Fake) bool {
        self.signals += 1;
        return self.signal_ok;
    }
    pub fn sleepMs(self: *Fake, ms: u32) void {
        self.slept_ms += ms;
    }
    pub fn logLayers(_: *Fake, _: []const u8, _: @import("../hand_back.zig").LogFn) void {}
};

fn quiet(_: []const u8) void {}

test "a launcher on its own two pages is left alone" {
    for ([_]u32{ 0, 768 }) |yoffset| {
        var ops = Fake{ .yoffset = yoffset };
        try std.testing.expectEqual(HandBack.not_needed, hand_back.takeWith(&ops, quiet));
        try std.testing.expectEqual(@as(u32, 0), ops.signals);
        try std.testing.expectEqual(@as(i32, 0), ops.open_count);
    }
}

test "the launcher returns its frame" {
    var ops = Fake{ .yoffset = 2 * 768, .returns_after_ms = 15 };
    try std.testing.expectEqual(HandBack.frame_returned, hand_back.takeWith(&ops, quiet));
    try std.testing.expectEqual(@as(u32, 1), ops.signals);
    try std.testing.expectEqual(@as(u32, 15), ops.slept_ms);
    try std.testing.expectEqual(@as(i32, 0), ops.open_count);
}

test "a hung launcher is given 250 ms" {
    var ops = Fake{ .yoffset = 2 * 768 };
    try std.testing.expectEqual(HandBack.no_answer, hand_back.takeWith(&ops, quiet));
    try std.testing.expectEqual(@as(u32, 250), ops.slept_ms);
}

test "an unreachable launcher or framebuffer fails at once" {
    var dead = Fake{ .yoffset = 2 * 768, .signal_ok = false };
    try std.testing.expectEqual(HandBack.failed, hand_back.takeWith(&dead, quiet));
    try std.testing.expectEqual(@as(u32, 0), dead.slept_ms);
    var closed = Fake{ .open_ok = false };
    try std.testing.expectEqual(HandBack.failed, hand_back.takeWith(&closed, quiet));
    try std.testing.expectEqual(@as(u32, 0), closed.signals + closed.slept_ms);
}
