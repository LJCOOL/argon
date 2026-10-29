//! Loads and caches scaled launcher artwork.

const std = @import("std");
const clock = @import("clock");
const log = @import("log");
const builtin = @import("builtin");
const device = @import("device");
const display_memory = device.DisplayMemory;

const c = @cImport({
    @cInclude("stb_image.h");
});

/// Sets selected artwork width in pixels.
pub const CARD_SEL_W: u32 = 360;

/// Sets selected artwork height in pixels.
pub const CARD_SEL_H: u32 = 360;
/// Sets unscaled artwork width in pixels.
pub const BASE_CARD_W: u32 = 180;
/// Sets unscaled artwork height in pixels.
pub const BASE_CARD_H: u32 = 180;

/// Describes decoded cover dimensions and one full cache window budget.
pub const Target = struct {
    width: u32,
    height: u32,
    bytes_per_source: usize,
    window_budget: usize,
};

/// The decoded source covers the largest card the device can offer.
pub fn targetForScale(scale: u8) Target {
    const width = BASE_CARD_W * @as(u32, scale);
    const height = BASE_CARD_H * @as(u32, scale);
    const bytes = @as(usize, width) * height * 4;
    return .{ .width = width, .height = height, .bytes_per_source = bytes, .window_budget = bytes * CACHE_SIZE };
}

/// Sets artwork cache radius around selection.
pub const CACHE_RADIUS: usize = 12;

/// Sets artwork cache window size.
pub const CACHE_SIZE: usize = CACHE_RADIUS * 2 + 1;

/// Distinguishes unresolved, deferred, and confirmed missing artwork.
pub const ArtStatus = enum { none, deferred, missing };

/// Owns CPU-readable artwork and its optional physically contiguous backing.
pub const ArtSource = struct {
    allocator: std.mem.Allocator,
    pixels: []u8,
    byte_len: usize,
    width: u32,
    height: u32,
    stride_bytes: u32,
    mma: ?display_memory.Buffer = null,
    references: std.atomic.Value(u32) = .init(1),
    dirty: std.atomic.Value(bool) = .init(true),

    /// Keeps this source alive for another owner.
    pub fn retain(self: *ArtSource) void {
        const previous = self.references.fetchAdd(1, .monotonic);
        std.debug.assert(previous > 0);
    }

    /// Releases one owner and frees storage after the final reference.
    pub fn release(self: *ArtSource) void {
        const previous = self.references.fetchSub(1, .acq_rel);
        std.debug.assert(previous > 0);
        if (previous != 1) return;
        if (self.mma) |*buffer| {
            display_memory.free(buffer);
        } else {
            self.allocator.free(self.pixels);
        }
        self.allocator.destroy(self);
    }

    /// Moves pixels into graphics memory; returns false when allocation or graphics availability prevents promotion.
    pub fn promoteToMma(self: *ArtSource) bool {
        if (self.mma != null) return true;
        if (!display_memory.isOpen() or self.byte_len > std.math.maxInt(u32)) return false;
        var buffer = display_memory.alloc(@intCast(self.byte_len)) orelse return false;
        @memcpy(buffer.vadd[0..self.byte_len], self.pixels);
        self.allocator.free(self.pixels);
        self.pixels = buffer.vadd[0..self.byte_len];
        self.mma = buffer;
        self.dirty.store(true, .release);
        return true;
    }

    /// Moves pixels into heap storage; preserves graphics storage if heap allocation fails.
    pub fn demoteToHeap(self: *ArtSource) bool {
        var buffer = self.mma orelse return true;
        const heap_pixels = self.allocator.alloc(u8, self.byte_len) catch return false;
        @memcpy(heap_pixels, self.pixels);
        display_memory.free(&buffer);
        self.mma = null;
        self.pixels = heap_pixels;
        self.dirty.store(false, .release);
        return true;
    }

    /// Returns the graphics address when this source owns graphics memory.
    pub fn physicalAddress(self: *const ArtSource) ?u64 {
        if (self.mma) |buffer| return buffer.padd;
        return null;
    }

    /// Flushes dirty graphics pixels once; returns false when graphics storage is unavailable.
    pub fn flushForGfx(self: *ArtSource) bool {
        const buffer = self.mma orelse return false;
        if (!display_memory.isOpen()) return false;
        if (self.dirty.swap(false, .acq_rel)) {
            display_memory.flush(&buffer, @intCast(self.byte_len));
        }
        return true;
    }
};

/// Stores one artwork entry and ownership.
pub const ArtEntry = struct {
    rom_index: usize = 0,
    source: ?*ArtSource = null,
    status: ArtStatus = .none,
    width: u32 = 0,
    height: u32 = 0,
    loaded: bool = false,
    path: [512:0]u8 = std.mem.zeroes([512:0]u8),
    path_valid: bool = false,
};

/// Caches decoded artwork for nearby ROMs.
pub const ArtCache = struct {
    entries: [CACHE_SIZE]ArtEntry,
    allocator: std.mem.Allocator,
    target: Target = targetForScale(2),
    mma_source_mode: bool = false,
    decode_count: std.atomic.Value(u32) = .init(0),

    /// Creates an empty cache for scale two using the supplied allocator.
    pub fn init(allocator: std.mem.Allocator) ArtCache {
        return .{ .entries = std.mem.zeroes([CACHE_SIZE]ArtEntry), .allocator = allocator };
    }

    /// Creates an empty cache with artwork sized for the supplied UI scale.
    pub fn initForScale(allocator: std.mem.Allocator, scale: u8) ArtCache {
        var cache = init(allocator);
        cache.target = targetForScale(scale);
        return cache;
    }

    /// Releases all source references owned by this cache.
    pub fn deinit(self: *ArtCache) void {
        for (&self.entries) |*entry| {
            releaseEntry(entry);
        }
    }

    /// Releases entries marked owned while preserving all other entries.
    pub fn freeOwned(self: *ArtCache, owned: *const [CACHE_SIZE]bool) void {
        for (&self.entries, 0..) |*entry, slot| {
            if (owned[slot]) releaseEntry(entry);
        }
    }

    /// Returns cached pixels only when both the ROM index and path match.
    pub fn getPixels(self: *const ArtCache, rom_index: usize, file_path: []const u8) ?[]const u8 {
        const entry = self.findEntry(rom_index, file_path) orelse return null;
        const source = entry.source orelse return null;
        return source.pixels;
    }

    /// Returns a borrowed source only when both the ROM index and path match.
    pub fn getSource(self: *const ArtCache, rom_index: usize, file_path: []const u8) ?*ArtSource {
        const entry = self.findEntry(rom_index, file_path) orelse return null;
        return entry.source;
    }

    /// Reports whether the cache resolved this ROM to art or a confirmed miss.
    pub fn isResolved(self: *const ArtCache, rom_index: usize, file_path: []const u8) bool {
        const entry = self.findEntry(rom_index, file_path) orelse return false;
        return entry.source != null or entry.status == .missing;
    }

    /// Returns decoded dimensions for a cached ROM, or zeros when unavailable.
    pub fn getDimensions(self: *const ArtCache, rom_index: usize) struct { w: u32, h: u32 } {
        for (&self.entries) |*entry| {
            if (entry.source != null and entry.rom_index == rom_index) return .{ .w = entry.width, .h = entry.height };
        }
        return .{ .w = 0, .h = 0 };
    }

    /// Records unavailable artwork in an empty slot without allocating pixels.
    pub fn installUnavailable(
        self: *ArtCache,
        slot: *ArtEntry,
        rom_index: usize,
        file_path: []const u8,
        status: ArtStatus,
    ) void {
        _ = self;
        slot.* = makeEntry(rom_index, file_path);
        slot.status = status;
    }

    /// Copies an entry into an empty slot and retains its source.
    pub fn cloneEntry(self: *ArtCache, slot: *ArtEntry, source: *const ArtEntry) void {
        _ = self;
        slot.* = source.*;
        if (slot.source) |art_source| art_source.retain();
    }

    /// Decodes the first available cover candidate into an empty slot at the cache target size.
    pub fn loadArt(self: *ArtCache, slot: *ArtEntry, rom_index: usize, file_path: []const u8) void {
        _ = self.decode_count.fetchAdd(1, .monotonic);
        slot.* = makeEntry(rom_index, file_path);

        var path_buf: [512]u8 = undefined;
        var w: c_int = 0;
        var h: c_int = 0;
        var ch: c_int = 0;
        var data: [*c]u8 = null;
        var candidate: usize = 0;
        while (data == null) : (candidate += 1) {
            const art_path = artCandidate(&path_buf, file_path, candidate) orelse break;
            data = c.stbi_load(art_path.ptr, &w, &h, &ch, 4);
        }
        if (data == null) return;

        const pixel_count: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
        var i: usize = 0;
        while (i < pixel_count) : (i += 1) {
            const base = i * 4;
            const r = data[base];
            data[base] = data[base + 2];
            data[base + 2] = r;
        }

        const scaled = scaleImageContained(self.allocator, data, @intCast(w), @intCast(h), self.target.width, self.target.height) catch {
            c.stbi_image_free(data);
            return;
        };
        c.stbi_image_free(data);
        const source = self.createSource(scaled, self.target.width, self.target.height) orelse return;
        slot.source = source;
        slot.width = self.target.width;
        slot.height = self.target.height;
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
// Playlists inside bundles share the bundle's browse cover, checked before playlist-named art.
fn artCandidate(buf: []u8, file_path: []const u8, index: usize) ?[:0]const u8 {
    const basename = std.fs.path.basename(file_path);
    const dot_pos = std.mem.lastIndexOfScalar(u8, basename, '.') orelse basename.len;
    const directory = file_path[0 .. file_path.len - basename.len];
    const is_playlist = std.ascii.eqlIgnoreCase(basename[dot_pos..], ".m3u");
    const bundle = std.mem.trimEnd(u8, directory, "/");
    const bundle_name = std.fs.path.basename(bundle);
    const has_bundle = is_playlist and bundle_name.len > 0;
    const offset: usize = if (has_bundle) 2 else 0;
    if (index < offset) {
        const parent = bundle[0 .. bundle.len - bundle_name.len];
        const subdirectory = if (index == 0) "Imgs/" else "";
        return std.fmt.bufPrintZ(buf, "{s}{s}{s}.png", .{ parent, subdirectory, bundle_name }) catch null;
    }
    if (index - offset >= 2) return null;
    const subdirectory = if (index == offset) "Imgs/" else "";
    return std.fmt.bufPrintZ(buf, "{s}{s}{s}.png", .{ directory, subdirectory, basename[0..dot_pos] }) catch null;
}

pub fn monotonicNs() i64 {
    return clock.monotonicNsSigned();
}

/// Scales RGBA pixels into allocated output stored in panel order.
pub fn scaleImage(
    allocator: std.mem.Allocator,
    src: [*]u8,
    src_w: u32,
    src_h: u32,
    dst_w: u32,
    dst_h: u32,
) ![]u8 {
    return scaleImageFor(device.config.panel_orientation, allocator, src, src_w, src_h, dst_w, dst_h);
}

fn scaleImageFor(
    comptime panel: device.PanelOrientation,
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

            const out = device.panel_order.point(panel, dx, dy, dst_w, dst_h);
            const di = (@as(usize, out.y) * dst_w + out.x) * 4;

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

/// Fits artwork into the card source without changing its aspect ratio.
pub fn scaleImageContained(allocator: std.mem.Allocator, src: [*]u8, src_w: u32, src_h: u32, dst_w: u32, dst_h: u32) ![]u8 {
    if (src_w == 0 or src_h == 0 or dst_w == 0 or dst_h == 0) return error.InvalidDimensions;
    const fit_w: u32 = if (@as(u64, src_w) * dst_h > @as(u64, src_h) * dst_w)
        dst_w
    else
        @max(1, @as(u32, @intCast(@as(u64, src_w) * dst_h / src_h)));
    const fit_h: u32 = if (fit_w == dst_w)
        @max(1, @as(u32, @intCast(@as(u64, src_h) * dst_w / src_w)))
    else
        dst_h;
    if (fit_w == dst_w and fit_h == dst_h) return scaleImage(allocator, src, src_w, src_h, dst_w, dst_h);
    const fitted = try scaleImage(allocator, src, src_w, src_h, fit_w, fit_h);
    defer allocator.free(fitted);
    const output = try allocator.alloc(u8, @as(usize, dst_w) * dst_h * 4);
    @memset(output, 0);
    const left = (dst_w - fit_w) / 2;
    const top = (dst_h - fit_h) / 2;
    for (0..fit_h) |row| {
        const to = ((@as(usize, top) + row) * dst_w + left) * 4;
        const from = row * @as(usize, fit_w) * 4;
        @memcpy(output[to..][0 .. @as(usize, fit_w) * 4], fitted[from..][0 .. @as(usize, fit_w) * 4]);
    }
    return output;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (builtin.is_test) struct {
    /// Names the panel orientation type used by order-aware helpers.
    pub const PanelOrientation = device.PanelOrientation;
    /// Provides the original declaration for regression tests.
    pub const scaleImageFor = ModuleTestOwner.scaleImageFor;
    /// Provides the original declaration for regression tests.
    pub const artCandidate = ModuleTestOwner.artCandidate;
} else struct {};
