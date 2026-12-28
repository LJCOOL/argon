//! Transfers reusable source ownership between producer and display threads.
const std = @import("std");
pub const Lease = struct {
    mutex: std.Io.Mutex = .init,
    condition: std.Io.Condition = .init,
    held: bool = false,

    pub fn acquire(self: *Lease, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        while (self.held) self.condition.waitUncancelable(io, &self.mutex);
        self.held = true;
    }
    pub fn release(self: *Lease, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.held);
        self.held = false;
        self.condition.signal(io);
    }
};

test "lease excludes a contender until another thread releases it" {
    const State = struct {
        lease: Lease = .{},
        entered: std.atomic.Value(bool) = .init(false),
        acquired: std.atomic.Value(bool) = .init(false),
        fn contend(self: *@This()) void {
            self.entered.store(true, .release);
            self.lease.acquire(std.testing.io);
            self.acquired.store(true, .release);
            self.lease.release(std.testing.io);
        }
    };
    var state: State = .{};
    state.lease.acquire(std.testing.io);
    const thread = try std.Thread.spawn(.{}, State.contend, .{&state});
    defer thread.join();
    while (!state.entered.load(.acquire)) std.atomic.spinLoopHint();
    // Allow the contender to reach the ownership wait.
    std.Io.sleep(std.testing.io, .fromMilliseconds(20), .awake) catch {}; // best-effort: an interrupted sleep only shortens the test delay
    const prematurely_acquired = state.acquired.load(.acquire);
    state.lease.release(std.testing.io);
    try std.testing.expect(!prematurely_acquired);
}

test "release before a waiter arrives leaves the lease available" {
    var lease: Lease = .{};
    lease.acquire(std.testing.io);
    lease.release(std.testing.io);
    lease.acquire(std.testing.io);
    lease.release(std.testing.io);
}

test "display thread can release a producer-owned lease" {
    const Worker = struct {
        fn complete(lease: *Lease) void {
            lease.release(std.testing.io);
        }
    };
    var lease: Lease = .{};
    lease.acquire(std.testing.io);
    const thread = try std.Thread.spawn(.{}, Worker.complete, .{&lease});
    thread.join();
    lease.acquire(std.testing.io);
    lease.release(std.testing.io);
}
