//! Retained-piece card compositor. Each drawn piece of a menu card (chrome,
//! rows, selection bar) keeps its own premultiplied ARGB bitmap; the card tile
//! is assembled by copy and source-over blend, so unchanged pieces are never
//! redrawn.

const std = @import("std");

pub const Rect = struct { x: u32, y: u32, w: u32, h: u32 };

/// Tile rows `top..bottom` (bottom exclusive); empty when `top >= bottom`.
pub const RowSpan = struct {
    top: u32,
    bottom: u32,

    pub const empty: RowSpan = .{ .top = std.math.maxInt(u32), .bottom = 0 };

    pub fn isEmpty(self: RowSpan) bool {
        return self.top >= self.bottom;
    }
};

pub const PieceId = enum(u8) { chrome, bar, _ };

const first_row: u8 = 2;

pub fn rowId(slot: u8) PieceId {
    std.debug.assert(@as(u16, first_row) + slot <= std.math.maxInt(u8));
    return @enumFromInt(first_row + slot);
}

pub fn RetainedCard(comptime max_rows: u8) type {
    return struct {
        const Self = @This();
        const piece_count = first_row + @as(usize, max_rows);

        const Piece = struct {
            buf: []u32 = &.{},
            x: u32 = 0,
            y: u32 = 0,
            w: u32 = 0,
            h: u32 = 0,
            key: u64 = 0,
            /// The bitmap holds content for `key`.
            valid: bool = false,
            shown: bool = false,
            /// Blend as text ink: rgb source-over, alpha forced opaque where the piece has coverage.
            ink: bool = false,
        };

        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        pieces: [piece_count]Piece = [_]Piece{.{}} ** piece_count,
        /// Rows to reassemble on the next `assemble`; starts as the whole tile.
        pending: RowSpan = .{ .top = 0, .bottom = std.math.maxInt(u32) },
        /// Rows the last `assemble` wrote.
        written: RowSpan = RowSpan.empty,
        redraws: u32 = 0,

        pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) !Self {
            return .{ .allocator = allocator, .width = width, .height = height };
        }

        /// Frees with the allocator given to `init`; the parameter is kept for
        /// interface stability and must match it.
        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            std.debug.assert(allocator.ptr == self.allocator.ptr and allocator.vtable == self.allocator.vtable);
            for (&self.pieces) |*p| {
                if (p.buf.len != 0) self.allocator.free(p.buf);
                p.* = .{};
            }
        }

        fn at(self: *Self, id: PieceId) *Piece {
            const i = @intFromEnum(id);
            std.debug.assert(i < piece_count);
            return &self.pieces[i];
        }

        pub fn resetCounters(self: *Self) void {
            self.redraws = 0;
        }

        pub fn invalidateAll(self: *Self) void {
            for (&self.pieces) |*p| p.valid = false;
            self.markAll();
        }

        /// Reassembles the whole tile next time, e.g. when the caller's tile buffer changed.
        pub fn markAll(self: *Self) void {
            self.pending = .{ .top = 0, .bottom = std.math.maxInt(u32) };
        }

        /// Rows the last `assemble` wrote; empty when it wrote nothing.
        pub fn dirtyRows(self: *const Self) RowSpan {
            return self.written;
        }

        fn markRows(self: *Self, y: u32, h: u32) void {
            if (h == 0) return;
            self.pending.top = @min(self.pending.top, y);
            self.pending.bottom = @max(self.pending.bottom, y +| h);
        }

        fn markPiece(self: *Self, p: *const Piece) void {
            if (p.shown) self.markRows(p.y, p.h);
        }

        /// Returns a zeroed buffer to redraw into when `key` or the size of
        /// `rect` differs from what is stored; null when the kept bitmap is
        /// still valid (or, on allocation failure, when none could be made;
        /// the piece stays invalid and is retried on the next call).
        pub fn piece(self: *Self, id: PieceId, rect: Rect, key: u64) ?[]u32 {
            const p = self.at(id);
            if (p.x != rect.x or p.y != rect.y or !p.shown) {
                self.markPiece(p);
                self.markRows(rect.y, rect.h);
            }
            p.x = rect.x;
            p.y = rect.y;
            p.shown = true;
            if (p.valid and p.key == key and p.w == rect.w and p.h == rect.h) return null;
            self.markRows(p.y, p.h);
            self.markRows(rect.y, rect.h);

            const n = @as(usize, rect.w) * rect.h;
            if (p.buf.len != n) {
                if (p.buf.len != 0) self.allocator.free(p.buf);
                p.buf = &.{};
                p.valid = false;
                if (n != 0) {
                    p.buf = self.allocator.alloc(u32, n) catch {
                        // Drop the stale bitmap from the tile; retried next call.
                        return null;
                    };
                }
            }
            @memset(p.buf, 0);
            p.w = rect.w;
            p.h = rect.h;
            p.key = key;
            p.valid = true;
            self.redraws += 1;
            return p.buf;
        }

        pub fn place(self: *Self, id: PieceId, x: u32, y: u32) void {
            const p = self.at(id);
            if (p.x == x and p.y == y) return;
            self.markPiece(p);
            p.x = x;
            p.y = y;
            self.markPiece(p);
        }

        /// Selects ink blending for a piece: matches straight-alpha text drawn
        /// directly onto the card, which leaves touched pixels opaque.
        pub fn setInk(self: *Self, id: PieceId, on: bool) void {
            const p = self.at(id);
            if (p.ink == on) return;
            p.ink = on;
            self.markPiece(p);
        }

        pub fn hide(self: *Self, id: PieceId) void {
            const p = self.at(id);
            if (!p.shown) return;
            self.markPiece(p);
            p.shown = false;
        }

        /// Assembles chrome, bar, then rows into `tile` when anything changed.
        /// Returns true if `tile` was written.
        pub fn assemble(self: *Self, tile: []u32) bool {
            const span: RowSpan = .{ .top = self.pending.top, .bottom = @min(self.pending.bottom, self.height) };
            self.pending = RowSpan.empty;
            if (span.isEmpty()) {
                self.written = RowSpan.empty;
                return false;
            }
            self.written = span;
            std.debug.assert(tile.len >= @as(usize, self.width) * self.height);

            const chrome = &self.pieces[@intFromEnum(PieceId.chrome)];
            const covers = chrome.shown and chrome.valid and chrome.x == 0 and chrome.y == 0 and
                chrome.w >= self.width and chrome.h >= self.height;
            if (!covers) @memset(tile[@as(usize, span.top) * self.width .. @as(usize, span.bottom) * self.width], 0);

            if (chrome.shown and chrome.valid) self.blit(tile, chrome, .copy, span);
            const bar = &self.pieces[@intFromEnum(PieceId.bar)];
            if (bar.shown and bar.valid) self.blit(tile, bar, if (bar.ink) .ink else .over, span);
            for (self.pieces[first_row..]) |*p| {
                if (p.shown and p.valid) self.blit(tile, p, if (p.ink) .ink else .over, span);
            }
            return true;
        }

        fn blit(self: *Self, tile: []u32, p: *const Piece, mode: Blend, span: RowSpan) void {
            if (p.x >= self.width or p.y >= self.height) return;
            const w = @min(p.w, self.width - p.x);
            const top = @max(p.y, span.top);
            const bottom = @min(p.y + @min(p.h, self.height - p.y), span.bottom);
            var y = top;
            while (y < bottom) : (y += 1) {
                const row = y - p.y;
                const src = p.buf[@as(usize, row) * p.w ..][0..w];
                const dst = tile[@as(usize, y) * self.width + p.x ..][0..w];
                switch (mode) {
                    .copy => @memcpy(dst, src),
                    .over => blendRow(dst, src, false),
                    .ink => blendRow(dst, src, true),
                }
            }
        }
    };
}

const Blend = enum { copy, over, ink };

inline fn div255(x: u32) u32 {
    const t = x + 128;
    return (t + (t >> 8)) >> 8;
}

/// Premultiplied source-over: s + d * (255 - sa) / 255 per channel.
inline fn over(s: u32, d: u32) u32 {
    const sa = s >> 24;
    if (sa == 0) return d;
    if (sa == 255) return s;
    const inv = 255 - sa;
    var out: u32 = 0;
    inline for ([_]u5{ 0, 8, 16, 24 }) |sh| {
        const sc = (s >> sh) & 0xFF;
        const dc = (d >> sh) & 0xFF;
        const v = @min(sc + div255(dc * inv), 255);
        out |= @as(u32, v) << sh;
    }
    return out;
}

const lanes = 8;
const V = @Vector(lanes, u32);

/// `over` (or `ink`) across a row, eight pixels per step; matches the per-pixel blend exactly.
fn blendRow(dst: []u32, src: []const u32, is_ink: bool) void {
    var i: usize = 0;
    const sh24: @Vector(lanes, u5) = @splat(24);
    while (i + lanes <= dst.len) : (i += lanes) {
        const s: V = src[i..][0..lanes].*;
        const sa = s >> sh24;
        // Most of a row or bar piece is empty or solid; skip the arithmetic for those runs.
        if (@reduce(.Or, sa) == 0) continue;
        if (@reduce(.And, sa) == 0xFF) {
            dst[i..][0..lanes].* = s;
            continue;
        }
        const d: V = dst[i..][0..lanes].*;
        dst[i..][0..lanes].* = overVec(s, d, is_ink);
    }
    while (i < dst.len) : (i += 1) dst[i] = if (is_ink) ink(src[i], dst[i]) else over(src[i], dst[i]);
}

inline fn overVec(s: V, d: V, is_ink: bool) V {
    const ff: V = @splat(0xFF);
    const sh8: @Vector(lanes, u5) = @splat(8);
    const sh24: @Vector(lanes, u5) = @splat(24);
    const sa = s >> sh24;
    const inv = ff - sa;
    var out: V = @splat(0);
    inline for ([_]u5{ 0, 8, 16, 24 }) |sh| {
        const shift: @Vector(lanes, u5) = @splat(sh);
        const sc = (s >> shift) & ff;
        const t = ((d >> shift) & ff) * inv + @as(V, @splat(128));
        const v: V = @min(sc + ((t + (t >> sh8)) >> sh8), ff);
        out |= v << shift;
    }
    const zero: V = @splat(0);
    if (is_ink) out |= @as(V, @splat(0xFF000000));
    out = @select(u32, sa == ff, if (is_ink) s | @as(V, @splat(0xFF000000)) else s, out);
    return @select(u32, sa == zero, d, out);
}

pub const TestAccess = struct {
    pub const over = @import("retained_card.zig").over;
    pub const ink = @import("retained_card.zig").ink;
    pub const blendRow = @import("retained_card.zig").blendRow;
};

/// Ink: premultiplied source-over on rgb, alpha opaque wherever the source has coverage.
/// Valid only for ink drawn in opaque colours, as straight-alpha text onto the card would be.
inline fn ink(s: u32, d: u32) u32 {
    if (s >> 24 == 0) return d;
    return over(s, d) | 0xFF000000;
}

/// Wyhash over a tuple of ints, bools, enums, floats and slices of them.
pub fn keyOf(parts: anytype) u64 {
    var h = std.hash.Wyhash.init(0);
    inline for (parts) |part| hashPart(&h, part);
    return h.final();
}

fn hashPart(h: *std.hash.Wyhash, part: anytype) void {
    const T = @TypeOf(part);
    switch (@typeInfo(T)) {
        .int, .comptime_int => {
            const info = @typeInfo(T);
            const v: u64 = if (T == comptime_int)
                @as(u64, @bitCast(@as(i64, part)))
            else if (info.int.signedness == .signed)
                @bitCast(@as(i64, part))
            else
                @as(u64, part);
            h.update(std.mem.asBytes(&v));
        },
        .bool => h.update(&.{@intFromBool(part)}),
        .@"enum" => hashPart(h, @intFromEnum(part)),
        .float => {
            const v: u64 = @bitCast(@as(f64, part));
            h.update(std.mem.asBytes(&v));
        },
        .pointer => |ptr| switch (ptr.size) {
            .slice => {
                const len: u64 = part.len;
                h.update(std.mem.asBytes(&len));
                h.update(std.mem.sliceAsBytes(part));
            },
            .one => switch (@typeInfo(ptr.child)) {
                .array => hashPart(h, @as([]const std.meta.Elem(ptr.child), part)),
                else => @compileError("keyOf: unsupported pointer " ++ @typeName(T)),
            },
            else => @compileError("keyOf: unsupported pointer " ++ @typeName(T)),
        },
        .array => hashPart(h, &part),
        else => @compileError("keyOf: unsupported type " ++ @typeName(T)),
    }
}
