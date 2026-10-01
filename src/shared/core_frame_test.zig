//! Exercises core frame behavior and regression cases.

const subject = @import("core_frame.zig");
const PixelFormat = subject.PixelFormat;
const decode = subject.decode;
const decodeView = subject.decodeView;
const encode = subject.encode;
const std = @import("std");

test "frame record round trips packed RGB565 pixels" {
    const source = [_]u8{ 0x34, 0x12, 0xcd, 0xab };
    const encoded = try encode(std.testing.allocator, .{
        .width = 2,
        .height = 1,
        .format = .rgb565,
        .pixels = &source,
    });
    defer std.testing.allocator.free(encoded);

    const decoded = try decodeView(encoded, 8, 8);
    try std.testing.expectEqual(@as(u32, 2), decoded.width);
    try std.testing.expectEqual(@as(u32, 1), decoded.height);
    try std.testing.expectEqual(PixelFormat.rgb565, decoded.format);
    try std.testing.expectEqualSlices(u8, &source, decoded.pixels);
}

test "frame record round trips packed XRGB8888 pixels" {
    const source = [_]u8{ 0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00 };
    const encoded = try encode(std.testing.allocator, .{
        .width = 2,
        .height = 1,
        .format = .xrgb8888,
        .pixels = &source,
    });
    defer std.testing.allocator.free(encoded);

    var owned = try decode(std.testing.allocator, encoded, 8, 8);
    defer owned.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 2), owned.width);
    try std.testing.expectEqual(@as(u32, 1), owned.height);
    try std.testing.expectEqual(PixelFormat.xrgb8888, owned.format);
    try std.testing.expectEqualSlices(u8, &source, owned.pixels);
}

test "frame record rejects malformed metadata and lengths" {
    const encoded = try encode(std.testing.allocator, .{
        .width = 1,
        .height = 1,
        .format = .rgb565,
        .pixels = &[_]u8{ 0x34, 0x12 },
    });
    defer std.testing.allocator.free(encoded);

    var malformed = try std.testing.allocator.dupe(u8, encoded);
    defer std.testing.allocator.free(malformed);
    malformed[7] = 1;
    try std.testing.expectError(error.InvalidReservedByte, decodeView(malformed, 8, 8));

    @memcpy(malformed, encoded);
    malformed[6] = 3;
    try std.testing.expectError(error.UnsupportedPixelFormat, decodeView(malformed, 8, 8));

    try std.testing.expectError(error.InvalidRecordLength, decodeView(encoded[0 .. encoded.len - 1], 8, 8));

    try std.testing.expectError(error.PayloadLengthMismatch, encode(std.testing.allocator, .{
        .width = 1,
        .height = 1,
        .format = .rgb565,
        .pixels = &[_]u8{0x34},
    }));
}
