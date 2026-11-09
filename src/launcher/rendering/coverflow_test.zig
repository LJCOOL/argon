//! Exercises coverflow behavior and regression cases.

const subject = @import("coverflow.zig");
const H_SEL_X = subject.TestAccess.H_SEL_X;
const H_SEL_Y = subject.TestAccess.H_SEL_Y;
const H_SIDE_SCALE = subject.TestAccess.H_SIDE_SCALE;
const SCREEN_H = subject.TestAccess.SCREEN_H;
const SCREEN_W = subject.TestAccess.SCREEN_W;
const art_frame_plan = subject.TestAccess.art_frame_plan;
const art_mod = subject.TestAccess.art_mod;
const atlas = subject.TestAccess.atlas;
const blitCard = subject.TestAccess.blitCard;
const device = subject.TestAccess.device;
const buildHorizontalCardPlan = subject.buildHorizontalCardPlan;
const drawScaledCard = subject.TestAccess.drawScaledCard;
const drawScaledImageForLayout = subject.TestAccess.drawScaledImageForLayout;
const horizontalDrawOrder = subject.TestAccess.horizontalDrawOrder;
const horizontalLogicalRect = subject.TestAccess.horizontalLogicalRect;
const horizontalPlacement = subject.TestAccess.horizontalPlacement;
const horizontalPlacementForLayout = subject.TestAccess.horizontalPlacementForLayout;
const horizontalPlacementForLayoutWithTransition = subject.TestAccess.horizontalPlacementForLayoutWithTransition;
const renderHorizontalCoverflow = subject.renderHorizontalCoverflow;
const requiresViewportCrop = subject.TestAccess.requiresViewportCrop;
const horizontalScrollOpacity = subject.TestAccess.horizontalScrollOpacity;
const horizontalScrollBrightness = subject.TestAccess.horizontalScrollBrightness;
const std = @import("std");
const z2d = subject.TestAccess.z2d;

test "horizontal opacity only fades across the outer slot" {
    try std.testing.expectEqual(@as(u8, 255), horizontalScrollOpacity(0.0));
    try std.testing.expectEqual(@as(u8, 255), horizontalScrollOpacity(1.0));
    try std.testing.expectEqual(@as(u8, 255), horizontalScrollOpacity(2.0));
    try std.testing.expectEqual(@as(u8, 128), horizontalScrollOpacity(2.5));
    try std.testing.expectEqual(@as(u8, 0), horizontalScrollOpacity(3.0));
    try std.testing.expectEqual(@as(u8, 128), horizontalScrollOpacity(-2.5));
}

test "horizontal brightness steps down with distance" {
    try std.testing.expectEqual(@as(u8, 255), horizontalScrollBrightness(0.0));
    try std.testing.expectEqual(@as(u8, 217), horizontalScrollBrightness(1.0));
    try std.testing.expectEqual(@as(u8, 179), horizontalScrollBrightness(2.0));
    try std.testing.expectEqual(@as(u8, 217), horizontalScrollBrightness(-1.0));
    try std.testing.expectEqual(@as(u8, 179), horizontalScrollBrightness(-2.0));
}

test "selection transition retains departing and arriving edge covers" {
    const frame = subject.TestAccess.horizontalFrame(8, 2.25, 3);
    const layout = TestLayout.init(752, 560, 2);
    try std.testing.expect(frame.present[0]);
    try std.testing.expectEqual(@as(usize, 0), frame.cards[0].rom_index);
    try std.testing.expectEqual(@as(u8, 191), horizontalScrollOpacity(frame.cards[0].relative));
    try std.testing.expectEqual(@as(u8, 169), horizontalScrollBrightness(frame.cards[0].relative));
    try std.testing.expect(frame.present[5]);
    try std.testing.expectEqual(@as(usize, 5), frame.cards[5].rom_index);
    try std.testing.expectEqual(@as(u8, 64), horizontalScrollOpacity(frame.cards[5].relative));
    try std.testing.expectEqual(@as(u8, 150), horizontalScrollBrightness(frame.cards[5].relative));
    for (frame.cards, frame.present) |card, present| {
        if (!present) continue;
        const placement = horizontalPlacementForLayout(layout, card.relative, 0);
        try std.testing.expect(placement.bounds.min_x >= 0);
        try std.testing.expect(placement.bounds.max_x <= 752);
    }
}

const TestLayout = struct {
    screen_width: u32,
    screen_height: u32,
    scale: u8,
    viewport_width: u32,
    viewport_height: u32,
    origin_x: u32,
    origin_y: u32,

    fn init(width: u32, height: u32, scale: u8) @This() {
        const vw = width / scale;
        const vh = height / scale;
        return .{ .screen_width = width, .screen_height = height, .scale = scale, .viewport_width = vw, .viewport_height = vh, .origin_x = (width - vw * scale) / 2, .origin_y = (height - vh * scale) / 2 };
    }

    /// Converts logical layout units to native pixels.
    pub fn px(self: @This(), units: u32) u32 {
        return units * self.scale;
    }
};

test "1024x768 layout coverflow cards fit centered native viewport and preserve Flip bounds" {
    const flip = horizontalPlacementForLayout(TestLayout.init(752, 560, 2), 0, 0);
    try std.testing.expectEqual(@as(f32, 200), flip.bounds.min_x);
    try std.testing.expectEqual(@as(f32, 74), flip.bounds.min_y);
    try std.testing.expectEqual(@as(f32, 552), flip.bounds.max_x);
    try std.testing.expectEqual(@as(f32, 352), flip.width);
    try std.testing.expectEqual(@as(f32, 352), flip.height);
    const large = TestLayout.init(1024, 768, 3);
    for ([_]f32{ -1, 0, 1 }) |relative| {
        const card = horizontalPlacementForLayout(large, relative, 0);
        try std.testing.expect(card.bounds.min_x >= @as(f32, @floatFromInt(large.origin_x)));
        try std.testing.expect(card.bounds.max_x <= @as(f32, @floatFromInt(large.origin_x + large.px(large.viewport_width))));
        try std.testing.expect(card.bounds.min_y >= @as(f32, @floatFromInt(large.origin_y)));
        try std.testing.expect(card.bounds.max_y <= @as(f32, @floatFromInt(large.origin_y + large.px(large.viewport_height))));
    }
    const selected = horizontalPlacementForLayout(large, 0, 0);
    try std.testing.expectEqual(@as(f32, 456), selected.width);
    try std.testing.expectEqual(@as(f32, 456), selected.height);
}

test "five coverflow cards stack inside the viewport throughout a selection change" {
    for ([_]TestLayout{ TestLayout.init(752, 560, 2), TestLayout.init(1025, 769, 3) }) |layout| {
        const left = @as(f32, @floatFromInt(layout.origin_x));
        const right = left + @as(f32, @floatFromInt(layout.px(layout.viewport_width)));
        for ([_]f32{ 0, 0.25, 0.5, 0.75, 1 }) |progress| {
            for ([_]f32{ -2, -1, 0, 1, 2 }) |card| {
                const placement = horizontalPlacementForLayout(layout, card - progress, 0);
                try std.testing.expect(placement.bounds.min_x >= left);
                try std.testing.expect(placement.bounds.max_x <= right);
            }
        }
        const inner = horizontalPlacementForLayout(layout, 1, 0);
        const outer = horizontalPlacementForLayout(layout, 2, 0);
        try std.testing.expect(outer.bounds.min_x < inner.bounds.max_x);
        try std.testing.expect(outer.bounds.min_x > inner.bounds.min_x);
    }
}

test "coverflow screen transition still moves the stacked cards" {
    const layout = TestLayout.init(752, 560, 2);
    const stationary = horizontalPlacementForLayout(layout, 2, 0);
    const moving = horizontalPlacementForLayout(layout, 2, 100);
    try std.testing.expectApproxEqAbs(stationary.bounds.min_x + 100, moving.bounds.min_x, 0.001);
}

test "stacked cards keep the hardware plan inside centered viewport remainder" {
    const flip = TestLayout.init(752, 560, 2);
    const offset = TestLayout.init(1025, 769, 3);
    try std.testing.expect(!requiresViewportCrop(flip, horizontalPlacementForLayout(flip, -2, 0)));
    try std.testing.expect(!requiresViewportCrop(offset, horizontalPlacementForLayout(offset, -2, 0)));
    try std.testing.expect(!requiresViewportCrop(offset, horizontalPlacementForLayout(offset, 0, 0)));
    const roms = [_]struct { file_path: []const u8 }{
        .{ .file_path = "a" }, .{ .file_path = "b" }, .{ .file_path = "c" }, .{ .file_path = "d" }, .{ .file_path = "e" },
    };
    var cache = art_mod.ArtCache.init(std.testing.allocator);
    defer cache.deinit();
    var plan: art_frame_plan.Plan = .{};
    try std.testing.expect(buildHorizontalCardPlan(&roms, flip, 2, 2, &cache, 0, 0, &plan));
    try std.testing.expect(buildHorizontalCardPlan(&roms, offset, 2, 2, &cache, 0, 0, &plan));
    plan.release();
}

test "hardware card plan dims cards with distance and fades the outer slot" {
    const allocator = std.testing.allocator;
    const roms = [_]struct { file_path: []const u8 }{
        .{ .file_path = "a" }, .{ .file_path = "b" }, .{ .file_path = "c" }, .{ .file_path = "d" }, .{ .file_path = "e" },
    };
    var cache = art_mod.ArtCache.init(allocator);
    defer cache.deinit();
    for (roms, 0..) |rom, index| {
        const pixels = try allocator.alloc(u8, 4);
        @memset(pixels, 0xff);
        cache.entries[index] = .{
            .rom_index = index,
            .source = try testArtSource(allocator, pixels, 1, 1),
            .width = 1,
            .height = 1,
            .loaded = true,
            .path = std.mem.zeroes([512:0]u8),
            .path_valid = true,
        };
        @memcpy(cache.entries[index].path[0..rom.file_path.len], rom.file_path);
    }
    // Pass heap sources through unchanged; only the opacities matter here.
    const PassThrough = struct {
        fn stage(_: *anyopaque, source: *art_mod.ArtSource) ?*art_mod.ArtSource {
            return source;
        }
    };
    var context: u8 = 0;
    const layout = TestLayout.init(752, 560, 2);
    // Ops are drawn farthest first.
    const cases = [_]struct { position: f32, opacities: []const u8, brightnesses: []const u8 }{
        .{ .position = 2.0, .opacities = &.{ 255, 255, 255, 255, 255 }, .brightnesses = &.{ 179, 179, 217, 217, 255 } },
        .{ .position = 2.25, .opacities = &.{ 191, 255, 255, 255, 255 }, .brightnesses = &.{ 169, 188, 207, 226, 245 } },
    };
    for (cases) |case| {
        var plan: art_frame_plan.Plan = .{ .pool = .{ .context = &context, .stage_fn = PassThrough.stage } };
        defer plan.release();
        try std.testing.expect(buildHorizontalCardPlan(&roms, layout, case.position, 2, &cache, 0, 0, &plan));
        try std.testing.expectEqual(case.opacities.len, @as(usize, plan.len));
        for (case.opacities, case.brightnesses, plan.ops[0..case.opacities.len]) |opacity, brightness, op| {
            try std.testing.expectEqual(opacity, op.opacity);
            try std.testing.expectEqual(brightness, op.brightness);
        }
    }
}

test "1024x768 layout software card pixels match hardware plan rectangle" {
    const allocator = std.testing.allocator;
    const layout = TestLayout.init(1024, 768, 3);
    const placement = horizontalPlacementForLayoutWithTransition(layout, 0, 0, 0);
    const planned = horizontalLogicalRect(placement);
    const source = try allocator.alloc(u8, art_mod.CARD_SEL_W * art_mod.CARD_SEL_H * 4);
    defer allocator.free(source);
    @memset(source, 0xff);
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, @intCast(layout.screen_width), @intCast(layout.screen_height));
    defer surface.deinit(allocator);
    @memset(surface.image_surface_argb.buf, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
    const old_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(old_target);
    atlas.setPixelTarget(.hardware);
    drawScaledImageForLayout(&surface, source, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H, placement, layout);
    var count: usize = 0;
    for (surface.image_surface_argb.buf) |pixel| {
        if (pixel.a != 0) count += 1;
    }
    try std.testing.expectEqual(@as(i32, 283), planned.x);
    try std.testing.expectEqual(@as(i32, 111), planned.y);
    try std.testing.expectEqual(@as(u32, 456), planned.width);
    try std.testing.expectEqual(@as(u32, 456), planned.height);
    try std.testing.expectEqual(@as(usize, planned.width * planned.height), count);

    const offset_layout = TestLayout.init(1025, 769, 3);
    var offset_surface = try z2d.Surface.init(.image_surface_argb, allocator, 1025, 769);
    defer offset_surface.deinit(allocator);
    @memset(offset_surface.image_surface_argb.buf, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
    const outer = horizontalPlacementForLayout(offset_layout, -2, 0);
    drawScaledImageForLayout(&offset_surface, source, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H, outer, offset_layout);
    for (0..offset_layout.screen_height) |y| {
        try std.testing.expectEqual(@as(u8, 0), offset_surface.image_surface_argb.buf[y * offset_layout.screen_width + offset_layout.screen_width - 1].a);
    }
}

fn testArtSource(
    allocator: std.mem.Allocator,
    pixels: []u8,
    width: u32,
    height: u32,
) !*art_mod.ArtSource {
    const source = try allocator.create(art_mod.ArtSource);
    source.* = .{
        .allocator = allocator,
        .pixels = pixels,
        .byte_len = pixels.len,
        .width = width,
        .height = height,
        .stride_bytes = width * 4,
    };
    return source;
}

fn logicalCardPixel(
    destination: []const z2d.pixel.ARGB,
    target: atlas.PixelTarget,
    logical_x: i32,
    logical_y: i32,
) z2d.pixel.ARGB {
    const physical = atlas.sourcePixelPosition(target, SCREEN_W, SCREEN_H, logical_x, logical_y);
    return destination[@as(usize, @intCast(physical.y)) * SCREEN_W + @as(usize, @intCast(physical.x))];
}

test "horizontal center placement is centered and full size" {
    const placement = horizontalPlacement(0.0, 0.0);
    try std.testing.expectEqual(@as(f32, 196.0), placement.quad[0].x);
    try std.testing.expectEqual(@as(f32, 74.0), placement.quad[0].y);
    try std.testing.expectEqual(@as(f32, 360.0), placement.width);
    try std.testing.expectEqual(@as(f32, 360.0), placement.height);
}

test "horizontal side placements are mirrored and clipped to the screen" {
    const left = horizontalPlacement(-1.0, 0.0);
    const right = horizontalPlacement(1.0, 0.0);
    try std.testing.expectApproxEqAbs(left.quad[0].x, 752.0 - right.quad[1].x, 0.01);
    try std.testing.expect(left.bounds.min_x >= 0.0);
    try std.testing.expect(right.bounds.max_x <= 752.0);
}

test "horizontal placement interpolates at half-step" {
    const half = horizontalPlacement(0.5, 0.0);
    try std.testing.expect(half.scale < 1.0);
    try std.testing.expect(half.scale > H_SIDE_SCALE);
    try std.testing.expect(half.quad[0].x > H_SEL_X);
}

test "horizontal side placement stays axis-aligned while scaled" {
    const placement = horizontalPlacement(1.0, 0.0);

    try std.testing.expectApproxEqAbs(placement.quad[0].x, placement.quad[3].x, 0.01);
    try std.testing.expectApproxEqAbs(placement.quad[1].x, placement.quad[2].x, 0.01);
    try std.testing.expectApproxEqAbs(placement.quad[0].y, placement.quad[1].y, 0.01);
    try std.testing.expectApproxEqAbs(placement.quad[2].y, placement.quad[3].y, 0.01);
}

test "horizontal placements keep stepped cards inside the viewport" {
    const layout = TestLayout.init(752, 560, 2);
    const center = horizontalPlacementForLayout(layout, 0.0, 0.0);
    const near_right = horizontalPlacementForLayout(layout, 1.0, 0.0);
    const outer_right = horizontalPlacementForLayout(layout, 2.0, 0.0);
    try std.testing.expectApproxEqAbs(16.0, near_right.quad[0].x - center.quad[1].x, 0.01);
    try std.testing.expect(outer_right.quad[0].x > near_right.quad[0].x);

    const near_left = horizontalPlacementForLayout(layout, -1.0, 0.0);
    const outer_left = horizontalPlacementForLayout(layout, -2.0, 0.0);
    try std.testing.expectApproxEqAbs(16.0, center.quad[0].x - near_left.quad[1].x, 0.01);
    try std.testing.expect(outer_left.quad[0].x < near_left.quad[0].x);
}

test "horizontal outer placements retain side-card scale" {
    const near_right = horizontalPlacement(1.0, 0.0);
    const outer_right = horizontalPlacement(2.0, 0.0);
    try std.testing.expectApproxEqAbs(near_right.width, outer_right.width, 0.01);
    try std.testing.expectApproxEqAbs(near_right.height, outer_right.height, 0.01);

    const near_left = horizontalPlacement(-1.0, 0.0);
    const outer_left = horizontalPlacement(-2.0, 0.0);
    try std.testing.expectApproxEqAbs(near_left.width, outer_left.width, 0.01);
    try std.testing.expectApproxEqAbs(near_left.height, outer_left.height, 0.01);
}

test "horizontal coverflow fades the outer flanking cards" {
    const Rom = struct {
        display_name: []const u8,
        file_path: []const u8,
    };
    const allocator = std.testing.allocator;
    const roms = [_]Rom{
        .{ .display_name = "First", .file_path = "/roms/first.gb" },
        .{ .display_name = "Second", .file_path = "/roms/second.gb" },
        .{ .display_name = "Selected", .file_path = "/roms/selected.gb" },
        .{ .display_name = "Fourth", .file_path = "/roms/fourth.gb" },
        .{ .display_name = "Fifth", .file_path = "/roms/fifth.gb" },
    };
    var cache = art_mod.ArtCache.init(allocator);
    defer cache.deinit();

    const source_len = @as(usize, art_mod.CARD_SEL_W) * art_mod.CARD_SEL_H * 4;
    const colors = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0xe1, .a = 0xff },
        .{ .b = 0x33, .g = 0x44, .r = 0xe2, .a = 0xff },
        .{ .b = 0x55, .g = 0x66, .r = 0xe3, .a = 0xff },
        .{ .b = 0x77, .g = 0x88, .r = 0xe4, .a = 0xff },
        .{ .b = 0x99, .g = 0xaa, .r = 0xe5, .a = 0xff },
    };
    for (roms, colors, 0..) |rom, color, index| {
        const source = try allocator.alloc(u8, source_len);
        @memset(std.mem.bytesAsSlice(z2d.pixel.ARGB, source), color);
        cache.entries[index] = .{
            .rom_index = index,
            .source = try testArtSource(allocator, source, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H),
            .width = art_mod.CARD_SEL_W,
            .height = art_mod.CARD_SEL_H,
            .loaded = true,
            .path = std.mem.zeroes([512:0]u8),
            .path_valid = true,
        };
        @memcpy(cache.entries[index].path[0..rom.file_path.len], rom.file_path);
    }

    var surface = try z2d.Surface.init(.image_surface_argb, allocator, SCREEN_W, SCREEN_H);
    defer surface.deinit(allocator);
    @memset(surface.image_surface_argb.buf, .{ .b = 0x10, .g = 0x10, .r = 0x10, .a = 0xff });
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);

    renderHorizontalCoverflow(
        &surface,
        TestLayout.init(752, 560, 2),
        roms,
        2.0,
        2,
        &cache,
        0.0,
        0.0,
        255,
    );

    // Flanking cards stay opaque and cover what lies beneath; only their brightness drops.
    const samples = [_]struct { x: i32, color: z2d.pixel.ARGB, relative: f32 }{
        .{ .x = 20, .color = colors[1], .relative = -1.0 },
        .{ .x = 45, .color = colors[1], .relative = -1.0 },
        .{ .x = 100, .color = colors[1], .relative = -1.0 },
        .{ .x = 248, .color = colors[2], .relative = 0.0 },
        .{ .x = 300, .color = colors[2], .relative = 0.0 },
        .{ .x = 504, .color = colors[2], .relative = 0.0 },
        .{ .x = 600, .color = colors[3], .relative = 1.0 },
        .{ .x = 707, .color = colors[3], .relative = 1.0 },
        .{ .x = 740, .color = colors[4], .relative = 2.0 },
    };
    for (samples) |sample| {
        const pixel = logicalCardPixel(surface.image_surface_argb.buf, .software, sample.x, 200);
        const brightness: i32 = horizontalScrollBrightness(sample.relative);
        inline for (.{ "r", "g", "b" }) |channel| {
            const src: i32 = @field(sample.color, channel);
            const expected = @divTrunc(src * brightness + 127, 255);
            try std.testing.expect(@abs(@as(i32, @field(pixel, channel)) - expected) <= 1);
        }
    }

    for ([_]u8{ 0, 128, 255 }, [_]u8{ 0, 128, 255 }) |opacity, expected_red| {
        @memset(surface.image_surface_argb.buf, .{ .b = 0, .g = 0, .r = 0, .a = 255 });
        const selected_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, cache.entries[2].source.?.pixels);
        @memset(selected_pixels, .{ .b = 0, .g = 0, .r = 255, .a = 255 });
        renderHorizontalCoverflow(&surface, TestLayout.init(752, 560, 2), roms, 2, 2, &cache, 0, 0, opacity);
        const pixel = logicalCardPixel(surface.image_surface_argb.buf, .software, 300, 200);
        try std.testing.expectEqual(expected_red, pixel.r);
        try std.testing.expectEqual(@as(u8, 255), selected_pixels[0].a);
    }
}

test "horizontal draw order puts distant cards behind near cards" {
    const order = horizontalDrawOrder(.{ -3.0, -2.0, -1.0, 0.0, 1.0, 2.0, 3.0 });
    try std.testing.expectEqual(@as(usize, 0), order[0]);
    try std.testing.expectEqual(@as(usize, 6), order[1]);
    try std.testing.expectEqual(@as(usize, 1), order[2]);
    try std.testing.expectEqual(@as(usize, 5), order[3]);
    try std.testing.expectEqual(@as(usize, 2), order[4]);
    try std.testing.expectEqual(@as(usize, 4), order[5]);
    try std.testing.expectEqual(@as(usize, 3), order[6]);
}

test "scaled card samples source pixels through logical coordinates" {
    const source_len = @as(usize, art_mod.CARD_SEL_W) * art_mod.CARD_SEL_H * 4;
    const source = try std.testing.allocator.alloc(u8, source_len);
    defer std.testing.allocator.free(source);
    @memset(source, 0);

    const source_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, source);
    source_pixels[(@as(usize, art_mod.CARD_SEL_H) / 2 - 1) * art_mod.CARD_SEL_W + art_mod.CARD_SEL_W / 2 - 1] = .{ .b = 0, .g = 0, .r = 0xff, .a = 0xff };

    const destination = try std.testing.allocator.alloc(z2d.pixel.ARGB, SCREEN_W * SCREEN_H);
    defer std.testing.allocator.free(destination);
    @memset(destination, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
    var surface: z2d.Surface = .{ .image_surface_argb = .{
        .buf = destination,
        .width = SCREEN_W,
        .height = SCREEN_H,
    } };

    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);
    drawScaledCard(&surface, source, horizontalPlacement(0.0, 0.0));

    const physical = atlas.sourcePixelPosition(.software, SCREEN_W, SCREEN_H, 376, 254);
    const pixel = destination[@as(usize, @intCast(physical.y)) * SCREEN_W + @as(usize, @intCast(physical.x))];
    try std.testing.expectEqual(@as(u8, 0xff), pixel.r);
}

test "scaled card reverses software-rotated source for hardware targets" {
    const source_len = @as(usize, art_mod.CARD_SEL_W) * art_mod.CARD_SEL_H * 4;
    const source = try std.testing.allocator.alloc(u8, source_len);
    defer std.testing.allocator.free(source);
    @memset(source, 0);
    const source_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, source);
    source_pixels[0] = .{ .b = 0, .g = 0, .r = 0xff, .a = 0xff };
    source_pixels[source_pixels.len - 1] = .{ .b = 0xff, .g = 0, .r = 0, .a = 0xff };

    const destination = try std.testing.allocator.alloc(z2d.pixel.ARGB, SCREEN_W * SCREEN_H);
    defer std.testing.allocator.free(destination);
    @memset(destination, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
    var surface: z2d.Surface = .{ .image_surface_argb = .{
        .buf = destination,
        .width = SCREEN_W,
        .height = SCREEN_H,
    } };

    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.hardware);
    drawScaledCard(&surface, source[0 .. source.len - 1], horizontalPlacement(0.0, 0.0));
    try std.testing.expectEqual(@as(u8, 0), destination[74 * SCREEN_W + 196].b);

    drawScaledCard(&surface, source, horizontalPlacement(0.0, 0.0));
    const pixel = destination[74 * SCREEN_W + 196];
    try std.testing.expectEqual(@as(u8, 0xff), pixel.b);
}

test "scaled cached artwork preserves asymmetric orientation on both targets" {
    const source_len = @as(usize, art_mod.CARD_SEL_W) * art_mod.CARD_SEL_H * 4;
    const source = try std.testing.allocator.alloc(u8, source_len);
    defer std.testing.allocator.free(source);
    const source_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, source);
    const destination = try std.testing.allocator.alloc(z2d.pixel.ARGB, SCREEN_W * SCREEN_H);
    defer std.testing.allocator.free(destination);
    var surface: z2d.Surface = .{ .image_surface_argb = .{
        .buf = destination,
        .width = SCREEN_W,
        .height = SCREEN_H,
    } };

    const logical_corners = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0xe1, .a = 0xff },
        .{ .b = 0x33, .g = 0x44, .r = 0xe2, .a = 0xff },
        .{ .b = 0x55, .g = 0x66, .r = 0xe3, .a = 0xff },
        .{ .b = 0x77, .g = 0x88, .r = 0xe4, .a = 0xff },
    };
    const logical_positions = [_][2]i32{
        .{ @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y) },
        .{ @intFromFloat(H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) - 1.0), @intFromFloat(H_SEL_Y) },
        .{ @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) - 1.0) },
        .{ @intFromFloat(H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) - 1.0), @intFromFloat(H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) - 1.0) },
    };

    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    @memset(source_pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
    source_pixels[0] = logical_corners[3];
    source_pixels[art_mod.CARD_SEL_W - 1] = logical_corners[2];
    source_pixels[(art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W] = logical_corners[1];
    source_pixels[source_pixels.len - 1] = logical_corners[0];

    for ([_]atlas.PixelTarget{ .software, .hardware }) |target| {
        @memset(destination, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
        atlas.setPixelTarget(target);
        drawScaledCard(&surface, source, horizontalPlacement(0.0, 0.0));
        for (logical_corners, logical_positions) |expected, position| {
            const actual = logicalCardPixel(
                destination,
                target,
                position[0],
                position[1],
            );
            try std.testing.expectEqual(expected, actual);
        }
    }
}

test "center blit keeps cached artwork orientation on both targets" {
    const source_len = @as(usize, art_mod.CARD_SEL_W) * art_mod.CARD_SEL_H * 4;
    const source = try std.testing.allocator.alloc(u8, source_len);
    defer std.testing.allocator.free(source);
    const source_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, source);
    @memset(source_pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
    const logical_corners = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0xd1, .a = 0xff },
        .{ .b = 0x33, .g = 0x44, .r = 0xd2, .a = 0xff },
        .{ .b = 0x55, .g = 0x66, .r = 0xd3, .a = 0xff },
        .{ .b = 0x77, .g = 0x88, .r = 0xd4, .a = 0xff },
    };
    const logical_positions = [_][2]i32{
        .{ @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y) },
        .{ @intFromFloat(H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) - 1.0), @intFromFloat(H_SEL_Y) },
        .{ @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) - 1.0) },
        .{ @intFromFloat(H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) - 1.0), @intFromFloat(H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) - 1.0) },
    };
    source_pixels[0] = logical_corners[3];
    source_pixels[art_mod.CARD_SEL_W - 1] = logical_corners[2];
    source_pixels[(art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W] = logical_corners[1];
    source_pixels[source_pixels.len - 1] = logical_corners[0];

    const destination = try std.testing.allocator.alloc(z2d.pixel.ARGB, SCREEN_W * SCREEN_H);
    defer std.testing.allocator.free(destination);
    var surface: z2d.Surface = .{ .image_surface_argb = .{
        .buf = destination,
        .width = SCREEN_W,
        .height = SCREEN_H,
    } };
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    for ([_]atlas.PixelTarget{ .software, .hardware }) |target| {
        @memset(destination, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
        atlas.setPixelTarget(target);
        blitCard(&surface, source, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H, true, @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y));
        for (logical_corners, logical_positions) |expected, position| {
            try std.testing.expectEqual(expected, logicalCardPixel(destination, target, position[0], position[1]));
        }
    }
}

test "vertical covers stay wholly inside their panel throughout movement and transitions" {
    for ([_]TestLayout{ TestLayout.init(752, 560, 2), TestLayout.init(1025, 769, 3), TestLayout.init(752, 560, 1) }) |layout| {
        for (0..101) |step| {
            const position = @as(f32, @floatFromInt(step)) / 50 - 1;
            for ([_]f64{ -2000, -70, 0, 70, 2000 }) |offset| {
                const rect = subject.verticalCardRect(layout, position, offset);
                try std.testing.expect(rect.x >= @as(i32, @intCast(layout.origin_x + layout.px(layout.viewport_width) * 3 / 5)));
                try std.testing.expect(rect.y >= @as(i32, @intCast(layout.origin_y + layout.px(32))));
                try std.testing.expect(@as(i64, rect.x) + rect.width <= layout.origin_x + layout.px(layout.viewport_width));
                try std.testing.expect(@as(i64, rect.y) + rect.height <= layout.origin_y + layout.px(layout.viewport_height - 28));
            }
        }
    }
    const layout = TestLayout.init(752, 560, 2);
    const top = subject.verticalCardRect(layout, -1, 0);
    const center = subject.verticalCardRect(layout, 0, 0);
    const bottom = subject.verticalCardRect(layout, 1, 0);
    try std.testing.expectEqual(@as(i32, 64), top.y);
    try std.testing.expectEqual(@as(i32, 156), center.y);
    try std.testing.expectEqual(@as(i32, 247), bottom.y);
    try std.testing.expectEqual(@as(u32, 257), center.width);
}

fn panelCardPixel(
    comptime panel: device.PanelOrientation,
    destination: []const z2d.pixel.ARGB,
    target: atlas.PixelTarget,
    logical_x: i32,
    logical_y: i32,
) z2d.pixel.ARGB {
    const physical = atlas.sourcePixelPositionFor(panel, target, SCREEN_W, SCREEN_H, logical_x, logical_y);
    return destination[@as(usize, @intCast(physical.y)) * SCREEN_W + @as(usize, @intCast(physical.x))];
}

test "native-order card sources reach logical positions for every orientation" {
    const card_w = art_mod.CARD_SEL_W;
    const card_h = art_mod.CARD_SEL_H;
    const source = try std.testing.allocator.alloc(u8, @as(usize, card_w) * card_h * 4);
    defer std.testing.allocator.free(source);
    const source_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, source);
    const destination = try std.testing.allocator.alloc(z2d.pixel.ARGB, SCREEN_W * SCREEN_H);
    defer std.testing.allocator.free(destination);
    var surface: z2d.Surface = .{ .image_surface_argb = .{ .buf = destination, .width = SCREEN_W, .height = SCREEN_H } };
    const corners = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0xc1, .a = 0xff },
        .{ .b = 0x33, .g = 0x44, .r = 0xc2, .a = 0xff },
        .{ .b = 0x55, .g = 0x66, .r = 0xc3, .a = 0xff },
        .{ .b = 0x77, .g = 0x88, .r = 0xc4, .a = 0xff },
    };
    const local = [_][2]u32{ .{ 0, 0 }, .{ card_w - 1, 0 }, .{ 0, card_h - 1 }, .{ card_w - 1, card_h - 1 } };
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);

    inline for ([_]device.PanelOrientation{ .rotated_180, .upright }) |panel| {
        @memset(source_pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
        for (corners, local) |pixel, at| {
            const native = device.panel_order.point(panel, at[0], at[1], card_w, card_h);
            source_pixels[@as(usize, native.y) * card_w + native.x] = pixel;
        }
        for ([_]atlas.PixelTarget{ .software, .hardware }) |target| {
            for ([_]bool{ false, true }) |blit| {
                @memset(destination, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
                atlas.setPixelTarget(target);
                if (blit) {
                    subject.TestAccess.blitCardFor(panel, &surface, source, card_w, card_h, true, @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y));
                } else {
                    subject.TestAccess.drawScaledImageNativeFor(panel, &surface, source, card_w, card_h, horizontalPlacement(0.0, 0.0), SCREEN_W, SCREEN_H, 0, 0, SCREEN_W, SCREEN_H, 255, 255);
                }
                for (corners, local) |expected, at| {
                    const x: i32 = @as(i32, @intFromFloat(H_SEL_X)) + @as(i32, @intCast(at[0]));
                    const y: i32 = @as(i32, @intFromFloat(H_SEL_Y)) + @as(i32, @intCast(at[1]));
                    try std.testing.expectEqual(expected, panelCardPixel(panel, destination, target, x, y));
                }
            }
        }
    }
}

test "vertical cover rect clears the scroll bar" {
    for ([_]TestLayout{ TestLayout.init(752, 560, 2), TestLayout.init(1024, 768, 3) }) |layout| {
        for ([_]f32{ -1, 0, 1 }) |position| {
            const rect = subject.verticalCardRect(layout, position, 0);
            try std.testing.expect(@as(i64, rect.x) + rect.width <= @as(i64, layout.origin_x + layout.px(layout.viewport_width) - layout.px(14)));
        }
    }
}

test "software blit scales colour by brightness and keeps alpha" {
    const allocator = std.testing.allocator;
    const card_w = art_mod.CARD_SEL_W;
    const card_h = art_mod.CARD_SEL_H;
    const source = try allocator.alloc(u8, @as(usize, card_w) * card_h * 4);
    defer allocator.free(source);
    const source_pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, source);
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, SCREEN_W, SCREEN_H);
    defer surface.deinit(allocator);
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);
    const x: i32 = @intFromFloat(H_SEL_X + 10);
    const y: i32 = @intFromFloat(H_SEL_Y + 10);

    const cases = [_]struct { src: z2d.pixel.ARGB, opacity: u8, brightness: u8, expected: z2d.pixel.ARGB }{
        // Full brightness copies the source unchanged.
        .{ .src = .{ .r = 200, .g = 100, .b = 50, .a = 255 }, .opacity = 255, .brightness = 255, .expected = .{ .r = 200, .g = 100, .b = 50, .a = 255 } },
        // Opaque but dimmed still darkens.
        .{ .src = .{ .r = 200, .g = 100, .b = 50, .a = 255 }, .opacity = 255, .brightness = 128, .expected = .{ .r = 100, .g = 50, .b = 25, .a = 255 } },
        // Premultiplied half-alpha source over black: colour halves, alpha unchanged.
        .{ .src = .{ .r = 100, .g = 50, .b = 24, .a = 128 }, .opacity = 255, .brightness = 128, .expected = .{ .r = 50, .g = 25, .b = 12, .a = 255 } },
        // Transition opacity still applies on top of brightness.
        .{ .src = .{ .r = 200, .g = 100, .b = 50, .a = 255 }, .opacity = 128, .brightness = 128, .expected = .{ .r = 50, .g = 25, .b = 13, .a = 255 } },
    };
    for (cases) |case| {
        @memset(surface.image_surface_argb.buf, .{ .b = 0, .g = 0, .r = 0, .a = 255 });
        @memset(source_pixels, case.src);
        subject.TestAccess.drawScaledImageNativeFor(device.config.panel_orientation, &surface, source, card_w, card_h, horizontalPlacement(0.0, 0.0), SCREEN_W, SCREEN_H, 0, 0, SCREEN_W, SCREEN_H, case.opacity, case.brightness);
        const pixel = logicalCardPixel(surface.image_surface_argb.buf, .software, x, y);
        inline for (.{ "r", "g", "b", "a" }) |channel| {
            try std.testing.expect(@abs(@as(i32, @field(pixel, channel)) - @as(i32, @field(case.expected, channel))) <= 1);
        }
    }
}
