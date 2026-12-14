//! Tracks the Brick presenter's frame slots, so no buffer is rewritten while the display
//! engine may still scan it out. A slot superseded on screen cools for `cool_ns` before reuse.

const std = @import("std");

/// Frame slots, each with its own staging, OSD and badge buffers.
pub const slot_count = 4;
/// Time after a superseding commit before a slot can be written again. Vblanks come every
/// 16.07–17.18 ms, and a commit that misses one latches at the next, so the old buffer can
/// still be scanned for two vblanks.
pub const cool_ns: u64 = 35 * std.time.ns_per_ms;
/// Indexes one frame slot.
pub const Slot = u2;

const State = union(enum) {
    free,
    preparing,
    submitted,
    shown,
    /// Superseded on screen; reusable from this time on.
    cooling: u64,
};

/// The states of every slot, plus the pin that keeps one frame's buffers alive.
pub const Slots = struct {
    states: [slot_count]State = @splat(.free),
    pinned: ?Slot = null,
    last_submitted: ?Slot = null,

    /// Takes a free slot, or one whose cooling deadline has passed, for a new frame.
    /// Never returns the shown or the pinned slot.
    pub fn acquire(self: *Slots, now_ns: u64) ?Slot {
        var expired: ?Slot = null;
        for (self.states, 0..) |state, i| {
            const slot: Slot = @intCast(i);
            if (self.pinned == slot) continue;
            switch (state) {
                .free => return self.take(slot),
                .cooling => |deadline| if (deadline <= now_ns and expired == null) {
                    expired = slot;
                },
                else => {},
            }
        }
        return if (expired) |slot| self.take(slot) else null;
    }

    fn take(self: *Slots, slot: Slot) Slot {
        self.states[slot] = .preparing;
        return slot;
    }

    /// Returns the earliest cooling deadline among unpinned slots, or null when none cool.
    pub fn nextFreeAt(self: *const Slots) ?u64 {
        var earliest: ?u64 = null;
        for (self.states, 0..) |state, i| {
            if (self.pinned == @as(Slot, @intCast(i))) continue;
            if (state == .cooling) earliest = @min(earliest orelse state.cooling, state.cooling);
        }
        return earliest;
    }

    /// Returns a slot that was acquired but never submitted.
    pub fn cancel(self: *Slots, slot: Slot) void {
        std.debug.assert(self.states[slot] == .preparing);
        self.states[slot] = .free;
    }

    /// Hands a prepared slot to the worker; it becomes the slot `pin` holds.
    pub fn submit(self: *Slots, slot: Slot) void {
        std.debug.assert(self.states[slot] == .preparing);
        self.states[slot] = .submitted;
        self.last_submitted = slot;
    }

    /// Records that `slot` reached the display engine at `now_ns`; the slot shown
    /// before it cools until `now_ns + cool_ns`.
    pub fn committed(self: *Slots, slot: Slot, now_ns: u64) void {
        for (&self.states, 0..) |*state, i| {
            if (i != slot and state.* == .shown) state.* = .{ .cooling = now_ns + cool_ns };
        }
        self.states[slot] = .shown;
    }

    /// Finishes the worker's job: a slot submitted but never committed is free again,
    /// and a shown slot stays shown.
    pub fn complete(self: *Slots, slot: Slot) void {
        if (self.states[slot] == .submitted) self.states[slot] = .free;
    }

    /// Holds the most recently submitted slot against reuse.
    pub fn pin(self: *Slots) void {
        self.pinned = self.last_submitted;
    }

    /// Releases the pin.
    pub fn unpin(self: *Slots) void {
        self.pinned = null;
    }

    /// Returns the slot the display engine currently shows.
    pub fn shown(self: *const Slots) ?Slot {
        for (self.states, 0..) |state, i| {
            if (state == .shown) return @intCast(i);
        }
        return null;
    }
};
