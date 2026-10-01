//! Exercises osd layer cache behavior and regression cases.

const subject = @import("osd_layer_cache.zig");
const Key = subject.Key;
const OsdLayerCache = subject.OsdLayerCache;
const copyAsStraightAlpha = subject.TestAccess.copyAsStraightAlpha;
const osd = subject.TestAccess.osd;
const std = @import("std");
const z2d = subject.TestAccess.z2d;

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
