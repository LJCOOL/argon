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

test "OSD cache keys cover tile content inputs and reuse exact hits" {
    var cache = try OsdLayerCache.init(std.testing.allocator, false);
    defer cache.deinit();
    const tile_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, @as(usize, osd.STRIP_W) * osd.STRIP_H);
    defer std.testing.allocator.free(tile_pixels);
    @memset(tile_pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const key: Key = .{
        .card_type = .volume,
        .level = 40,
        .background = 0xff101010,
        .foreground = 0xfff0f0f0,
        .accent = 0xffe94560,
    };
    const first = cache.getSource(key, tile_pixels).?;
    try std.testing.expect(cache.getSource(key, tile_pixels).? == first);
    const first_bytes: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(first.pixels);
    const first_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, first_bytes);
    try std.testing.expectEqual(@as(u8, 0), first_pixels[0].a);

    tile_pixels[0] = .{ .b = 8, .g = 8, .r = 8, .a = 8 };
    var changed = key;
    changed.level += 1;
    const refreshed = cache.getSource(changed, tile_pixels).?;
    const refreshed_bytes: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(refreshed.pixels);
    const refreshed_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, refreshed_bytes);
    try std.testing.expectEqual(@as(u8, 255), refreshed_pixels[0].r);
    changed = key;
    changed.foreground ^= 0x00010101;
    tile_pixels[0] = .{ .b = 24, .g = 24, .r = 24, .a = 24 };
    const recolored = cache.getSource(changed, tile_pixels).?;
    const recolored_bytes: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(recolored.pixels);
    const recolored_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, recolored_bytes);
    try std.testing.expectEqual(@as(u8, 255), recolored_pixels[0].r);
}

test "OSD cache uses another source while the previous tile is pinned" {
    var cache = try OsdLayerCache.init(std.testing.allocator, false);
    defer cache.deinit();
    const tile_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, @as(usize, osd.STRIP_W) * osd.STRIP_H);
    defer std.testing.allocator.free(tile_pixels);
    @memset(tile_pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const first_key: Key = .{
        .card_type = .volume,
        .level = 20,
        .background = 0xff000000,
        .foreground = 0xffffffff,
        .accent = 0xff0000ff,
    };
    const first = cache.getSource(first_key, tile_pixels).?;
    first.retain();
    var second_key = first_key;
    second_key.level = 80;
    const second = cache.getSource(second_key, tile_pixels).?;
    try std.testing.expect(second != first);

    second.retain();
    second_key.level = 50;
    try std.testing.expect(cache.getSource(second_key, tile_pixels) == null);
    second.release();
    first.release();
    try std.testing.expect(cache.getSource(second_key, tile_pixels) != null);
}

test "OSD cache converts premultiplied tile channels for MI GFX source-alpha blending" {
    var cache = try OsdLayerCache.init(std.testing.allocator, false);
    defer cache.deinit();
    const tile_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, @as(usize, osd.STRIP_W) * osd.STRIP_H);
    defer std.testing.allocator.free(tile_pixels);
    @memset(tile_pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
    tile_pixels[0] = .{ .b = 16, .g = 32, .r = 64, .a = 128 };

    const key: Key = .{
        .card_type = .volume,
        .level = 50,
        .background = 0xff000000,
        .foreground = 0xffffffff,
        .accent = 0xff0000ff,
    };
    const source = cache.getSource(key, tile_pixels).?;
    const aligned_source: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(source.pixels);
    const output = std.mem.bytesAsSlice(z2d.pixel.ARGB, aligned_source);
    try std.testing.expectEqual(z2d.pixel.ARGB{ .b = 32, .g = 64, .r = 128, .a = 128 }, output[0]);
    try std.testing.expectEqual(z2d.pixel.ARGB{ .b = 0, .g = 0, .r = 0, .a = 0 }, output[1]);
}

test "straight-alpha layer pixels reproduce the CPU strip compositor" {
    const source_pixels = [_]z2d.pixel.ARGB{
        .{ .b = 0, .g = 0, .r = 0, .a = 0 },
        .{ .b = 13, .g = 27, .r = 49, .a = 96 },
        .{ .b = 90, .g = 120, .r = 150, .a = 200 },
        .{ .b = 8, .g = 9, .r = 10, .a = 255 },
    };
    var cached: [source_pixels.len * @sizeOf(z2d.pixel.ARGB)]u8 = undefined;
    copyAsStraightAlpha(&cached, &source_pixels);
    const aligned_cached: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(&cached);
    const straight_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, aligned_cached);
    const destinations = [_]z2d.pixel.ARGB{
        .{ .b = 80, .g = 60, .r = 40, .a = 255 },
        .{ .b = 100, .g = 110, .r = 120, .a = 255 },
        .{ .b = 30, .g = 20, .r = 10, .a = 255 },
        .{ .b = 3, .g = 4, .r = 5, .a = 255 },
    };

    for (source_pixels, straight_pixels, destinations) |premultiplied, straight, destination| {
        const inverse_alpha = 255 - @as(u32, premultiplied.a);
        const expected = z2d.pixel.ARGB{
            .b = @intCast(@as(u32, premultiplied.b) + @as(u32, destination.b) * inverse_alpha / 255),
            .g = @intCast(@as(u32, premultiplied.g) + @as(u32, destination.g) * inverse_alpha / 255),
            .r = @intCast(@as(u32, premultiplied.r) + @as(u32, destination.r) * inverse_alpha / 255),
            .a = 255,
        };
        const gfx_blended = z2d.pixel.ARGB{
            .b = @intCast(@as(u32, straight.b) * premultiplied.a / 255 + @as(u32, destination.b) * inverse_alpha / 255),
            .g = @intCast(@as(u32, straight.g) * premultiplied.a / 255 + @as(u32, destination.g) * inverse_alpha / 255),
            .r = @intCast(@as(u32, straight.r) * premultiplied.a / 255 + @as(u32, destination.r) * inverse_alpha / 255),
            .a = 255,
        };
        try std.testing.expectEqual(expected, gfx_blended);
    }
}
