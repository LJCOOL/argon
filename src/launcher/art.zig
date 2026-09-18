//! Loads and caches scaled launcher artwork.

const std = @import("std");
const log = @import("log");
const builtin = @import("builtin");
const linux = std.os.linux;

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

/// Stores one artwork entry and ownership.
pub const ArtEntry = struct {
    rom_index: usize,

    pixels: ?[]u8,

    width: u32,
    height: u32,

    loaded: bool,

    path: [512:0]u8,

    path_valid: bool,
};

/// Caches decoded artwork for nearby ROMs.
pub const ArtCache = struct {
    entries: [CACHE_SIZE]ArtEntry,
    allocator: std.mem.Allocator,

    decode_count: std.atomic.Value(u32) = .init(0),

    /// Initializes an empty cache using allocator.
    pub fn init(allocator: std.mem.Allocator) ArtCache {
        return ArtCache{
            .entries = std.mem.zeroes([CACHE_SIZE]ArtEntry),
            .allocator = allocator,
        };
    }

    /// Releases cached pixels and resets entries.
    pub fn deinit(self: *ArtCache) void {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.pixels != null) {
                self.allocator.free(entry.pixels.?);
            }
            entry.* = std.mem.zeroes(ArtEntry);
        }
    }

    /// Releases entries marked owned by caller.
    pub fn freeOwned(self: *ArtCache, owned: *const [CACHE_SIZE]bool) void {
        for (&self.entries, 0..) |*entry, slot| {
            if (owned[slot]) {
                if (entry.loaded and entry.pixels != null) {
                    self.allocator.free(entry.pixels.?);
                }
                entry.* = std.mem.zeroes(ArtEntry);
            }
        }
    }

    /// Returns matching pixels, or null.
    pub fn getPixels(self: *const ArtCache, rom_index: usize, file_path: []const u8) ?[]const u8 {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.rom_index == rom_index and entry.path_valid) {
                if (std.mem.eql(u8, std.mem.sliceTo(&entry.path, 0), file_path)) {
                    return entry.pixels;
                }
            }
        }

        return null;
    }

    /// Reports whether artwork loading completed for the matching ROM path.
    pub fn hasEntry(self: *const ArtCache, rom_index: usize, file_path: []const u8) bool {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.rom_index == rom_index and entry.path_valid and
                std.mem.eql(u8, std.mem.sliceTo(&entry.path, 0), file_path))
            {
                return true;
            }
        }

        return false;
    }

    /// Returns cached dimensions, or zero dimensions.
    pub fn getDimensions(self: *const ArtCache, rom_index: usize) struct { w: u32, h: u32 } {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.rom_index == rom_index) {
                return .{ .w = entry.width, .h = entry.height };
            }
        }
        return .{ .w = 0, .h = 0 };
    }

    /// Loads PNG art; failures leave empty.
    pub fn loadArt(
        self: *ArtCache,
        slot: *ArtEntry,
        rom_index: usize,
        file_path: []const u8,
    ) void {
        _ = self.decode_count.fetchAdd(1, .monotonic);

        const pn = @min(file_path.len, 511);
        slot.path = std.mem.zeroes([512:0]u8);
        @memcpy(slot.path[0..pn], file_path[0..pn]);
        slot.path[pn] = 0;
        slot.path_valid = true;

        var path_buf: [512]u8 = undefined;

        const dot_pos = std.mem.lastIndexOfScalar(u8, file_path, '.') orelse file_path.len;
        const stem = file_path[0..dot_pos];

        const art_path = std.fmt.bufPrintZ(&path_buf, "{s}.png", .{stem}) catch {
            slot.* = .{ .rom_index = rom_index, .pixels = null, .width = 0, .height = 0, .loaded = true, .path = slot.path, .path_valid = true };
            return;
        };

        var w: c_int = 0;
        var h: c_int = 0;
        var ch: c_int = 0;
        const data = c.stbi_load(art_path.ptr, &w, &h, &ch, 4);

        if (data == null) {
            slot.* = .{ .rom_index = rom_index, .pixels = null, .width = 0, .height = 0, .loaded = true, .path = slot.path, .path_valid = true };
            return;
        }

        const pixel_count: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h));

        var i: usize = 0;
        while (i < pixel_count) : (i += 1) {
            const base = i * 4;
            const r = data[base + 0];
            data[base + 0] = data[base + 2];
            data[base + 2] = r;
        }

        const target_w: u32 = CARD_SEL_W;
        const target_h: u32 = CARD_SEL_H;

        const scaled = scaleImage(
            self.allocator,
            data,
            @intCast(w),
            @intCast(h),
            target_w,
            target_h,
        ) catch {
            c.stbi_image_free(data);
            slot.* = .{ .rom_index = rom_index, .pixels = null, .width = 0, .height = 0, .loaded = true, .path = slot.path, .path_valid = true };
            return;
        };

        c.stbi_image_free(data);

        slot.* = .{
            .rom_index = rom_index,
            .pixels = scaled,
            .width = target_w,
            .height = target_h,
            .loaded = true,
            .path = slot.path,
            .path_valid = true,
        };
    }
};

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
