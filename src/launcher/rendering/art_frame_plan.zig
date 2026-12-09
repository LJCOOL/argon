//! Owns reusable source references and layer geometry for one launcher frame.

const std = @import("std");
const art = @import("art");

/// Limits retained layer operations per frame.
pub const MAX_LAYER_OPS: usize = 16;

/// Describes a layer destination in logical pixel coordinates.
pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
};

/// Identifies source pixels as upright and local to the card; presenters apply the panel's turn.
pub const LayerSourceOrientation = enum { card_local };
/// Places layer composition before or after foreground rendering.
pub const LayerPhase = enum { before_foreground, after_foreground };

/// Describes a retained source and its destination, orientation, and composition phase.
pub const LayerOp = struct {
    source: *art.ArtSource,
    logical_rect: Rect,
    source_orientation: LayerSourceOrientation,
    phase: LayerPhase = .before_foreground,
    /// Modulates source alpha from transparent zero to fully opaque 255.
    opacity: u8 = 255,
    /// Scales source colour from black zero to unchanged 255.
    brightness: u8 = 255,
};
/// Type-erased handle to a cover pool that stages heap sources into graphics memory.
pub const PoolRef = struct {
    context: *anyopaque,
    stage_fn: *const fn (*anyopaque, *art.ArtSource) ?*art.ArtSource,

    /// Wraps a pointer to any pool type with `stage(*ArtSource) ?*ArtSource`; the pool must outlive the plan and not move.
    pub fn from(pool: anytype) PoolRef {
        const Pool = @typeInfo(@TypeOf(pool)).pointer.child;
        return .{
            .context = pool,
            .stage_fn = struct {
                fn call(context: *anyopaque, source: *art.ArtSource) ?*art.ArtSource {
                    const typed: *Pool = @ptrCast(@alignCast(context));
                    return typed.stage(source);
                }
            }.call,
        };
    }
};

/// Owns retained frame sources until released or transferred.
pub const Plan = struct {
    /// Stages heap-only sources into graphics memory on `append`; heap sources are rejected when null.
    pool: ?PoolRef = null,
    background: ?*art.ArtSource = null,
    ops: [MAX_LAYER_OPS]LayerOp = undefined,
    len: u8 = 0,
    valid: bool = true,

    /// Retains one physically addressable background; rejects invalid plans or an existing background.
    pub fn setBackground(self: *Plan, source: *art.ArtSource) bool {
        if (!self.valid or self.background != null or source.physicalAddress() == null) return false;
        source.retain();
        self.background = source;
        return true;
    }

    /// Shows raw beneath a full-screen blended layer while fading; otherwise uses blended alone. Never shows raw alone.
    pub fn setBlendedBackground(self: *Plan, blended: *art.ArtSource, raw: ?*art.ArtSource, opacity: u8, screen: Rect) bool {
        const raw_source = raw orelse return self.setBackground(blended);
        if (opacity == 255 or self.len >= @as(u8, @intCast(MAX_LAYER_OPS)) or blended.physicalAddress() == null) {
            return self.setBackground(blended);
        }
        if (!self.setBackground(raw_source)) return self.setBackground(blended);
        blended.retain();
        const count: usize = self.len;
        std.mem.copyBackwards(LayerOp, self.ops[1 .. count + 1], self.ops[0..count]);
        self.ops[0] = .{ .source = blended, .logical_rect = screen, .source_orientation = .card_local, .opacity = opacity };
        self.len += 1;
        return true;
    }

    /// Retains a layer, staging heap sources through the pool; invalidates the plan when capacity or source constraints fail.
    pub fn append(self: *Plan, op: LayerOp) bool {
        if (!self.valid or self.len >= @as(u8, @intCast(MAX_LAYER_OPS))) {
            self.valid = false;
            return false;
        }
        var staged = op;
        if (op.source.physicalAddress() == null) {
            const pool = self.pool orelse {
                self.valid = false;
                return false;
            };
            staged.source = pool.stage_fn(pool.context, op.source) orelse {
                self.valid = false;
                return false;
            };
        }
        staged.source.retain();
        self.ops[@intCast(self.len)] = staged;
        self.len += 1;
        return true;
    }

    /// Releases retained sources and resets the plan for reuse.
    pub fn release(self: *Plan) void {
        if (self.background) |source| source.release();
        self.background = null;
        for (self.ops[0..@intCast(self.len)]) |op| op.source.release();
        self.len = 0;
        self.valid = true;
    }

    /// Transfers retained sources into the returned plan and resets this plan without releasing them.
    pub fn take(self: *Plan) Plan {
        const taken = self.*;
        self.background = null;
        self.len = 0;
        self.valid = true;
        return taken;
    }
};

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const art = ModuleTestOwner.art;
} else struct {};
