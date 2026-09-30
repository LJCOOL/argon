//! Reuses the logical launcher background as a full-screen MI GFX source.

const std = @import("std");
const art = @import("art");
const z2d = @import("z2d");

const Key = struct {
    revision: u64,
    color: u32,
    image_ptr: usize,
    image_len: usize,
};

/// Owns a reusable background source and its rendered-content identity.
pub const BackgroundCache = struct {
    source: *art.ArtSource,
    key: ?Key = null,

    /// Allocates a background source; rejects invalid dimensions and fails if requested MMA storage is unavailable.
    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32, use_mma: bool) !BackgroundCache {
        const pixel_count = try std.math.mul(usize, width, height);
        const byte_count = try std.math.mul(usize, pixel_count, @sizeOf(z2d.pixel.ARGB));
        if (width == 0 or height == 0 or byte_count > std.math.maxInt(u32)) return error.InvalidGeometry;
        const pixels = try allocator.alloc(u8, byte_count);
        const source = allocator.create(art.ArtSource) catch |err| {
            allocator.free(pixels);
            return err;
        };
        source.* = .{
            .allocator = allocator,
            .pixels = pixels,
            .byte_len = byte_count,
            .width = width,
            .height = height,
            .stride_bytes = width * @sizeOf(z2d.pixel.ARGB),
        };
        if (use_mma and !source.promoteToMma()) {
            source.release();
            return error.MmaUnavailable;
        }
        return .{ .source = source };
    }

    /// Releases the owned background source.
    pub fn deinit(self: *BackgroundCache) void {
        self.source.release();
    }

    /// Returns a hit even while pinned. A changed background waits for the source to be free.
    pub fn getSource(self: *BackgroundCache, revision: u64, color: u32, image: ?[]const z2d.pixel.ARGB) ?*art.ArtSource {
        const expected = @as(usize, self.source.width) * self.source.height;
        if (image) |pixels| {
            if (pixels.len != expected) return null;
        }
        const key = Key{
            .revision = revision,
            .color = color,
            .image_ptr = if (image) |pixels| @intFromPtr(pixels.ptr) else 0,
            .image_len = if (image) |pixels| pixels.len else 0,
        };
        if (self.key) |old| {
            if (std.meta.eql(old, key)) return self.source;
        }
        if (self.source.references.load(.acquire) != 1) return null;

        if (image) |pixels| {
            @memcpy(self.source.pixels, std.mem.sliceAsBytes(pixels));
        } else {
            const pixel = z2d.pixel.ARGB{
                .b = @truncate(color),
                .g = @truncate(color >> 8),
                .r = @truncate(color >> 16),
                .a = @truncate(color >> 24),
            };
            const bytes = std.mem.asBytes(&pixel);
            for (0..expected) |index| @memcpy(self.source.pixels[index * 4 ..][0..4], bytes);
        }
        self.source.dirty.store(true, .release);
        self.key = key;
        return self.source;
    }
};

test "background cache reuses exact content and does not overwrite pinned source" {
    var cache = try BackgroundCache.init(std.testing.allocator, 2, 1, false);
    defer cache.deinit();
    const first = cache.getSource(1, 0xff123456, null).?;
    try std.testing.expectEqual(first, cache.getSource(1, 0xff123456, null).?);
    first.retain();
    try std.testing.expect(cache.getSource(1, 0xff654321, null) == null);
    first.release();
    const second = cache.getSource(1, 0xff654321, null).?;
    try std.testing.expectEqual(first, second);
    try std.testing.expectEqualSlices(u8, &.{ 0x21, 0x43, 0x65, 0xff }, second.pixels[0..4]);
}

test "background revision refreshes pixels in the same buffer" {
    var cache = try BackgroundCache.init(std.testing.allocator, 1, 1, false);
    defer cache.deinit();
    var image = [_]z2d.pixel.ARGB{.{ .b = 1, .g = 2, .r = 3, .a = 255 }};
    _ = cache.getSource(1, 0, &image).?;
    image[0].b = 4;
    _ = cache.getSource(2, 0, &image).?;
    try std.testing.expectEqual(@as(u8, 4), cache.source.pixels[0]);
}
