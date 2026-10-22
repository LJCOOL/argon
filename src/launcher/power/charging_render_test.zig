//! Exercises charging-screen hierarchy, theme colours, and state changes.

const subject = @import("charging_render.zig");
const Layout = subject.TestAccess.Layout;
const atlas = subject.TestAccess.atlas;
const std = @import("std");
const z2d = subject.TestAccess.z2d;

fn logicalPixel(pixels: []const z2d.pixel.ARGB, width: u32, height: u32, x: u32, y: u32) z2d.pixel.ARGB {
    const pos = atlas.sourcePixelPosition(.software, width, height, @intCast(x), @intCast(y));
    return pixels[@as(usize, @intCast(pos.y)) * width + @as(usize, @intCast(pos.x))];
}

test "charging status centres accent percentage and includes a bottom power hint" {
    for ([_]Layout{ Layout.init(752, 560, null, 2), Layout.init(1024, 768, null, 3), Layout.init(320, 240, null, 1) }) |layout| {
        for ([_]u8{ 0, 50, 100 }) |pct| {
            var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, @intCast(layout.screen_width), @intCast(layout.screen_height));
            defer surface.deinit(std.testing.allocator);
            try subject.drawFrame(std.testing.allocator, std.testing.io, &surface, layout, pct, false, 0xff000000, 0xffff0000, 0xff00ff00);
            const cx = layout.origin_x + layout.px(layout.viewport_width) / 2;
            const cy = layout.origin_y + layout.px(layout.viewport_height) / 2;
            var accent_count: usize = 0;
            var min_x = layout.screen_width;
            var max_x: u32 = 0;
            var hint_count: usize = 0;
            for (0..layout.screen_height) |y| for (0..layout.screen_width) |x| {
                const pixel = logicalPixel(surface.image_surface_argb.buf, layout.screen_width, layout.screen_height, @intCast(x), @intCast(y));
                if (y >= cy - layout.px(40) and y < cy + layout.px(4) and pixel.g > 0) {
                    try std.testing.expectEqual(@as(u8, 0), pixel.r);
                    try std.testing.expectEqual(@as(u8, 0), pixel.b);
                    accent_count += 1;
                    min_x = @min(min_x, @as(u32, @intCast(x)));
                    max_x = @max(max_x, @as(u32, @intCast(x)));
                }
                if (y > layout.screen_height - layout.px(45) and pixel.r > 0) hint_count += 1;
            };
            try std.testing.expect(accent_count > 30);
            try std.testing.expect(@abs(@as(i64, min_x) + max_x - 2 * @as(i64, cx)) <= layout.px(4));
            try std.testing.expect(hint_count > 30);
        }
    }
}

test "shutdown warning adds foreground text without moving status or hint" {
    const layout = Layout.init(752, 560, null, 2);
    var normal = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer normal.deinit(std.testing.allocator);
    var warning = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer warning.deinit(std.testing.allocator);
    try subject.drawFrame(std.testing.allocator, std.testing.io, &normal, layout, 50, false, 0xff000000, 0xffff0000, 0xff00ff00);
    try subject.drawFrame(std.testing.allocator, std.testing.io, &warning, layout, 50, true, 0xff000000, 0xffff0000, 0xff00ff00);
    var changed: usize = 0;
    for (0..560) |y| for (0..752) |x| {
        const before = logicalPixel(normal.image_surface_argb.buf, 752, 560, @intCast(x), @intCast(y));
        const after = logicalPixel(warning.image_surface_argb.buf, 752, 560, @intCast(x), @intCast(y));
        if (!std.meta.eql(before, after)) {
            try std.testing.expect(y >= 340 and y < 415);
            try std.testing.expectEqual(@as(u8, 0), after.g);
            try std.testing.expectEqual(@as(u8, 0), after.b);
            changed += 1;
        }
    };
    try std.testing.expect(changed > 30);
}

test "full charge replaces the charging label" {
    const layout = Layout.init(752, 560, null, 2);
    var charging = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer charging.deinit(std.testing.allocator);
    var full = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer full.deinit(std.testing.allocator);
    try subject.drawFrame(std.testing.allocator, std.testing.io, &charging, layout, 99, false, 0xff000000, 0xffff0000, 0xff00ff00);
    try subject.drawFrame(std.testing.allocator, std.testing.io, &full, layout, 100, false, 0xff000000, 0xffff0000, 0xff00ff00);
    var changed: usize = 0;
    for (300..345) |y| for (150..600) |x| {
        if (!std.meta.eql(logicalPixel(charging.image_surface_argb.buf, 752, 560, @intCast(x), @intCast(y)), logicalPixel(full.image_surface_argb.buf, 752, 560, @intCast(x), @intCast(y)))) changed += 1;
    };
    try std.testing.expect(changed > 30);
}

test "battery fill follows empty partial and full charge" {
    const layout = Layout.init(752, 560, null, 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    for ([_]u8{ 0, 50, 100 }) |pct| {
        try subject.drawFrame(std.testing.allocator, std.testing.io, &surface, layout, pct, false, 0xff000000, 0xffff0000, 0xff00ff00);
        const left = logicalPixel(surface.image_surface_argb.buf, 752, 560, 355, 176);
        const right = logicalPixel(surface.image_surface_argb.buf, 752, 560, 410, 176);
        try std.testing.expectEqual(@as(u8, if (pct > 0) 255 else 0), left.r);
        try std.testing.expectEqual(@as(u8, if (pct == 100) 255 else 0), right.r);
    }
}

test "battery drawing follows panel orientation" {
    const layout = Layout.init(752, 560, null, 2);
    const geometry = subject.TestAccess.charging_layout.geometry(layout);
    const x: usize = @intFromFloat(geometry.body_left + geometry.body_width * 0.25);
    const y: usize = @intFromFloat(geometry.body_top + geometry.body_height / 2);
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 752, 560);
    defer surface.deinit(std.testing.allocator);
    const saved = atlas.pixelTarget();
    defer atlas.setPixelTarget(saved);
    inline for ([_]subject.TestAccess.device.PanelOrientation{ .rotated_180, .upright }) |panel| {
        try subject.TestAccess.drawFrameFor(panel, std.testing.allocator, std.testing.io, &surface, layout, 100, false, 0xff000000, 0xffff0000, 0xff00ff00);
        const buf = surface.image_surface_argb.buf;
        const direct = buf[y * 752 + x];
        const mirrored = buf[(559 - y) * 752 + (751 - x)];
        const drawn = if (panel == .rotated_180) mirrored else direct;
        const empty = if (panel == .rotated_180) direct else mirrored;
        try std.testing.expect(drawn.r > 0);
        try std.testing.expectEqual(@as(u8, 0), empty.r);
    }
}
