//! Tests shared MI GFX geometry and ABI contracts without device libraries.

const std = @import("std");
const mi_gfx = @import("mi_gfx_backend");

test "full-screen ARGB8888 geometry uses the launcher stride" {
    try std.testing.expectEqual(@as(?u32, 3008), mi_gfx.strideBytes(4, 752));
    try std.testing.expectEqual(@as(?u32, 1_687_552), mi_gfx.allocationBytes(1_684_480));
}

test "cache flush range is aligned and bounded by the allocation" {
    try std.testing.expectEqual(@as(u32, 1_687_552), mi_gfx.alignedFlushBytes(1_687_552, 1_684_480));
    try std.testing.expectEqual(@as(u32, 1_687_552), mi_gfx.alignedFlushBytes(1_687_552, 2_000_000));
    try std.testing.expectEqual(@as(u32, 0), mi_gfx.alignedFlushBytes(1_687_552, 0));
}

test "physical page arithmetic stays 64 bit" {
    try std.testing.expectEqual(
        @as(u64, 0x1_0000_0000) + @as(u64, 2) * 560 * 3008,
        mi_gfx.pagePhysicalAddress(0x1_0000_0000, 2, 560, 3008),
    );
}

test "surface validation rejects bad alignment and capacity" {
    const valid = mi_gfx.Surface{
        .padd = 0x1000,
        .width = 752,
        .height = 560,
        .stride_bytes = 3008,
        .format = .argb8888,
    };
    try std.testing.expect(mi_gfx.isValidSurface(valid, 1_687_552));
    try std.testing.expect(!mi_gfx.isValidSurface(.{
        .padd = 0x1001,
        .width = valid.width,
        .height = valid.height,
        .stride_bytes = valid.stride_bytes,
        .format = valid.format,
    }, 1_687_552));
    try std.testing.expect(!mi_gfx.isValidSurface(valid, 1_684_480));
}

test "ABI enums retain nearest and 180-degree values" {
    try std.testing.expectEqual(@as(i32, 2), @intFromEnum(mi_gfx.Rotation.rotate_180));
    try std.testing.expectEqual(@as(i32, 1), @intFromEnum(mi_gfx.Filter.nearest));
}
