const std = @import("std");
const rc = @import("retained_card.zig");

const Card = rc.RetainedCard(4);
const Rect = rc.Rect;
const testing = std.testing;

const W: u32 = 16;
const H: u32 = 64;
const black: u32 = 0xFF000000;

fn fill(buf: []u32, v: u32) void {
    @memset(buf, v);
}

fn newCard() !Card {
    return Card.init(testing.allocator, W, H);
}

test "same key hands out no buffer" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    const r = Rect{ .x = 0, .y = 0, .w = W, .h = H };
    const buf = c.piece(.chrome, r, 1) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, W * H), buf.len);
    for (buf) |p| try testing.expectEqual(@as(u32, 0), p);
    try testing.expect(c.piece(.chrome, r, 1) == null);
    try testing.expectEqual(@as(u32, 1), c.redraws);
}

test "key change redraws only that piece" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    const r0 = Rect{ .x = 0, .y = 0, .w = W, .h = 8 };
    const r1 = Rect{ .x = 0, .y = 8, .w = W, .h = 8 };
    _ = c.piece(rc.rowId(0), r0, 10);
    _ = c.piece(rc.rowId(1), r1, 20);
    c.resetCounters();
    try testing.expect(c.piece(rc.rowId(0), r0, 10) == null);
    try testing.expect(c.piece(rc.rowId(1), r1, 21) != null);
    try testing.expectEqual(@as(u32, 1), c.redraws);
}

test "size change redraws" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    _ = c.piece(rc.rowId(0), .{ .x = 0, .y = 0, .w = W, .h = 8 }, 5);
    try testing.expect(c.piece(rc.rowId(0), .{ .x = 0, .y = 0, .w = W, .h = 10 }, 5) != null);
}

test "place moves bar without redraw" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    var tile: [W * H]u32 = undefined;
    fill(c.piece(.chrome, .{ .x = 0, .y = 0, .w = W, .h = H }, 1).?, black);
    fill(c.piece(.bar, .{ .x = 0, .y = 0, .w = W, .h = 8 }, 2).?, 0xFFFFFFFF);
    try testing.expect(c.assemble(&tile));
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), tile[0]);
    try testing.expectEqual(black, tile[40 * W]);
    const before = c.redraws;
    c.place(.bar, 0, 40);
    try testing.expect(c.assemble(&tile));
    try testing.expectEqual(before, c.redraws);
    try testing.expectEqual(black, tile[0]);
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), tile[40 * W]);
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), tile[47 * W + W - 1]);
    try testing.expectEqual(black, tile[48 * W]);
}

test "clean card does not reassemble" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    var tile: [W * H]u32 = undefined;
    fill(c.piece(.chrome, .{ .x = 0, .y = 0, .w = W, .h = H }, 1).?, black);
    try testing.expect(c.assemble(&tile));
    try testing.expect(!c.assemble(&tile));
    c.place(.chrome, 0, 0);
    try testing.expect(!c.assemble(&tile));
}

test "blend is premultiplied over" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    var tile: [W * H]u32 = undefined;
    fill(c.piece(.chrome, .{ .x = 0, .y = 0, .w = W, .h = H }, 1).?, black);
    fill(c.piece(rc.rowId(0), .{ .x = 0, .y = 0, .w = W, .h = 8 }, 2).?, 0x80808080);
    try testing.expect(c.assemble(&tile));
    const p = tile[3];
    inline for ([_]u5{ 0, 8, 16, 24 }) |sh| {
        const ch: i32 = @intCast((p >> sh) & 0xFF);
        try testing.expect(@abs(ch - 0x80) <= 1 or sh == 24);
    }
    try testing.expect((p >> 24) >= 0xFE);
    try testing.expectEqual(black, tile[20 * W]);
}

test "bar blends under rows" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    var tile: [W * H]u32 = undefined;
    fill(c.piece(.chrome, .{ .x = 0, .y = 0, .w = W, .h = H }, 1).?, black);
    fill(c.piece(.bar, .{ .x = 0, .y = 0, .w = W, .h = 8 }, 2).?, 0xFF0000FF);
    fill(c.piece(rc.rowId(0), .{ .x = 0, .y = 0, .w = W, .h = 8 }, 3).?, 0xFFFFFFFF);
    _ = c.assemble(&tile);
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), tile[0]);
}

test "hide removes a row from the tile" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    var tile: [W * H]u32 = undefined;
    fill(c.piece(.chrome, .{ .x = 0, .y = 0, .w = W, .h = H }, 1).?, black);
    fill(c.piece(rc.rowId(2), .{ .x = 0, .y = 16, .w = W, .h = 8 }, 2).?, 0xFFFFFFFF);
    _ = c.assemble(&tile);
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), tile[16 * W]);
    c.hide(rc.rowId(2));
    try testing.expect(c.assemble(&tile));
    try testing.expectEqual(black, tile[16 * W]);
    c.hide(rc.rowId(2));
    try testing.expect(!c.assemble(&tile));
    // The kept bitmap survives hiding: re-showing with the same key needs no redraw.
    try testing.expect(c.piece(rc.rowId(2), .{ .x = 0, .y = 16, .w = W, .h = 8 }, 2) == null);
    try testing.expect(c.assemble(&tile));
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), tile[16 * W]);
}

test "invalidateAll forgets keys" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    const r = Rect{ .x = 0, .y = 0, .w = W, .h = 8 };
    _ = c.piece(.chrome, r, 1);
    c.invalidateAll();
    try testing.expect(c.piece(.chrome, r, 1) != null);
}

test "keyOf distinguishes inputs" {
    const a = rc.keyOf(.{ @as(u32, 1), "abc", true });
    try testing.expectEqual(a, rc.keyOf(.{ @as(u32, 1), "abc", true }));
    try testing.expect(a != rc.keyOf(.{ @as(u32, 2), "abc", true }));
    try testing.expect(a != rc.keyOf(.{ @as(u32, 1), "abd", true }));
    try testing.expect(a != rc.keyOf(.{ @as(u32, 1), "abc", false }));
}

test "keyOf accepts large unsigned and negative ints" {
    const max = std.math.maxInt(u64);
    try testing.expectEqual(rc.keyOf(.{@as(u64, max)}), rc.keyOf(.{@as(u64, max)}));
    try testing.expect(rc.keyOf(.{@as(u64, max)}) != rc.keyOf(.{@as(u64, max - 1)}));
    try testing.expect(rc.keyOf(.{@as(i32, -1)}) != rc.keyOf(.{@as(i32, 1)}));
}

test "steady state reassembles nothing" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    var tile: [W * H]u32 = undefined;
    const rects = [_]Rect{
        .{ .x = 0, .y = 0, .w = W, .h = H },
        .{ .x = 0, .y = 8, .w = W, .h = 8 },
        .{ .x = 0, .y = 0, .w = W, .h = 8 },
        .{ .x = 0, .y = 16, .w = W, .h = 8 },
    };
    const ids = [_]rc.PieceId{ .chrome, .bar, rc.rowId(0), rc.rowId(1) };
    for (ids, rects, 0..) |id, r, i| _ = c.piece(id, r, i + 1);
    try testing.expect(c.assemble(&tile));
    const redraws = c.redraws;
    for (ids, rects, 0..) |id, r, i| try testing.expect(c.piece(id, r, i + 1) == null);
    try testing.expect(!c.assemble(&tile));
    try testing.expectEqual(redraws, c.redraws);
}

test "toggled row key changes the tile" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    var tile: [W * H]u32 = undefined;
    const r = Rect{ .x = 0, .y = 8, .w = W, .h = 8 };
    fill(c.piece(.chrome, .{ .x = 0, .y = 0, .w = W, .h = H }, 1).?, black);
    fill(c.piece(rc.rowId(1), r, 1).?, 0xFF0000FF);
    _ = c.assemble(&tile);
    try testing.expectEqual(@as(u32, 0xFF0000FF), tile[8 * W + 2]);
    fill(c.piece(rc.rowId(1), r, 2).?, 0xFF00FF00);
    try testing.expect(c.assemble(&tile));
    try testing.expectEqual(@as(u32, 0xFF00FF00), tile[8 * W + 2]);
}

test "failed resize never leaves stale pixels" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 2 });
    var c = try Card.init(failing.allocator(), W, H);
    defer c.deinit(failing.allocator());
    var tile: [W * H]u32 = undefined;
    fill(c.piece(.chrome, .{ .x = 0, .y = 0, .w = W, .h = H }, 1).?, black);
    fill(c.piece(rc.rowId(0), .{ .x = 0, .y = 0, .w = W, .h = 8 }, 2).?, 0xFFFFFFFF);
    _ = c.assemble(&tile);
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), tile[0]);
    try testing.expect(c.piece(rc.rowId(0), .{ .x = 0, .y = 0, .w = W, .h = 12 }, 2) == null);
    try testing.expect(c.assemble(&tile));
    try testing.expectEqual(black, tile[0]);
}

test "ink blend makes touched pixels opaque over translucent chrome" {
    var c = try newCard();
    defer c.deinit(testing.allocator);
    const full = Rect{ .x = 0, .y = 0, .w = W, .h = H };
    if (c.piece(.chrome, full, 1)) |buf| fill(buf, 0x80404040);
    const r = Rect{ .x = 0, .y = 0, .w = W, .h = 1 };
    c.setInk(rc.rowId(0), true);
    if (c.piece(rc.rowId(0), r, 2)) |buf| buf[0] = 0x80808080;
    var tile: [W * H]u32 = undefined;
    try testing.expect(c.assemble(&tile));
    // rgb = s + d * (255 - sa) / 255; alpha forced to 255 where the row has ink.
    try testing.expectEqual(@as(u32, 0xFFA0A0A0), tile[0]);
    try testing.expectEqual(@as(u32, 0x80404040), tile[1]);
}
