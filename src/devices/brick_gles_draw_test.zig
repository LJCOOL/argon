//! Checks the GPU launcher presenter's draw list and texture cache.

const std = @import("std");
const plan_mod = @import("art_frame_plan");
const art = plan_mod.TestAccess.art;
const draw = @import("brick/gles_draw.zig");

fn fakeSource(allocator: std.mem.Allocator, padd: u64) !*art.ArtSource {
    const pixels = try allocator.alloc(u8, 4);
    const source = try allocator.create(art.ArtSource);
    source.* = .{
        .allocator = allocator,
        .pixels = pixels,
        .byte_len = 4,
        .width = 300,
        .height = 420,
        .stride_bytes = 1200,
        .mma = .{ .padd = padd, .vadd = pixels.ptr, .alloc_bytes = 4 },
    };
    return source;
}

fn freeSource(source: *art.ArtSource) void {
    source.mma = null;
    source.release();
}

const surface: draw.Src = .{ .key = 5, .fd = 50, .width = 1024, .height = 768, .stride_bytes = 4096 };
const foreground: draw.Src = .{ .key = 9, .fd = 90, .width = 1024, .height = 768, .stride_bytes = 4096 };
const card_rect = plan_mod.Rect{ .x = 100, .y = 50, .width = 210, .height = 294 };

test "flat frame is one opaque full-screen quad" {
    var out: [draw.MAX_QUADS]draw.Quad = undefined;
    const quads = draw.build(null, surface, null, &out);
    try std.testing.expectEqual(@as(usize, 1), quads.len);
    const q = quads[0];
    try std.testing.expectEqual(@as(u64, 5), q.src.key);
    try std.testing.expectEqual([4]f32{ 0, 0, 1024, 768 }, [4]f32{ q.x, q.y, q.w, q.h });
    try std.testing.expectEqual(draw.Blend.opaque_copy, q.blend);
}

test "layered order is background, before ops, foreground, after ops" {
    const a = std.testing.allocator;
    const bg = try fakeSource(a, 1);
    defer freeSource(bg);
    const op_a = try fakeSource(a, 2);
    defer freeSource(op_a);
    const op_b = try fakeSource(a, 3);
    defer freeSource(op_b);
    var plan = plan_mod.Plan{};
    defer plan.release();
    plan.background = bg;
    bg.retain();
    // After-phase op appended first: order must follow phase, not insertion.
    try std.testing.expect(plan.append(.{ .source = op_b, .logical_rect = card_rect, .source_orientation = .card_local, .phase = .after_foreground }));
    try std.testing.expect(plan.append(.{ .source = op_a, .logical_rect = card_rect, .source_orientation = .card_local, .opacity = 128, .brightness = 200 }));

    var out: [draw.MAX_QUADS]draw.Quad = undefined;
    const quads = draw.build(&plan, surface, foreground, &out);
    var keys: [4]u64 = undefined;
    try std.testing.expectEqual(@as(usize, 4), quads.len);
    for (quads, 0..) |q, i| keys[i] = q.src.key;
    try std.testing.expectEqual([4]u64{ 1, 2, 9, 3 }, keys);
    try std.testing.expectEqual(@as(u8, 128), quads[1].opacity);
    try std.testing.expectEqual(@as(u8, 200), quads[1].brightness);
    try std.testing.expectEqual(draw.Blend.opaque_copy, quads[0].blend);
    try std.testing.expectEqual(draw.Blend.straight, quads[1].blend);
    try std.testing.expectEqual(draw.Blend.premultiplied, quads[2].blend);
    try std.testing.expectEqual(draw.Blend.straight, quads[3].blend);
    try std.testing.expectEqual(@as(u32, 300), quads[1].src.width);
}

test "layered frame without a background uses the surface as its base" {
    var plan = plan_mod.Plan{};
    var out: [draw.MAX_QUADS]draw.Quad = undefined;
    const quads = draw.build(&plan, surface, foreground, &out);
    try std.testing.expectEqual(@as(usize, 2), quads.len);
    try std.testing.expectEqual(@as(u64, 5), quads[0].src.key);
    try std.testing.expectEqual(@as(u64, 9), quads[1].src.key);
}

test "fully transparent ops are skipped" {
    const a = std.testing.allocator;
    const op = try fakeSource(a, 2);
    defer freeSource(op);
    var plan = plan_mod.Plan{};
    defer plan.release();
    try std.testing.expect(plan.append(.{ .source = op, .logical_rect = card_rect, .source_orientation = .card_local, .opacity = 0 }));
    var out: [draw.MAX_QUADS]draw.Quad = undefined;
    try std.testing.expectEqual(@as(usize, 2), draw.build(&plan, surface, foreground, &out).len);
}

test "card_local and native_order give the same rect on an upright panel" {
    const a = std.testing.allocator;
    const op = try fakeSource(a, 2);
    defer freeSource(op);
    var plan = plan_mod.Plan{};
    defer plan.release();
    try std.testing.expect(plan.append(.{ .source = op, .logical_rect = card_rect, .source_orientation = .card_local }));
    try std.testing.expect(plan.append(.{ .source = op, .logical_rect = card_rect, .source_orientation = .native_order }));
    var out: [draw.MAX_QUADS]draw.Quad = undefined;
    const quads = draw.build(&plan, surface, foreground, &out);
    try std.testing.expectEqual([4]f32{ 100, 50, 210, 294 }, [4]f32{ quads[1].x, quads[1].y, quads[1].w, quads[1].h });
    try std.testing.expectEqual([4]f32{ quads[1].x, quads[1].y, quads[1].w, quads[1].h }, [4]f32{ quads[2].x, quads[2].y, quads[2].w, quads[2].h });
}

test "evicting a pinned entry is refused" {
    var cache: draw.TextureCache = .{};
    for (0..draw.TextureCache.capacity) |i| {
        try std.testing.expect((try cache.insert(i + 1, @intCast(i + 100), i + 200)) == null);
        cache.pin(i + 1);
    }
    try std.testing.expectError(error.Full, cache.insert(99, 999, 999));
    try std.testing.expectEqual(@as(?u32, 100), cache.lookup(1));
    cache.unpinAll();
    // Key 1 was just looked up, so key 2 is now the least recently used.
    const evicted = (try cache.insert(99, 999, 999)) orelse return error.NothingEvicted;
    try std.testing.expectEqual(draw.Evicted{ .tex = 101, .image = 201 }, evicted);
    try std.testing.expectEqual(@as(?u32, null), cache.lookup(2));
    try std.testing.expectEqual(@as(?u32, 999), cache.lookup(99));
}

test "remove returns the evicted texture for the GL thread to destroy" {
    var cache: draw.TextureCache = .{};
    _ = try cache.insert(7, 70, 700);
    try std.testing.expectEqual(@as(?draw.Evicted, .{ .tex = 70, .image = 700 }), cache.remove(7));
    try std.testing.expectEqual(@as(?u32, null), cache.lookup(7));
    try std.testing.expectEqual(@as(?draw.Evicted, null), cache.remove(7));
}
