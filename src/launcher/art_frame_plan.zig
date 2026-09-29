//! Owns reusable source references and layer geometry for one launcher frame.

const std = @import("std");
const art = @import("art");

pub const MAX_LAYER_OPS: usize = 16;

pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
};

pub const LayerSourceOrientation = enum { software_rotated, card_local };
pub const LayerPhase = enum { before_foreground, after_foreground };

pub const LayerOp = struct {
    source: *art.ArtSource,
    logical_rect: Rect,
    source_orientation: LayerSourceOrientation,
    phase: LayerPhase = .before_foreground,
};
pub const Plan = struct {
    background: ?*art.ArtSource = null,
    ops: [MAX_LAYER_OPS]LayerOp = undefined,
    len: u8 = 0,
    valid: bool = true,

    pub fn setBackground(self: *Plan, source: *art.ArtSource) bool {
        if (!self.valid or self.background != null or source.physicalAddress() == null) return false;
        source.retain();
        self.background = source;
        return true;
    }

    pub fn append(self: *Plan, op: LayerOp) bool {
        if (!self.valid or self.len >= @as(u8, @intCast(MAX_LAYER_OPS)) or op.source.physicalAddress() == null) {
            self.valid = false;
            return false;
        }
        op.source.retain();
        self.ops[@intCast(self.len)] = op;
        self.len += 1;
        return true;
    }

    pub fn release(self: *Plan) void {
        if (self.background) |source| source.release();
        self.background = null;
        for (self.ops[0..@intCast(self.len)]) |op| op.source.release();
        self.len = 0;
        self.valid = true;
    }

    pub fn take(self: *Plan) Plan {
        const taken = self.*;
        self.background = null;
        self.len = 0;
        self.valid = true;
        return taken;
    }
};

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
