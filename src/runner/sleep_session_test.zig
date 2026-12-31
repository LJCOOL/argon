//! Exercises the runner sleep sequence order.

const subject = @import("sleep_session.zig");
const std = @import("std");

const Fake = struct {
    log: [256]u8 = undefined,
    len: usize = 0,
    save_ok: bool = true,
    marker: bool = true,
    shutdown_during_wait: bool = false,
    shutdown: bool = false,

    fn rec(self: *Fake, name: []const u8) void {
        if (self.len != 0) {
            self.log[self.len] = ',';
            self.len += 1;
        }
        @memcpy(self.log[self.len..][0..name.len], name);
        self.len += name.len;
    }
    fn text(self: *const Fake) []const u8 {
        return self.log[0..self.len];
    }

    pub fn stopAudio(self: *Fake) void {
        self.rec("stopAudio");
    }
    pub fn finishRewind(self: *Fake) void {
        self.rec("finishRewind");
    }
    pub fn saveState(self: *Fake) bool {
        self.rec("saveState");
        return self.save_ok;
    }
    pub fn saveFrame(self: *Fake, saved: bool) void {
        self.rec(if (saved) "saveFrame(true)" else "saveFrame(false)");
    }
    pub fn writeSram(self: *Fake) void {
        self.rec("writeSram");
    }
    pub fn sync(self: *Fake) void {
        self.rec("sync");
    }
    pub fn markerPresent(self: *Fake) bool {
        self.rec("markerPresent");
        return self.marker;
    }
    pub fn renderSleep(self: *Fake) void {
        self.rec("renderSleep");
    }
    pub fn publishReady(self: *Fake) void {
        self.rec("publishReady");
    }
    pub fn waitForWake(self: *Fake) void {
        self.rec("waitForWake");
        if (self.shutdown_during_wait) self.shutdown = true;
    }
    pub fn shutdownRequested(self: *Fake) bool {
        return self.shutdown;
    }
    pub fn removeReady(self: *Fake) void {
        self.rec("removeReady");
    }
    pub fn renderWake(self: *Fake) void {
        self.rec("renderWake");
    }
    pub fn startAudio(self: *Fake) void {
        self.rec("startAudio");
    }
};

const full = "stopAudio,finishRewind,saveState,saveFrame(true),writeSram,sync,markerPresent,renderSleep,publishReady,waitForWake,removeReady,renderWake,startAudio";

test "sleep saves, signals ready, then wakes in order" {
    var f = Fake{};
    subject.run(Fake, &f);
    try std.testing.expectEqualStrings(full, f.text());
}

test "failed savestate removes the frame and still sleeps" {
    var f = Fake{ .save_ok = false };
    subject.run(Fake, &f);
    try std.testing.expectEqualStrings("stopAudio,finishRewind,saveState,saveFrame(false),writeSram,sync,markerPresent,renderSleep,publishReady,waitForWake,removeReady,renderWake,startAudio", f.text());
}

test "missing resume marker does not stop sleep" {
    var f = Fake{ .marker = false };
    subject.run(Fake, &f);
    try std.testing.expectEqualStrings(full, f.text());
}

test "shutdown while asleep skips the wake half" {
    var f = Fake{ .shutdown_during_wait = true };
    subject.run(Fake, &f);
    try std.testing.expectEqualStrings("stopAudio,finishRewind,saveState,saveFrame(true),writeSram,sync,markerPresent,renderSleep,publishReady,waitForWake,removeReady", f.text());
}
