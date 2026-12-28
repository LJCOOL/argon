//! Retargets two-cover movement and opacity without depending on screen geometry.

const std = @import("std");
const State = @This();

/// Identifies a cover and its normalized vertical position and opacity.
pub const Card = struct {
    index: usize,
    position: f32,
    opacity: f32,
};

cards: [2]?Card,
starts: [2]?Card,
exit_position: f32 = -1,

/// Creates a resting state with only the selected cover visible at the center.
pub fn settled(index: usize) State {
    const card = Card{ .index = index, .position = 0, .opacity = 1 };
    return .{ .cards = .{ null, card }, .starts = .{ null, card } };
}

/// Preserves retained covers while selecting a new arrival; reversals reuse the departing cover.
pub fn retarget(self: *State, index: usize) void {
    const current = self.cards[1].?;
    if (current.index == index) return;
    self.exit_position = if (index > current.index) -1 else 1;
    const incoming: Card = if (self.cards[0]) |outgoing|
        if (outgoing.index == index) outgoing else .{ .index = index, .position = -self.exit_position, .opacity = 0 }
    else
        .{ .index = index, .position = -self.exit_position, .opacity = 0 };
    self.cards = .{ current, incoming };
    self.starts = self.cards;
}

/// Interpolates retained covers at eased progress; completion discards the transparent departing cover.
pub fn sample(self: *State, progress: f32) void {
    const amount = std.math.clamp(progress, 0, 1);
    for (self.starts, 0..) |start, slot| {
        const card = start orelse continue;
        const target_position: f32 = if (slot == 0) self.exit_position else 0;
        const target_opacity: f32 = if (slot == 0) 0 else 1;
        self.cards[slot] = .{
            .index = card.index,
            .position = card.position + (target_position - card.position) * amount,
            .opacity = card.opacity + (target_opacity - card.opacity) * amount,
        };
    }
    if (amount == 1) self.* = settled(self.cards[1].?.index);
}
