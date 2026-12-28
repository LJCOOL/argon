//! Exercises background cache behavior and regression cases.

const subject = @import("background_cache.zig");
const BackgroundCache = subject.BackgroundCache;
const std = @import("std");
const z2d = subject.TestAccess.z2d;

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
