//! Exercises art frame plan behavior and regression cases.

const subject = @import("art_frame_plan.zig");
const LayerPhase = subject.LayerPhase;
const Plan = subject.Plan;
const art = subject.TestAccess.art;

const std = @import("std");

test "frame layer plan retains after-foreground order with its source" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(u8, 4);
    const source = try allocator.create(art.ArtSource);
    source.* = .{
        .allocator = allocator,
        .pixels = pixels,
        .byte_len = 4,
        .width = 1,
        .height = 1,
        .stride_bytes = 4,
        .mma = .{ .padd = 0x1000, .vadd = pixels.ptr, .alloc_bytes = 4 },
    };
    var plan = Plan{};
    defer {
        plan.release();
        source.mma = null;
        source.release();
    }
    try std.testing.expect(plan.append(.{
        .source = source,
        .logical_rect = .{ .x = 0, .y = 0, .width = 1, .height = 1 },
        .source_orientation = .card_local,
        .phase = .after_foreground,
    }));
    try std.testing.expectEqual(LayerPhase.after_foreground, plan.ops[0].phase);
    try std.testing.expectEqual(@as(u32, 2), source.references.load(.acquire));
}
