const std = @import("std");
const panel_order = @import("panel_order.zig");
const Rect = @import("frame_request.zig").Rect;

test "rotated_180 mirrors indices, points, and rects" {
    const o = .rotated_180;
    try std.testing.expectEqual(@as(usize, 9), panel_order.index(o, 0, 10));
    try std.testing.expectEqual(@as(usize, 0), panel_order.index(o, 9, 10));
    const p = panel_order.point(o, 0, 0, 752, 560);
    try std.testing.expectEqual(@as(u32, 751), p.x);
    try std.testing.expectEqual(@as(u32, 559), p.y);
    const r = panel_order.rect(o, .{ .x = 10, .y = 20, .width = 30, .height = 40 }, 752, 560);
    try std.testing.expectEqual(Rect{ .x = 712, .y = 500, .width = 30, .height = 40 }, r);
    try std.testing.expect(panel_order.reversesRows(o));
    try std.testing.expect(panel_order.reversesColumns(o));
}

test "upright keeps indices, points, and rects" {
    const o = .upright;
    try std.testing.expectEqual(@as(usize, 0), panel_order.index(o, 0, 10));
    try std.testing.expectEqual(@as(usize, 9), panel_order.index(o, 9, 10));
    const p = panel_order.point(o, 3, 4, 752, 560);
    try std.testing.expectEqual(@as(u32, 3), p.x);
    try std.testing.expectEqual(@as(u32, 4), p.y);
    const in = Rect{ .x = 10, .y = 20, .width = 30, .height = 40 };
    try std.testing.expectEqual(in, panel_order.rect(o, in, 752, 560));
    try std.testing.expect(!panel_order.reversesRows(o));
    try std.testing.expect(!panel_order.reversesColumns(o));
}

test "rotated point maps interior and is an involution" {
    const o = .rotated_180;
    const p = panel_order.point(o, 1, 2, 752, 560);
    try std.testing.expectEqual(@as(u32, 750), p.x);
    try std.testing.expectEqual(@as(u32, 557), p.y);
    const back = panel_order.point(o, p.x, p.y, 752, 560);
    try std.testing.expectEqual(@as(u32, 1), back.x);
    try std.testing.expectEqual(@as(u32, 2), back.y);
}

test "rotated rect maps the full panel to itself and empty edge rect to origin" {
    const o = .rotated_180;
    const full = Rect{ .x = 0, .y = 0, .width = 752, .height = 560 };
    try std.testing.expectEqual(full, panel_order.rect(o, full, 752, 560));
    const empty = panel_order.rect(o, .{ .x = 752, .y = 560, .width = 0, .height = 0 }, 752, 560);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 0, .height = 0 }, empty);
}

test "upright index keeps the last entry in place" {
    try std.testing.expectEqual(@as(usize, 9), panel_order.index(.upright, 9, 10));
}

test "spanStart mirrors spans that extend past the panel" {
    try std.testing.expectEqual(@as(i32, 502), panel_order.spanStart(.rotated_180, 10, 240, 752));
    try std.testing.expectEqual(@as(i32, 734), panel_order.spanStart(.rotated_180, 17, 1, 752));
    try std.testing.expectEqual(@as(i32, 761), panel_order.spanStart(.rotated_180, -10, 1, 752));
    try std.testing.expectEqual(@as(i32, -9), panel_order.spanStart(.rotated_180, 760, 1, 752));
    try std.testing.expectEqual(@as(i32, -10), panel_order.spanStart(.upright, -10, 1, 752));
    try std.testing.expectEqual(@as(i32, 10), panel_order.spanStart(.upright, 10, 240, 752));
}

test "rotated_90 maps corners" {
    const o = .rotated_90;
    const a = panel_order.point(o, 0, 0, 640, 480);
    try std.testing.expectEqual(@as(u32, 479), a.x);
    try std.testing.expectEqual(@as(u32, 0), a.y);
    const b = panel_order.point(o, 639, 0, 640, 480);
    try std.testing.expectEqual(@as(u32, 479), b.x);
    try std.testing.expectEqual(@as(u32, 639), b.y);
    const c = panel_order.point(o, 0, 479, 640, 480);
    try std.testing.expectEqual(@as(u32, 0), c.x);
    try std.testing.expectEqual(@as(u32, 0), c.y);
}

test "rotated_270 maps corners" {
    const o = .rotated_270;
    const a = panel_order.point(o, 0, 0, 640, 480);
    try std.testing.expectEqual(@as(u32, 0), a.x);
    try std.testing.expectEqual(@as(u32, 639), a.y);
    const b = panel_order.point(o, 639, 479, 640, 480);
    try std.testing.expectEqual(@as(u32, 479), b.x);
    try std.testing.expectEqual(@as(u32, 0), b.y);
}

test "quarter turns round-trip" {
    const w: u32 = 7;
    const h: u32 = 5;
    var y: u32 = 0;
    while (y < h) : (y += 1) {
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            const p = panel_order.point(.rotated_90, x, y, w, h);
            const back = panel_order.point(.rotated_270, p.x, p.y, h, w);
            try std.testing.expectEqual(x, back.x);
            try std.testing.expectEqual(y, back.y);
        }
    }
}

test "quarter turn rect maps to the bounding physical rect" {
    const r = Rect{ .x = 10, .y = 20, .width = 30, .height = 40 };
    // 90: x' = h-1-y spans [h-y-height, h-y); y' = x.
    try std.testing.expectEqual(Rect{ .x = 420, .y = 10, .width = 40, .height = 30 }, panel_order.rect(.rotated_90, r, 640, 480));
    // 270: x' = y; y' = w-1-x spans [w-x-width, w-x).
    try std.testing.expectEqual(Rect{ .x = 20, .y = 600, .width = 40, .height = 30 }, panel_order.rect(.rotated_270, r, 640, 480));
}

test "physicalSize transposes" {
    inline for (.{ .rotated_90, .rotated_270 }) |o| {
        const s = panel_order.physicalSize(o, 640, 480);
        try std.testing.expectEqual(@as(u32, 480), s.w);
        try std.testing.expectEqual(@as(u32, 640), s.h);
    }
    inline for (.{ .upright, .rotated_180 }) |o| {
        const s = panel_order.physicalSize(o, 640, 480);
        try std.testing.expectEqual(@as(u32, 640), s.w);
        try std.testing.expectEqual(@as(u32, 480), s.h);
    }
}
