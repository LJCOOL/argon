//! Retained-piece card compositor. Each drawn piece of a menu card (chrome,
//! rows, selection bar) keeps its own premultiplied ARGB bitmap; the card tile
//! is assembled by copy and source-over blend, so unchanged pieces are never
//! redrawn.

const std = @import("std");

pub const Rect = struct { x: u32, y: u32, w: u32, h: u32 };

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
        dirty: bool = true,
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
            self.dirty = true;
        }

        /// Returns a zeroed buffer to redraw into when `key` or the size of
        /// `rect` differs from what is stored; null when the kept bitmap is
        /// still valid (or, on allocation failure, when none could be made;
        /// the piece stays invalid and is retried on the next call).
        pub fn piece(self: *Self, id: PieceId, rect: Rect, key: u64) ?[]u32 {
            const p = self.at(id);
            if (p.x != rect.x or p.y != rect.y or !p.shown) self.dirty = true;
            p.x = rect.x;
            p.y = rect.y;
            p.shown = true;
            if (p.valid and p.key == key and p.w == rect.w and p.h == rect.h) return null;

            const n = @as(usize, rect.w) * rect.h;
            if (p.buf.len != n) {
                if (p.buf.len != 0) self.allocator.free(p.buf);
                p.buf = &.{};
                p.valid = false;
                if (n != 0) {
                    p.buf = self.allocator.alloc(u32, n) catch {
                        // Drop the stale bitmap from the tile; retried next call.
                        self.dirty = true;
                        return null;
                    };
                }
            }
            @memset(p.buf, 0);
            p.w = rect.w;
            p.h = rect.h;
            p.key = key;
            p.valid = true;
            self.dirty = true;
            self.redraws += 1;
            return p.buf;
        }

        pub fn place(self: *Self, id: PieceId, x: u32, y: u32) void {
            const p = self.at(id);
            if (p.x == x and p.y == y) return;
            p.x = x;
            p.y = y;
            if (p.shown) self.dirty = true;
        }

        /// Selects ink blending for a piece: matches straight-alpha text drawn
        /// directly onto the card, which leaves touched pixels opaque.
        pub fn setInk(self: *Self, id: PieceId, on: bool) void {
            const p = self.at(id);
            if (p.ink == on) return;
            p.ink = on;
            if (p.shown) self.dirty = true;
        }

        pub fn hide(self: *Self, id: PieceId) void {
            const p = self.at(id);
            if (!p.shown) return;
            p.shown = false;
            self.dirty = true;
        }

        /// Assembles chrome, bar, then rows into `tile` when anything changed.
        /// Returns true if `tile` was written.
        pub fn assemble(self: *Self, tile: []u32) bool {
            if (!self.dirty) return false;
            self.dirty = false;
            std.debug.assert(tile.len >= @as(usize, self.width) * self.height);

            const chrome = &self.pieces[@intFromEnum(PieceId.chrome)];
            const covers = chrome.shown and chrome.valid and chrome.x == 0 and chrome.y == 0 and
                chrome.w >= self.width and chrome.h >= self.height;
            if (!covers) @memset(tile[0 .. @as(usize, self.width) * self.height], 0);

            if (chrome.shown and chrome.valid) self.blit(tile, chrome, .copy);
            const bar = &self.pieces[@intFromEnum(PieceId.bar)];
            if (bar.shown and bar.valid) self.blit(tile, bar, if (bar.ink) .ink else .over);
            for (self.pieces[first_row..]) |*p| {
                if (p.shown and p.valid) self.blit(tile, p, if (p.ink) .ink else .over);
            }
            return true;
        }

        fn blit(self: *Self, tile: []u32, p: *const Piece, mode: Blend) void {
            if (p.x >= self.width or p.y >= self.height) return;
            const w = @min(p.w, self.width - p.x);
            const h = @min(p.h, self.height - p.y);
            var row: u32 = 0;
            while (row < h) : (row += 1) {
                const src = p.buf[@as(usize, row) * p.w ..][0..w];
                const dst = tile[@as(usize, p.y + row) * self.width + p.x ..][0..w];
                switch (mode) {
                    .copy => @memcpy(dst, src),
                    .over => for (dst, src) |*d, s| {
                        d.* = over(s, d.*);
                    },
                    .ink => for (dst, src) |*d, s| {
                        d.* = ink(s, d.*);
                    },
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
