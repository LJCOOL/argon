//! Reuses the rendered launcher OSD strip as an MI GFX blend source.

const std = @import("std");
const art = @import("art");
const osd = @import("osd");
const z2d = @import("z2d");

/// Provides two sources so pinned tiles can coexist with refreshed content.
pub const SOURCE_COUNT: usize = 2;

/// Captures every runtime input used to render an OSD strip tile.
pub const Key = struct {
    card_type: osd.CardType,
    level: u8,
    background: u32,
    foreground: u32,
    accent: u32,

    /// Compares every input that determines rendered tile content.
    pub fn eql(self: Key, other: Key) bool {
        return std.meta.eql(self, other);
    }
};

/// Pairs an owned tile source with its optional rendered-content key.
pub const Entry = struct {
    source: *art.ArtSource,
    key: ?Key = null,
};

/// Owns two immutable-while-pinned sources for OSD tile reuse.
pub const OsdLayerCache = struct {
    allocator: std.mem.Allocator,
    entries: [SOURCE_COUNT]Entry = undefined,

    /// Allocates tile sources; fails if requested MMA storage is unavailable.
    pub fn init(allocator: std.mem.Allocator, use_mma: bool) !OsdLayerCache {
        var cache = OsdLayerCache{ .allocator = allocator };
        var initialized: usize = 0;
        errdefer {
            for (cache.entries[0..initialized]) |entry| entry.source.release();
        }

        const pixel_count = try std.math.mul(usize, osd.STRIP_W, osd.STRIP_H);
        const byte_count = try std.math.mul(usize, pixel_count, @sizeOf(z2d.pixel.ARGB));
        if (byte_count > std.math.maxInt(u32)) return error.InvalidGeometry;

        for (&cache.entries) |*entry| {
            const pixels = try allocator.alloc(u8, byte_count);
            @memset(pixels, 0);
            const source = allocator.create(art.ArtSource) catch |err| {
                allocator.free(pixels);
                return err;
            };
            source.* = .{
                .allocator = allocator,
                .pixels = pixels,
                .byte_len = byte_count,
                .width = osd.STRIP_W,
                .height = osd.STRIP_H,
                .stride_bytes = osd.STRIP_W * @sizeOf(z2d.pixel.ARGB),
            };
            if (use_mma and !source.promoteToMma()) {
                source.release();
                return error.MmaUnavailable;
            }
            entry.* = .{ .source = source };
            initialized += 1;
        }
        return cache;
    }

    /// Releases both owned tile sources.
    pub fn deinit(self: *OsdLayerCache) void {
        for (&self.entries) |entry| entry.source.release();
    }

    /// Returns an exact hit or refreshes an unpinned source from the rendered tile.
    pub fn getSource(
        self: *OsdLayerCache,
        key: Key,
        pixels: []const z2d.pixel.ARGB,
    ) ?*art.ArtSource {
        const expected_pixels = @as(usize, osd.STRIP_W) * @as(usize, osd.STRIP_H);
        if (pixels.len != expected_pixels) return null;

        for (self.entries) |entry| {
            if (entry.key) |cached_key| {
                if (cached_key.eql(key)) return entry.source;
            }
        }

        for (&self.entries) |*entry| {
            if (entry.source.references.load(.acquire) != 1) continue;
            copyAsStraightAlpha(entry.source.pixels, pixels);
            entry.key = key;
            entry.source.dirty.store(true, .release);
            return entry.source;
        }
        return null;
    }
};

fn copyAsStraightAlpha(destination: []u8, pixels: []const z2d.pixel.ARGB) void {
    // The CPU strip compositor expects premultiplied channels. MI GFX's
    // source-alpha blend multiplies channels by alpha, so store straight RGB.
    const bytes = std.mem.sliceAsBytes(pixels);
    std.debug.assert(destination.len == bytes.len);
    const aligned_destination: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(destination);
    const output = std.mem.bytesAsSlice(z2d.pixel.ARGB, aligned_destination);
    for (output, pixels) |*dst, src| {
        if (src.a == 0) {
            dst.* = .{ .b = 0, .g = 0, .r = 0, .a = 0 };
            continue;
        }
        dst.* = .{
            .b = unpremultiply(src.b, src.a),
            .g = unpremultiply(src.g, src.a),
            .r = unpremultiply(src.r, src.a),
            .a = src.a,
        };
    }
}

fn unpremultiply(channel: u8, alpha: u8) u8 {
    const straight = (@as(u32, channel) * 255 + alpha - 1) / alpha;
    return @intCast(@min(straight, 255));
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const copyAsStraightAlpha = ModuleTestOwner.copyAsStraightAlpha;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
