//! Reuses the logical launcher background as a full-screen hardware source.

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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
