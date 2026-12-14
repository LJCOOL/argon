//! Checks that Brick frame slots never hand out a buffer that may still be on screen.

const std = @import("std");
const fs = @import("brick/frame_slots.zig");

const ms = std.time.ns_per_ms;

/// Acquires, submits and commits one frame at `t`.
fn showFrame(slots: *fs.Slots, t: u64) !fs.Slot {
    const slot = slots.acquire(t) orelse return error.NoSlot;
    slots.submit(slot);
    slots.committed(slot, t);
    slots.complete(slot);
    return slot;
}

test "a fresh set hands out every slot once, then none" {
    var slots: fs.Slots = .{};
    var seen: [fs.slot_count]bool = @splat(false);
    for (0..fs.slot_count) |_| {
        const slot = slots.acquire(0).?;
        try std.testing.expect(!seen[slot]);
        seen[slot] = true;
    }
    try std.testing.expectEqual(@as(?fs.Slot, null), slots.acquire(0));
}

test "the shown slot is never handed out, and its predecessor cools for 20 ms" {
    var slots: fs.Slots = .{};
    const a = slots.acquire(0).?;
    slots.submit(a);
    slots.committed(a, 1000);
    slots.complete(a);
    const b = slots.acquire(1000).?;
    slots.submit(b);
    slots.committed(b, 2000);
    slots.complete(b);
    try std.testing.expectEqual(@as(?fs.Slot, b), slots.shown());

    const c = slots.acquire(2000).?;
    const d = slots.acquire(2000).?;
    try std.testing.expect(c != a and c != b and d != a and d != b);
    try std.testing.expectEqual(@as(?fs.Slot, null), slots.acquire(2000 + fs.cool_ns - 1));
    try std.testing.expectEqual(@as(?fs.Slot, a), slots.acquire(2000 + fs.cool_ns));
    try std.testing.expectEqual(@as(?fs.Slot, null), slots.acquire(std.math.maxInt(u64)));
}

test "a coalesced frame frees its slot at once" {
    var slots: fs.Slots = .{};
    const a = slots.acquire(0).?;
    slots.submit(a);
    slots.complete(a);
    var free: usize = 0;
    while (slots.acquire(0)) |_| free += 1;
    try std.testing.expectEqual(@as(usize, fs.slot_count), free);
}

test "a cancelled frame frees its slot at once" {
    var slots: fs.Slots = .{};
    const a = slots.acquire(0).?;
    slots.cancel(a);
    var free: usize = 0;
    while (slots.acquire(0)) |_| free += 1;
    try std.testing.expectEqual(@as(usize, fs.slot_count), free);
}

test "commits every 13 ms never hand out a slot inside its cooling window" {
    var slots: fs.Slots = .{};
    // When each slot last stopped being shown; a slot may be rewritten only cool_ns after that.
    var hidden_at: [fs.slot_count]?u64 = @splat(null);
    var t: u64 = 0;
    for (0..200) |_| {
        const slot = slots.acquire(t) orelse return error.Throttled;
        try std.testing.expect(slots.shown() != slot);
        if (hidden_at[slot]) |h| try std.testing.expect(t >= h + fs.cool_ns);
        slots.submit(slot);
        const commit_at = t + ms;
        if (slots.shown()) |prev| hidden_at[prev] = commit_at;
        slots.committed(slot, commit_at);
        hidden_at[slot] = null;
        slots.complete(slot);
        t += 13 * ms;
    }
}

test "a pinned slot survives later frames until unpinned" {
    var slots: fs.Slots = .{};
    const a = try showFrame(&slots, 0);
    slots.pin();
    var t: u64 = 0;
    for (0..6) |_| {
        t += 30 * ms;
        const slot = try showFrame(&slots, t);
        try std.testing.expect(slot != a);
    }
    slots.unpin();
    // `a` was superseded long ago, so it is free again once unpinned.
    var got_a = false;
    while (slots.acquire(t + fs.cool_ns)) |slot| {
        if (slot == a) got_a = true;
    }
    try std.testing.expect(got_a);
}

test "nextFreeAt reports the earliest cooling deadline" {
    var slots: fs.Slots = .{};
    try std.testing.expectEqual(@as(?u64, null), slots.nextFreeAt());
    _ = try showFrame(&slots, 0);
    _ = try showFrame(&slots, 100);
    _ = try showFrame(&slots, 200);
    try std.testing.expectEqual(@as(?u64, 100 + fs.cool_ns), slots.nextFreeAt());
}

test "a superseded slot cools across two vblanks, so a commit that misses one cannot tear" {
    const longest_vblank_ns: u64 = 17_180_000;
    try std.testing.expect(fs.cool_ns > 2 * longest_vblank_ns);
}
