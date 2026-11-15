//! Checks that the Brick rebuilds a layer plan's pixels on the CPU as the display engine shows them.

const std = @import("std");
const lp = @import("brick/layer_plan.zig");
const compose = @import("brick/compose.zig");

const w = 16;
const h = 8;

fn rect(x: u32, y: u32, rw: u32, rh: u32) @import("frame_request.zig").Rect {
    return .{ .x = x, .y = y, .width = rw, .height = rh };
}

fn get(page: []const u8, x: u32, y: u32) u32 {
    return std.mem.readInt(u32, page[(y * w + x) * 4 ..][0..4], .little);
}

fn put(buf: []u8, stride_px: u32, x: u32, y: u32, value: u32) void {
    std.mem.writeInt(u32, buf[(y * stride_px + x) * 4 ..][0..4], value, .little);
}

fn layer(buffer: lp.BufferKind, bw: u32, bh: u32, crop: @import("frame_request.zig").Rect, screen: @import("frame_request.zig").Rect, per_pixel: bool) lp.Layer {
    return .{
        .buffer = buffer,
        .buffer_width = bw,
        .buffer_height = bh,
        .crop = crop,
        .screen = screen,
        .format = if (per_pixel) .argb8888 else .xrgb8888,
        .per_pixel_alpha = per_pixel,
    };
}

const empty: []const u8 = &.{};

fn views(staging: []const u8, osd: []const u8) compose.Views {
    return .{ .staging = staging, .osd = osd, .badge = empty, .overlay = empty, .lcd = empty };
}

fn expectNear(expected: u32, actual: u32) !void {
    var shift: u5 = 0;
    while (true) : (shift += 8) {
        const e: i32 = @intCast((expected >> shift) & 0xff);
        const a: i32 = @intCast((actual >> shift) & 0xff);
        if (@abs(e - a) > 1) {
            std.debug.print("expected 0x{x:0>8}, got 0x{x:0>8}\n", .{ expected, actual });
            return error.TestExpectedApproxEq;
        }
        if (shift == 24) break;
    }
}

test "compose copies a full-screen game layer" {
    var staging: [w * h * 4]u8 = undefined;
    for (0..h) |y| for (0..w) |x| put(&staging, w, @intCast(x), @intCast(y), @intCast(0x00010203 * (x + y * w)));
    var p: lp.Plan = .{};
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, w, h, rect(0, 0, w, h), rect(0, 0, w, h), false);
    var page: [w * h * 4]u8 = undefined;
    try std.testing.expect(compose.composePlan(&page, w, h, p, views(&staging, empty)));
    for (0..h) |y| for (0..w) |x| {
        const expected: u32 = @truncate(0xff000000 | (0x00010203 * (x + y * w)));
        try std.testing.expectEqual(expected | 0xff000000, get(&page, @intCast(x), @intCast(y)));
    };
}

test "compose scales a 2x2 game into a 4x4 rect bilinearly" {
    var staging: [2 * 2 * 4]u8 = undefined;
    put(&staging, 2, 0, 0, 0x00000000);
    put(&staging, 2, 1, 0, 0x00ff0000);
    put(&staging, 2, 0, 1, 0x0000ff00);
    put(&staging, 2, 1, 1, 0x000000ff);
    var p: lp.Plan = .{};
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, 2, 2, rect(0, 0, 2, 2), rect(4, 2, 4, 4), false);
    var page: [w * h * 4]u8 = undefined;
    try std.testing.expect(compose.composePlan(&page, w, h, p, views(&staging, empty)));
    try std.testing.expectEqual(@as(u32, 0xff000000), get(&page, 4, 2));
    try std.testing.expectEqual(@as(u32, 0xffff0000), get(&page, 7, 2));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), get(&page, 4, 5));
    try std.testing.expectEqual(@as(u32, 0xff0000ff), get(&page, 7, 5));
    // Column 1 of 4 samples source x 0.25: a quarter of the way from black to red.
    try expectNear(0xff400000, get(&page, 5, 2));
}

test "compose draws an OSD tile over a scaled game" {
    var staging: [2 * 2 * 4]u8 = @splat(0);
    var osd: [w * 4 * 4]u8 = @splat(0);
    put(&osd, w, 0, 0, 0x80ff0000);
    var p: lp.Plan = .{};
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, 2, 2, rect(0, 0, 2, 2), rect(0, 0, w, h), false);
    p.layers[@intFromEnum(lp.Position.osd)] = layer(.osd, w, 4, rect(0, 0, 2, 1), rect(3, 4, 2, 1), true);
    var page: [w * h * 4]u8 = undefined;
    try std.testing.expect(compose.composePlan(&page, w, h, p, views(&staging, &osd)));
    try expectNear(0xff800000, get(&page, 3, 4));
    try std.testing.expectEqual(@as(u32, 0xff000000), get(&page, 4, 4));
}

test "compose leaves black outside the game rect" {
    var staging: [2 * 2 * 4]u8 = @splat(0xff);
    var page: [w * h * 4]u8 = @splat(0x55);
    var p: lp.Plan = .{};
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, 2, 2, rect(0, 0, 2, 2), rect(4, 2, 4, 4), false);
    try std.testing.expect(compose.composePlan(&page, w, h, p, views(&staging, empty)));
    try std.testing.expectEqual(@as(u32, 0xff000000), get(&page, 0, 0));
    try std.testing.expectEqual(@as(u32, 0xff000000), get(&page, 8, 2));
    try std.testing.expectEqual(@as(u32, 0xffffffff), get(&page, 4, 2));
}

test "compose blends the DS inset at its alpha" {
    // Two stacked 2x2 screens: the top one white, the bottom one red at alpha 0x80.
    var staging: [2 * 4 * 4]u8 = undefined;
    for (0..2) |y| for (0..2) |x| put(&staging, 2, @intCast(x), @intCast(y), 0xffffffff);
    for (2..4) |y| for (0..2) |x| put(&staging, 2, @intCast(x), @intCast(y), 0x80ff0000);
    var p: lp.Plan = .{};
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, 2, 4, rect(0, 0, 2, 2), rect(0, 0, w, h), false);
    p.layers[@intFromEnum(lp.Position.effect)] = layer(.staging, 2, 4, rect(0, 2, 2, 2), rect(8, 4, 8, 4), true);
    var page: [w * h * 4]u8 = undefined;
    try std.testing.expect(compose.composePlan(&page, w, h, p, views(&staging, empty)));
    try std.testing.expectEqual(@as(u32, 0xffffffff), get(&page, 0, 0));
    try expectNear(0xffff7f7f, get(&page, 12, 6));
}

test "compose rejects a layer whose crop exceeds its view" {
    var staging: [2 * 2 * 4]u8 = @splat(0);
    var page: [w * h * 4]u8 = undefined;
    var p: lp.Plan = .{};
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, 2, 3, rect(0, 0, 2, 3), rect(0, 0, 4, 4), false);
    try std.testing.expect(!compose.composePlan(&page, w, h, p, views(&staging, empty)));
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, 2, 2, rect(1, 0, 2, 2), rect(0, 0, 4, 4), false);
    try std.testing.expect(!compose.composePlan(&page, w, h, p, views(&staging, empty)));
}

test "compose rejects a layer off the page" {
    var staging: [2 * 2 * 4]u8 = @splat(0);
    var page: [w * h * 4]u8 = undefined;
    var p: lp.Plan = .{};
    p.layers[@intFromEnum(lp.Position.game)] = layer(.staging, 2, 2, rect(0, 0, 2, 2), rect(14, 0, 4, 4), false);
    try std.testing.expect(!compose.composePlan(&page, w, h, p, views(&staging, empty)));
}
