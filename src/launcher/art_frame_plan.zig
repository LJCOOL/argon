//! Owns artwork source references and card geometry for one launcher frame.

const art = @import("art");

pub const MAX_CARD_OPS: usize = 5;

pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
};

pub const SourceOrientation = enum { software_rotated, card_local };

pub const CardOp = struct {
    source: *art.ArtSource,
    logical_rect: Rect,
    source_orientation: SourceOrientation,
};

pub const Plan = struct {
    ops: [MAX_CARD_OPS]CardOp = undefined,
    len: u8 = 0,
    valid: bool = true,

    pub fn append(self: *Plan, op: CardOp) bool {
        if (!self.valid or self.len >= @as(u8, @intCast(MAX_CARD_OPS)) or op.source.physicalAddress() == null) {
            self.valid = false;
            return false;
        }
        op.source.retain();
        self.ops[@intCast(self.len)] = op;
        self.len += 1;
        return true;
    }

    pub fn release(self: *Plan) void {
        for (self.ops[0..@intCast(self.len)]) |op| op.source.release();
        self.len = 0;
        self.valid = true;
    }

    pub fn take(self: *Plan) Plan {
        const taken = self.*;
        self.len = 0;
        self.valid = true;
        return taken;
    }
};
