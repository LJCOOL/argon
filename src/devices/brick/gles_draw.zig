//! Turns a launcher frame into the GPU presenter's draw list, and caches one GL texture per
//! display-memory buffer. Pure logic: no GL calls happen here.

const std = @import("std");
const art_frame_plan = @import("art_frame_plan");
const ArtSource = @typeInfo(@FieldType(art_frame_plan.LayerOp, "source")).pointer.child;

/// Is the most quads one frame draws: a base, 16 art ops, the foreground and one spare.
pub const MAX_QUADS = 19;

/// Names a texture source: a dma-buf the GPU imports, keyed by its display-memory id.
pub const Src = struct {
    key: u64,
    fd: i32,
    width: u32,
    height: u32,
    stride_bytes: u32,
};

/// Selects how a quad combines with what is already drawn.
pub const Blend = enum {
    /// Replaces the destination (the frame's base).
    opaque_copy,
    /// Blends straight-alpha artwork (`SRC_ALPHA`, `ONE_MINUS_SRC_ALPHA`).
    straight,
    /// Blends the premultiplied z2d foreground (`ONE`, `ONE_MINUS_SRC_ALPHA`).
    premultiplied,
};

/// One textured rectangle in output pixels, origin top left.
pub const Quad = struct {
    src: Src,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    opacity: u8 = 255,
    brightness: u8 = 255,
    blend: Blend,
};

/// Returns the source an art buffer gives the GPU.
pub fn srcOf(source: *const ArtSource) Src {
    const buffer = source.mma.?;
    return .{
        .key = buffer.padd,
        .fd = if (@hasField(@TypeOf(buffer), "fd")) buffer.fd else -1,
        .width = source.width,
        .height = source.height,
        .stride_bytes = source.stride_bytes,
    };
}

fn full(src: Src, blend: Blend) Quad {
    return .{ .src = src, .x = 0, .y = 0, .w = @floatFromInt(src.width), .h = @floatFromInt(src.height), .blend = blend };
}

fn opQuad(op: art_frame_plan.LayerOp) Quad {
    // The Brick panel is upright, so both source orientations sample the same way.
    const r = op.logical_rect;
    return .{
        .src = srcOf(op.source),
        .x = @floatFromInt(r.x),
        .y = @floatFromInt(r.y),
        .w = @floatFromInt(r.width),
        .h = @floatFromInt(r.height),
        .opacity = op.opacity,
        .brightness = op.brightness,
        .blend = .straight,
    };
}

/// Fills `out` with the frame's quads in draw order: the base (the plan's background, else the
/// surface), the before-foreground ops, the foreground, then the after-foreground ops. A null
/// plan is a flat frame: the surface alone.
pub fn build(plan: ?*const art_frame_plan.Plan, surface: Src, foreground: ?Src, out: *[MAX_QUADS]Quad) []Quad {
    const p = plan orelse {
        out[0] = full(surface, .opaque_copy);
        return out[0..1];
    };
    var n: usize = 0;
    out[n] = full(if (p.background) |bg| srcOf(bg) else surface, .opaque_copy);
    n += 1;
    const ops = p.ops[0..p.len];
    for (ops) |op| if (op.phase == .before_foreground and op.opacity != 0) {
        out[n] = opQuad(op);
        n += 1;
    };
    if (foreground) |fg| {
        out[n] = full(fg, .premultiplied);
        n += 1;
    }
    for (ops) |op| if (op.phase == .after_foreground and op.opacity != 0) {
        out[n] = opQuad(op);
        n += 1;
    };
    return out[0..n];
}

/// A cached texture the caller destroys on the GL thread.
pub const Evicted = struct { tex: u32, image: usize };

/// Maps display-memory ids to GL textures and their EGLImages, least recently used first out.
/// Pinned entries belong to a frame in flight and are never evicted.
pub const TextureCache = struct {
    /// Is the number of textures kept: more than one frame can pin (`MAX_QUADS`).
    pub const capacity = 24;

    const Entry = struct { key: u64 = 0, tex: u32 = 0, image: usize = 0, used: bool = false, pinned: bool = false, stamp: u64 = 0 };

    entries: [capacity]Entry = @splat(.{}),
    clock: u64 = 0,

    fn find(self: *TextureCache, key: u64) ?*Entry {
        for (&self.entries) |*e| if (e.used and e.key == key) return e;
        return null;
    }

    /// Returns the texture cached for `key` and marks it recently used.
    pub fn lookup(self: *TextureCache, key: u64) ?u32 {
        const e = self.find(key) orelse return null;
        self.clock += 1;
        e.stamp = self.clock;
        return e.tex;
    }

    /// Caches `tex`; returns the entry it displaced, or error.Full when every entry is pinned.
    pub fn insert(self: *TextureCache, key: u64, tex: u32, image: usize) error{Full}!?Evicted {
        self.clock += 1;
        var victim: ?*Entry = null;
        for (&self.entries) |*e| {
            if (!e.used) {
                victim = e;
                break;
            }
            if (e.pinned) continue;
            if (victim == null or e.stamp < victim.?.stamp) victim = e;
        }
        const v = victim orelse return error.Full;
        const evicted: ?Evicted = if (v.used) .{ .tex = v.tex, .image = v.image } else null;
        v.* = .{ .key = key, .tex = tex, .image = image, .used = true, .stamp = self.clock };
        return evicted;
    }

    /// Protects `key` from eviction until `unpinAll`.
    pub fn pin(self: *TextureCache, key: u64) void {
        if (self.find(key)) |e| e.pinned = true;
    }

    /// Releases every pin once a frame is off the GPU.
    pub fn unpinAll(self: *TextureCache) void {
        for (&self.entries) |*e| e.pinned = false;
    }

    /// Drops `key`, returning its texture for the caller to destroy.
    pub fn remove(self: *TextureCache, key: u64) ?Evicted {
        const e = self.find(key) orelse return null;
        const evicted: Evicted = .{ .tex = e.tex, .image = e.image };
        e.* = .{};
        return evicted;
    }
};
