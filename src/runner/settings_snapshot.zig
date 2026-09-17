//! Coordinates the one-frame settings snapshot transition.
const std = @import("std");

/// Reports the result of one settings-open snapshot attempt.
pub const Outcome = enum {
    /// No settings-open edge requested core work.
    not_requested,
    /// One core frame produced a valid snapshot.
    ready,
    /// One core frame returned without a valid snapshot.
    failed,
};

/// Runs one requested core frame and reports whether its snapshot is ready.
pub fn runOneFrame(requested: bool, ops: anytype) Outcome {
    if (!requested) return .not_requested;
    ops.request();
    ops.runCore();
    if (ops.ready()) return .ready;
    ops.cancel();
    return .failed;
}

/// Returns whether a completed transition may activate the settings card.
pub fn shouldOpen(outcome: Outcome) bool {
    return outcome == .ready;
}

test "successful settings capture requests runs and checks once" {
    var fake = Fake{ .ready_after_run = true };
    try std.testing.expectEqual(Outcome.ready, runOneFrame(true, &fake));
    try std.testing.expectEqualStrings("request,run,ready", fake.calls());
    try std.testing.expectEqual(@as(u32, 1), fake.run_count);
}

test "failed settings capture cancels without retry" {
    var fake = Fake{ .ready_after_run = false };
    try std.testing.expectEqual(Outcome.failed, runOneFrame(true, &fake));
    try std.testing.expectEqualStrings("request,run,ready,cancel", fake.calls());
    try std.testing.expectEqual(@as(u32, 1), fake.run_count);
}

test "unrequested transition does no work" {
    var fake = Fake{ .ready_after_run = true };
    try std.testing.expectEqual(Outcome.not_requested, runOneFrame(false, &fake));
    try std.testing.expectEqual(@as(u32, 0), fake.run_count);
    try std.testing.expectEqual(@as(usize, 0), fake.call_count);
}

test "only a ready outcome permits activation" {
    try std.testing.expect(shouldOpen(.ready));
    try std.testing.expect(!shouldOpen(.failed));
    try std.testing.expect(!shouldOpen(.not_requested));
}

const Fake = struct {
    ready_after_run: bool,
    run_count: u32 = 0,
    call_count: usize = 0,
    call_text: [32]u8 = undefined,
    call_len: usize = 0,

    fn record(self: *@This(), call: []const u8) void {
        if (self.call_count != 0) {
            self.call_text[self.call_len] = ',';
            self.call_len += 1;
        }
        @memcpy(self.call_text[self.call_len..][0..call.len], call);
        self.call_len += call.len;
        self.call_count += 1;
    }

    fn request(self: *@This()) void {
        self.record("request");
    }

    fn runCore(self: *@This()) void {
        self.record("run");
        self.run_count += 1;
    }

    fn ready(self: *@This()) bool {
        self.record("ready");
        return self.ready_after_run;
    }

    fn cancel(self: *@This()) void {
        self.record("cancel");
    }

    fn calls(self: *@This()) []const u8 {
        return self.call_text[0..self.call_len];
    }
};
