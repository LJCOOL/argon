//! Ordered MI_GFX submissions retain sources until the final accepted fence.
const std = @import("std");
pub const Ops = struct {
    flush: *const fn (*anyopaque, u8) bool,
    submit: *const fn (*anyopaque, u8, *u16) i32,
    wait: *const fn (*anyopaque, u16) i32,
};
pub fn execute(ctx: *anyopaque, count: u8, ops: Ops) i32 {
    for (0..count) |index| {
        if (!ops.flush(ctx, @intCast(index))) return -1;
    }
    var last_fence: u16 = 0;
    var accepted = false;
    for (0..count) |index| {
        var fence: u16 = 0;
        const rc = ops.submit(ctx, @intCast(index), &fence);
        if (rc != 0) {
            if (accepted) {
                const wait_rc = ops.wait(ctx, last_fence);
                if (wait_rc != 0) return wait_rc;
            }
            return rc;
        }
        last_fence = fence;
        accepted = true;
    }
    return if (accepted) ops.wait(ctx, last_fence) else 0;
}
const Fake = struct {
    events: [16]u8 = undefined,
    n: usize = 0,
    fail_flush: ?u8 = null,
    fail_submit: ?u8 = null,
    wait_rc: i32 = 0,
    waited: ?u16 = null,
    fn get(ctx: *anyopaque) *Fake {
        return @ptrCast(@alignCast(ctx));
    }
    fn record(self: *Fake, event: u8) void {
        self.events[self.n] = event;
        self.n += 1;
    }
    fn flush(ctx: *anyopaque, index: u8) bool {
        const f = get(ctx);
        f.record('f');
        return f.fail_flush != index;
    }
    fn submit(ctx: *anyopaque, index: u8, fence: *u16) i32 {
        const f = get(ctx);
        f.record('s');
        if (f.fail_submit == index) return -7;
        fence.* = @as(u16, 65535) +% index;
        return 0;
    }
    fn wait(ctx: *anyopaque, fence: u16) i32 {
        const f = get(ctx);
        f.record('w');
        f.waited = fence;
        return f.wait_rc;
    }
    const ops = Ops{ .flush = flush, .submit = submit, .wait = wait };
};
test "queue flushes before submissions and waits once for final fence" {
    var f = Fake{};
    try std.testing.expectEqual(@as(i32, 0), execute(&f, 3, Fake.ops));
    try std.testing.expectEqualSlices(u8, "fffsssw", f.events[0..f.n]);
    try std.testing.expectEqual(@as(?u16, 1), f.waited);
}
test "failed preflight never queues GPU work" {
    var f = Fake{ .fail_flush = 1 };
    try std.testing.expectEqual(@as(i32, -1), execute(&f, 3, Fake.ops));
    try std.testing.expectEqualSlices(u8, "ff", f.events[0..f.n]);
}
test "failed submission drains accepted work including fence zero" {
    var f = Fake{ .fail_submit = 2 };
    try std.testing.expectEqual(@as(i32, -7), execute(&f, 3, Fake.ops));
    try std.testing.expectEqualSlices(u8, "fffsssw", f.events[0..f.n]);
    try std.testing.expectEqual(@as(?u16, 0), f.waited);
    f = .{ .fail_submit = 0 };
    try std.testing.expectEqual(@as(i32, -7), execute(&f, 3, Fake.ops));
    try std.testing.expectEqual(@as(?u16, null), f.waited);
}
test "queue reports fence failure and handles an empty plan" {
    var f = Fake{ .wait_rc = -9 };
    try std.testing.expectEqual(@as(i32, -9), execute(&f, 1, Fake.ops));
    f = .{};
    try std.testing.expectEqual(@as(i32, 0), execute(&f, 0, Fake.ops));
    try std.testing.expectEqual(@as(usize, 0), f.n);
}
