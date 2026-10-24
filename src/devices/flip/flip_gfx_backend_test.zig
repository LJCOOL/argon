//! Tests shared MI GFX geometry and ABI contracts without device libraries.

const std = @import("std");
const flip_gfx = @import("flip_gfx_backend");

test "full-screen ARGB8888 geometry uses the launcher stride" {
    try std.testing.expectEqual(@as(?u32, 3008), flip_gfx.strideBytes(4, 752));
    try std.testing.expectEqual(@as(?u32, 1_687_552), flip_gfx.allocationBytes(1_684_480));
}

test "1024x768 layout physical surface validates against device independent limits" {
    const large = flip_gfx.Surface{ .padd = 0x1000, .width = 1024, .height = 768, .stride_bytes = 4096, .format = .argb8888 };
    try std.testing.expect(flip_gfx.isValidSurfaceForDisplay(large, 3_145_728, 1024, 768));
    try std.testing.expect(!flip_gfx.isValidSurfaceForDisplay(large, 3_145_728, 752, 560));
}

test "cache flush range is aligned and bounded by the allocation" {
    try std.testing.expectEqual(@as(u32, 1_687_552), flip_gfx.alignedFlushBytes(1_687_552, 1_684_480));
    try std.testing.expectEqual(@as(u32, 1_687_552), flip_gfx.alignedFlushBytes(1_687_552, 2_000_000));
    try std.testing.expectEqual(@as(u32, 0), flip_gfx.alignedFlushBytes(1_687_552, 0));
}

test "physical page arithmetic stays 64 bit" {
    try std.testing.expectEqual(
        @as(u64, 0x1_0000_0000) + @as(u64, 2) * 560 * 3008,
        flip_gfx.pagePhysicalAddress(0x1_0000_0000, 2, 560, 3008),
    );
}

test "surface validation rejects bad alignment and capacity" {
    const valid = flip_gfx.Surface{
        .padd = 0x1000,
        .width = 752,
        .height = 560,
        .stride_bytes = 3008,
        .format = .argb8888,
    };
    try std.testing.expect(flip_gfx.isValidSurface(valid, 1_687_552));
    try std.testing.expect(!flip_gfx.isValidSurface(.{
        .padd = 0x1001,
        .width = valid.width,
        .height = valid.height,
        .stride_bytes = valid.stride_bytes,
        .format = valid.format,
    }, 1_687_552));
    try std.testing.expect(!flip_gfx.isValidSurface(valid, 1_684_480));
}

test "ABI rotation retains the 180-degree value" {
    try std.testing.expectEqual(@as(i32, 2), @intFromEnum(flip_gfx.Rotation.rotate_180));
}

test {
    _ = @import("testing/flip_gfx_backend/implementation_test.zig");
}
