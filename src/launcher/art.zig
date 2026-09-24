//! Loads and caches scaled launcher artwork.

const std = @import("std");
const log = @import("log");
const builtin = @import("builtin");
const linux = std.os.linux;
const mi_gfx_backend = @import("mi_gfx_backend");

const c = @cImport({
    @cInclude("stb_image.h");
});

/// Sets selected artwork width in pixels.
pub const CARD_SEL_W: u32 = 240;

/// Sets selected artwork height in pixels.
pub const CARD_SEL_H: u32 = 360;

/// Sets artwork cache radius around selection.
pub const CACHE_RADIUS: usize = 3;

/// Sets artwork cache window size.
pub const CACHE_SIZE: usize = CACHE_RADIUS * 2 + 1;

/// Identifies the theme colors used to render a placeholder.
pub const PlaceholderPalette = struct {
    background: u32,
    foreground: u32,
    accent: u32,

    pub fn eql(self: PlaceholderPalette, other: PlaceholderPalette) bool {
        return self.background == other.background and self.foreground == other.foreground and self.accent == other.accent;
    }
};

pub const SourceKind = enum { image, placeholder };
pub const PlaceholderState = enum { none, decode_deferred, confirmed_missing };

/// Owns CPU-readable artwork and its optional physically contiguous backing.
pub const ArtSource = struct {
    allocator: std.mem.Allocator,
    pixels: []u8,
    byte_len: usize,
    width: u32,
    height: u32,
    stride_bytes: u32,
    mma: ?mi_gfx_backend.MmaBuffer = null,
    references: std.atomic.Value(u32) = .init(1),
    dirty: std.atomic.Value(bool) = .init(true),

    pub fn retain(self: *ArtSource) void {
        const previous = self.references.fetchAdd(1, .monotonic);
        std.debug.assert(previous > 0);
    }

    pub fn release(self: *ArtSource) void {
        const previous = self.references.fetchSub(1, .acq_rel);
        std.debug.assert(previous > 0);
        if (previous != 1) return;
        if (self.mma) |*buffer| {
            mi_gfx_backend.freeMma(buffer);
        } else {
            self.allocator.free(self.pixels);
        }
        self.allocator.destroy(self);
    }

    pub fn promoteToMma(self: *ArtSource) bool {
        if (self.mma != null) return true;
        if (!mi_gfx_backend.isOpen() or self.byte_len > std.math.maxInt(u32)) return false;
        var buffer = mi_gfx_backend.allocMma(@intCast(self.byte_len)) orelse return false;
        @memcpy(buffer.vadd[0..self.byte_len], self.pixels);
        self.allocator.free(self.pixels);
        self.pixels = buffer.vadd[0..self.byte_len];
        self.mma = buffer;
        self.dirty.store(true, .release);
        return true;
    }

    pub fn demoteToHeap(self: *ArtSource) bool {
        var buffer = self.mma orelse return true;
        const heap_pixels = self.allocator.alloc(u8, self.byte_len) catch return false;
        @memcpy(heap_pixels, self.pixels);
        mi_gfx_backend.freeMma(&buffer);
        self.mma = null;
        self.pixels = heap_pixels;
        self.dirty.store(false, .release);
        return true;
    }

    pub fn physicalAddress(self: *const ArtSource) ?u64 {
        if (self.mma) |buffer| return buffer.padd;
        return null;
    }

    pub fn flushForGfx(self: *ArtSource) bool {
        const buffer = self.mma orelse return false;
        if (!mi_gfx_backend.isOpen()) return false;
        if (self.dirty.swap(false, .acq_rel)) {
            mi_gfx_backend.flushMma(&buffer, @intCast(self.byte_len));
        }
        return true;
    }
};

/// Stores one artwork entry and ownership.
pub const ArtEntry = struct {
    rom_index: usize = 0,
    source: ?*ArtSource = null,
    source_kind: SourceKind = .image,
    placeholder_state: PlaceholderState = .none,
    placeholder_palette: ?PlaceholderPalette = null,
    placeholder_name: [256:0]u8 = std.mem.zeroes([256:0]u8),
    width: u32 = 0,
    height: u32 = 0,
    loaded: bool = false,
    path: [512:0]u8 = std.mem.zeroes([512:0]u8),
    path_valid: bool = false,
};

pub const ArtCardSource = struct {
    source: *ArtSource,
    kind: SourceKind,
};

/// Caches decoded artwork for nearby ROMs.
pub const ArtCache = struct {
    entries: [CACHE_SIZE]ArtEntry,
    allocator: std.mem.Allocator,
    mma_source_mode: bool = false,
    decode_count: std.atomic.Value(u32) = .init(0),

    pub fn init(allocator: std.mem.Allocator) ArtCache {
        return .{ .entries = std.mem.zeroes([CACHE_SIZE]ArtEntry), .allocator = allocator };
    }

    pub fn deinit(self: *ArtCache) void {
        for (&self.entries) |*entry| {
            releaseEntry(entry);
        }
    }

    pub fn freeOwned(self: *ArtCache, owned: *const [CACHE_SIZE]bool) void {
        _ = self;
        for (&self.entries, 0..) |*entry, slot| {
            if (owned[slot]) releaseEntry(entry);
        }
    }

    pub fn getPixels(self: *const ArtCache, rom_index: usize, file_path: []const u8) ?[]const u8 {
        const entry = self.findEntry(rom_index, file_path) orelse return null;
        if (entry.source_kind != .image) return null;
        const source = entry.source orelse return null;
        return source.pixels;
    }

    pub fn getCardSource(
        self: *const ArtCache,
        rom_index: usize,
        file_path: []const u8,
        allow_placeholder: bool,
        palette: PlaceholderPalette,
    ) ?*ArtSource {
        const card = self.getCardSourceInfo(rom_index, file_path, allow_placeholder, palette) orelse return null;
        return card.source;
    }

    pub fn getCardSourceInfo(
        self: *const ArtCache,
        rom_index: usize,
        file_path: []const u8,
        allow_placeholder: bool,
        palette: PlaceholderPalette,
    ) ?ArtCardSource {
        const entry = self.findEntry(rom_index, file_path) orelse return null;
        const source = entry.source orelse return null;
        if (entry.source_kind == .image) return .{ .source = source, .kind = .image };
        if (entry.placeholder_palette == null or !entry.placeholder_palette.?.eql(palette)) return null;
        if (allow_placeholder or entry.placeholder_state == .confirmed_missing) return .{ .source = source, .kind = .placeholder };
        return null;
    }

    pub fn hasEntry(self: *const ArtCache, rom_index: usize, file_path: []const u8) bool {
        const entry = self.findEntry(rom_index, file_path) orelse return false;
        return entry.placeholder_state != .decode_deferred;
    }

    pub fn getDimensions(self: *const ArtCache, rom_index: usize) struct { w: u32, h: u32 } {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.rom_index == rom_index) return .{ .w = entry.width, .h = entry.height };
        }
        return .{ .w = 0, .h = 0 };
    }

    pub fn installPlaceholder(
        self: *ArtCache,
        slot: *ArtEntry,
        rom_index: usize,
        file_path: []const u8,
        display_name: []const u8,
        pixels: []const u8,
        palette: PlaceholderPalette,
        state: PlaceholderState,
    ) void {
        slot.* = makeEntry(rom_index, file_path);
        slot.source_kind = .placeholder;
        slot.placeholder_state = state;
        slot.placeholder_palette = palette;
        const name_len = @min(display_name.len, 255);
        @memcpy(slot.placeholder_name[0..name_len], display_name[0..name_len]);
        slot.placeholder_name[name_len] = 0;
        const owned_pixels = self.allocator.dupe(u8, pixels) catch {
            return;
        };
        const source = self.createSource(owned_pixels, CARD_SEL_W, CARD_SEL_H) orelse {
            return;
        };
        slot.source = source;
        slot.width = CARD_SEL_W;
        slot.height = CARD_SEL_H;
        slot.loaded = true;
    }

    pub fn cloneEntry(self: *ArtCache, slot: *ArtEntry, source: *const ArtEntry) void {
        _ = self;
        slot.* = source.*;
        if (slot.source) |art_source| art_source.retain();
    }

    pub fn loadArt(self: *ArtCache, slot: *ArtEntry, rom_index: usize, file_path: []const u8) void {
        _ = self.decode_count.fetchAdd(1, .monotonic);
        slot.* = makeEntry(rom_index, file_path);

        var path_buf: [512]u8 = undefined;
        const dot_pos = std.mem.lastIndexOfScalar(u8, file_path, '.') orelse file_path.len;
        const stem = file_path[0..dot_pos];
        const art_path = std.fmt.bufPrintZ(&path_buf, "{s}.png", .{stem}) catch return;

        var w: c_int = 0;
        var h: c_int = 0;
        var ch: c_int = 0;
        const data = c.stbi_load(art_path.ptr, &w, &h, &ch, 4);
        if (data == null) return;

        const pixel_count: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
        var i: usize = 0;
        while (i < pixel_count) : (i += 1) {
            const base = i * 4;
            const r = data[base];
            data[base] = data[base + 2];
            data[base + 2] = r;
        }

        const scaled = scaleImage(self.allocator, data, @intCast(w), @intCast(h), CARD_SEL_W, CARD_SEL_H) catch {
            c.stbi_image_free(data);
            return;
        };
        c.stbi_image_free(data);
        const source = self.createSource(scaled, CARD_SEL_W, CARD_SEL_H) orelse return;
        slot.source = source;
        slot.source_kind = .image;
        slot.width = CARD_SEL_W;
        slot.height = CARD_SEL_H;
        slot.loaded = true;
    }

    fn createSource(self: *ArtCache, pixels: []u8, width: u32, height: u32) ?*ArtSource {
        const source = self.allocator.create(ArtSource) catch {
            self.allocator.free(pixels);
            return null;
        };
        source.* = .{
            .allocator = self.allocator,
            .pixels = pixels,
            .byte_len = pixels.len,
            .width = width,
            .height = height,
            .stride_bytes = width * 4,
        };
        if (self.mma_source_mode) _ = source.promoteToMma();
        return source;
    }

    fn findEntry(self: *const ArtCache, rom_index: usize, file_path: []const u8) ?*const ArtEntry {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.rom_index == rom_index and entry.path_valid and
                std.mem.eql(u8, std.mem.sliceTo(&entry.path, 0), file_path)) return entry;
        }
        return null;
    }
};

fn makeEntry(rom_index: usize, file_path: []const u8) ArtEntry {
    var entry = ArtEntry{ .rom_index = rom_index, .loaded = true, .path_valid = true };
    const n = @min(file_path.len, 511);
    @memcpy(entry.path[0..n], file_path[0..n]);
    entry.path[n] = 0;
    return entry;
}

fn releaseEntry(entry: *ArtEntry) void {
    if (entry.source) |source| source.release();
    entry.* = std.mem.zeroes(ArtEntry);
}

/// Returns monotonic nanoseconds for animation timing.
pub fn monotonicNs() i64 {
    if (comptime builtin.os.tag == .linux) {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
    }
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}

/// Scales RGBA pixels into allocated output.
pub fn scaleImage(
    allocator: std.mem.Allocator,
    src: [*]u8,
    src_w: u32,
    src_h: u32,
    dst_w: u32,
    dst_h: u32,
) ![]u8 {
    const dst = try allocator.alloc(u8, @as(usize, dst_w) * @as(usize, dst_h) * 4);

    var dy: u32 = 0;
    while (dy < dst_h) : (dy += 1) {
        var dx: u32 = 0;
        while (dx < dst_w) : (dx += 1) {
            const sx_f: f32 = (@as(f32, @floatFromInt(dx)) + 0.5) * @as(f32, @floatFromInt(src_w)) / @as(f32, @floatFromInt(dst_w)) - 0.5;
            const sy_f: f32 = (@as(f32, @floatFromInt(dy)) + 0.5) * @as(f32, @floatFromInt(src_h)) / @as(f32, @floatFromInt(dst_h)) - 0.5;

            const sx0_i: i32 = @max(0, @min(@as(i32, @intFromFloat(@floor(sx_f))), @as(i32, @intCast(src_w)) - 1));
            const sy0_i: i32 = @max(0, @min(@as(i32, @intFromFloat(@floor(sy_f))), @as(i32, @intCast(src_h)) - 1));
            const sx0: u32 = @intCast(sx0_i);
            const sy0: u32 = @intCast(sy0_i);
            const sx1: u32 = @min(sx0 + 1, src_w - 1);
            const sy1: u32 = @min(sy0 + 1, src_h - 1);

            const wx: f32 = sx_f - @floor(sx_f);
            const wy: f32 = sy_f - @floor(sy_f);
            const wx_inv: f32 = 1.0 - wx;
            const wy_inv: f32 = 1.0 - wy;

            const s00 = (sy0 * src_w + sx0) * 4;
            const s10 = (sy0 * src_w + sx1) * 4;
            const s01 = (sy1 * src_w + sx0) * 4;
            const s11 = (sy1 * src_w + sx1) * 4;

            const di = ((dst_h - 1 - dy) * dst_w + (dst_w - 1 - dx)) * 4;

            var ch: u32 = 0;
            while (ch < 4) : (ch += 1) {
                const v00: f32 = @floatFromInt(src[s00 + ch]);
                const v10: f32 = @floatFromInt(src[s10 + ch]);
                const v01: f32 = @floatFromInt(src[s01 + ch]);
                const v11: f32 = @floatFromInt(src[s11 + ch]);
                const interp = v00 * wx_inv * wy_inv +
                    v10 * wx * wy_inv +
                    v01 * wx_inv * wy +
                    v11 * wx * wy;
                dst[di + ch] = @intFromFloat(@round(@min(interp, 255.0)));
            }
        }
    }

    return dst;
}
