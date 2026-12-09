const std = @import("std");
const rotate = @import("display/rotate.zig");
const panel_order = @import("panel_order.zig");

const W: u32 = 640;
const H: u32 = 480;

fn pattern(allocator: std.mem.Allocator) ![]u32 {
    const src = try allocator.alloc(u32, W * H);
    for (0..H) |y| for (0..W) |x| {
        src[y * W + x] = @intCast(y * W + x);
    };
    return src;
}

const samples = [_][2]u32{ .{ 0, 0 }, .{ 639, 0 }, .{ 0, 479 }, .{ 639, 479 }, .{ 100, 200 }, .{ 321, 17 } };

fn checkQuarterTurn(comptime o: anytype) !void {
    const allocator = std.testing.allocator;
    const src = try pattern(allocator);
    defer allocator.free(src);
    const phys = panel_order.physicalSize(o, W, H);
    const dst = try allocator.alloc(u32, phys.w * phys.h);
    defer allocator.free(dst);
    @memset(dst, 0xdeadbeef);
    rotate.copy(o, src, W, H, dst, phys.w);
    for (samples) |s| {
        const p = panel_order.point(o, s[0], s[1], W, H);
        try std.testing.expectEqual(s[1] * W + s[0], dst[p.y * phys.w + p.x]);
    }
    for (dst, 0..) |v, i| if (v == 0xdeadbeef) {
        std.debug.print("unwritten physical pixel {d}\n", .{i});
        return error.TestUnexpectedResult;
    };
}

test "rotate 90 asymmetric pattern" {
    // Task 2 formula: (x, y) -> (h - 1 - y, x).
    const p = panel_order.point(.rotated_90, 0, 0, W, H);
    try std.testing.expectEqual(@as(u32, 479), p.x);
    try checkQuarterTurn(.rotated_90);
}

test "rotate 270 asymmetric pattern" {
    // Task 2 formula: (x, y) -> (y, w - 1 - x).
    const p = panel_order.point(.rotated_270, 0, 0, W, H);
    try std.testing.expectEqual(@as(u32, 639), p.y);
    try checkQuarterTurn(.rotated_270);
}

test "stride wider than width leaves padding untouched" {
    const allocator = std.testing.allocator;
    const src = try pattern(allocator);
    defer allocator.free(src);
    const stride: u32 = 512;
    const dst = try allocator.alloc(u32, stride * W);
    defer allocator.free(dst);
    @memset(dst, 0xa5a5a5a5);
    rotate.copy(.rotated_90, src, W, H, dst, stride);
    for (0..W) |row| {
        for (H..stride) |col| try std.testing.expectEqual(@as(u32, 0xa5a5a5a5), dst[row * stride + col]);
    }
    const p = panel_order.point(.rotated_90, 321, 17, W, H);
    try std.testing.expectEqual(@as(u32, 17 * W + 321), dst[p.y * stride + p.x]);
}

test "upright and 180 copy with stride" {
    const allocator = std.testing.allocator;
    const src = [_]u32{ 1, 2, 3, 4, 5, 6 };
    var dst = [_]u32{0} ** 8;
    rotate.copy(.upright, &src, 3, 2, &dst, 4);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 0, 4, 5, 6, 0 }, &dst);
    dst = [_]u32{0} ** 8;
    rotate.copy(.rotated_180, &src, 3, 2, &dst, 4);
    try std.testing.expectEqualSlices(u32, &.{ 6, 5, 4, 0, 3, 2, 1, 0 }, &dst);
    _ = allocator;
}

test "panel rows match the one-pass copy for every orientation" {
    const allocator = std.testing.allocator;
    const src = try pattern(allocator);
    defer allocator.free(src);
    inline for (.{ .upright, .rotated_180, .rotated_90, .rotated_270 }) |o| {
        const phys = panel_order.physicalSize(o, W, H);
        const full = try allocator.alloc(u32, phys.w * phys.h);
        defer allocator.free(full);
        rotate.copy(o, src, W, H, full, phys.w);
        const row = try allocator.alloc(u32, phys.w);
        defer allocator.free(row);
        for ([_]u32{ 0, 1, phys.h / 2, phys.h - 1 }) |py| {
            rotate.panelRow(o, src, W, H, py, row);
            try std.testing.expectEqualSlices(u32, full[py * phys.w ..][0..phys.w], row);
        }
    }
}
