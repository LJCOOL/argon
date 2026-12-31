//! Exercises the order of the runner's first shutdown steps.

const subject = @import("shutdown_lifecycle.zig");
const std = @import("std");

const Fake = struct {
    log: [8]u8 = undefined,
    len: usize = 0,
    requested: bool = false,
    request_during_write: bool = false,

    fn rec(self: *Fake, step: u8) void {
        self.log[self.len] = step;
        self.len += 1;
    }
    pub fn shutdownRequested(self: *Fake) bool {
        return self.requested;
    }
    pub fn publishRequest(self: *Fake) void {
        self.rec('p');
    }
    pub fn finishRewind(self: *Fake) void {
        self.rec('f');
        if (self.request_during_write) self.requested = true;
    }
};

fn expectSteps(expected: []const u8, fake: Fake) !void {
    var ops = fake;
    subject.finishWrites(&ops);
    try std.testing.expectEqualStrings(expected, ops.log[0..ops.len]);
}

test "power-off tells the daemon before waiting for a rewind write" {
    // The daemon kills a silent runner after five seconds, which would lose the autosave.
    var ops: Fake = .{ .requested = true };
    subject.finishWrites(&ops);
    try std.testing.expectEqualStrings("pf", ops.log[0..2]);
}

test "a power-off during the wait is still published" {
    try expectSteps("fp", .{ .request_during_write = true });
}

test "quitting to the launcher publishes nothing" {
    try expectSteps("f", .{});
}
