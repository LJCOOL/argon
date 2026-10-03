//! Exercises mi gfx behavior and regression cases.

const subject = @import("../../mi_gfx.zig");
const LCD_MASK_STRIDE_BYTES = subject.TestAccess.LCD_MASK_STRIDE_BYTES;
const SCREEN_HEIGHT = subject.TestAccess.SCREEN_HEIGHT;
const STAGING_ALLOC_BYTES = subject.TestAccess.STAGING_ALLOC_BYTES;
const STAGING_MAX_BYTES = subject.TestAccess.STAGING_MAX_BYTES;
const buildLcdMask = subject.TestAccess.buildLcdMask;
const std = @import("std");

fn readLcdPixel(mask: []const u8, x: u32, y: u32) u32 {
    const offset = @as(usize, y) * LCD_MASK_STRIDE_BYTES + @as(usize, x) * 4;
    return std.mem.readInt(u32, mask[offset..][0..4], .little);
}

test "wrapper constants describe the recovered Flip surface" {
    try std.testing.expectEqual(@as(u32, 1_684_480), STAGING_MAX_BYTES);
    try std.testing.expectEqual(@as(u32, 1_687_552), STAGING_ALLOC_BYTES);
}

test "LCD mask follows mapped source groups" {
    const mask_bytes = @as(usize, SCREEN_HEIGHT) * LCD_MASK_STRIDE_BYTES;
    const mask = try std.testing.allocator.alloc(u8, mask_bytes);
    defer std.testing.allocator.free(mask);

    const columns = [_]u32{ 0, 0, 1, 1, 2, 2 };
    const rows = [_]u32{0};
    try std.testing.expect(buildLcdMask(
        mask,
        0,
        0,
        6,
        1,
        columns[0..],
        rows[0..],
        3,
        1,
        6,
        1,
        .none,
    ));

    try std.testing.expectEqual(@as(u32, 0x38000000), readLcdPixel(mask, 0, 0));
    try std.testing.expectEqual(@as(u32, 0x20000000), readLcdPixel(mask, 1, 0));
    try std.testing.expectEqual(@as(u32, 0x20000000), readLcdPixel(mask, 2, 0));
    try std.testing.expectEqual(@as(u32, 0x38000000), readLcdPixel(mask, 4, 0));
    try std.testing.expectEqual(@as(u32, 0), readLcdPixel(mask, 6, 0));
    try std.testing.expectEqual(@as(u32, 0), readLcdPixel(mask, 0, 1));
}

test "rotated LCD mask mirrors source-group boundaries" {
    const mask = try std.testing.allocator.alloc(u8, 2 * LCD_MASK_STRIDE_BYTES);
    defer std.testing.allocator.free(mask);

    const columns = [_]u32{ 0, 0, 1, 1, 2, 2 };
    const rows = [_]u32{ 0, 1 };
    try std.testing.expect(buildLcdMask(
        mask,
        3,
        4,
        6,
        2,
        columns[0..],
        rows[0..],
        3,
        2,
        6,
        2,
        .rotate_180,
    ));

    try std.testing.expectEqual(@as(u32, 0x38000000), readLcdPixel(mask, 5, 1));
    try std.testing.expectEqual(@as(u32, 0x38000000), readLcdPixel(mask, 1, 1));
    try std.testing.expectEqual(@as(u32, 0x20000000), readLcdPixel(mask, 3, 1));
}

test "rotated LCD mask preserves nonuniform reversed LUT boundaries" {
    const mask = try std.testing.allocator.alloc(u8, LCD_MASK_STRIDE_BYTES);
    defer std.testing.allocator.free(mask);

    const columns = [_]u32{ 4, 3, 2, 2, 1, 0, 0 };
    const rows = [_]u32{0};
    try std.testing.expect(buildLcdMask(
        mask,
        3,
        4,
        7,
        1,
        columns[0..],
        rows[0..],
        5,
        1,
        7,
        1,
        .rotate_180,
    ));

    try std.testing.expectEqual(@as(u32, 0x38000000), readLcdPixel(mask, 6, 0));
    try std.testing.expectEqual(@as(u32, 0x33000000), readLcdPixel(mask, 4, 0));
    try std.testing.expectEqual(@as(u32, 0x20000000), readLcdPixel(mask, 1, 0));
}
