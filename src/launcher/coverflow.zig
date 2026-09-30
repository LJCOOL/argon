//! Defines coverflow geometry and card rendering.

const std = @import("std");
const z2d = @import("z2d");
const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const atlas = @import("atlas");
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

    fn px(self: @This(), units: u32) u32 {
        return units * self.scale;
    }
};

test "Brick coverflow cards fit centered native viewport and preserve Flip bounds" {
    const flip = horizontalPlacementForLayout(TestLayout.init(752, 560, 2), 0, 0);
    try std.testing.expectEqual(@as(f32, 256), flip.bounds.min_x);
    try std.testing.expectEqual(@as(f32, 82), flip.bounds.min_y);
    try std.testing.expectEqual(@as(f32, 496), flip.bounds.max_x);
    const brick = TestLayout.init(1024, 768, 3);
    for ([_]f32{ -1, 0, 1 }) |relative| {
        const card = horizontalPlacementForLayout(brick, relative, 0);
        try std.testing.expect(card.bounds.min_x >= @as(f32, @floatFromInt(brick.origin_x)));
        try std.testing.expect(card.bounds.max_x <= @as(f32, @floatFromInt(brick.origin_x + brick.px(brick.viewport_width))));
        try std.testing.expect(card.bounds.min_y >= @as(f32, @floatFromInt(brick.origin_y)));
        try std.testing.expect(card.bounds.max_y <= @as(f32, @floatFromInt(brick.origin_y + brick.px(brick.viewport_height))));
    }
    const selected = horizontalPlacementForLayout(brick, 0, 0);
    try std.testing.expectEqual(@as(f32, 360), selected.width);
    try std.testing.expectEqual(@as(f32, 540), selected.height);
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

test "Brick software card pixels match hardware plan rectangle" {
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
    try std.testing.expectEqual(@as(i32, 331), planned.x);
    try std.testing.expectEqual(@as(i32, 123), planned.y);
    try std.testing.expectEqual(@as(u32, 360), planned.width);
    try std.testing.expectEqual(@as(u32, 540), planned.height);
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

const SCREEN_W: u32 = 752;
const SCREEN_H: u32 = 560;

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

const H_SEL_X: f32 = 256.0;
const H_SEL_Y: f32 = 82.0;
const H_SIDE_SCALE: f32 = 0.78;
const H_GAP: f32 = 16.0;

const Point = struct {
    x: f32,
    y: f32,
};

const Bounds = struct {
    min_x: f32,
    min_y: f32,
    max_x: f32,
    max_y: f32,
};

const Quad = [4]Point;

const HorizontalPlacement = struct {
    quad: Quad,
    bounds: Bounds,
    width: f32,
    height: f32,
    scale: f32,
};

const CardSourceOrientation = art_frame_plan.LayerSourceOrientation;

const HorizontalCard = struct {
    rom_index: usize,
    relative: f32,
};

const HorizontalFrame = struct {
    cards: [5]HorizontalCard,
    present: [5]bool,
    order: [5]usize,
};

fn lerp(a: f32, b: f32, amount: f32) f32 {
    return a + (b - a) * amount;
}

fn lerpPoint(a: Point, b: Point, amount: f32) Point {
    return .{
        .x = lerp(a.x, b.x, amount),
        .y = lerp(a.y, b.y, amount),
    };
}

fn quadBounds(quad: Quad) Bounds {
    var bounds = Bounds{
        .min_x = quad[0].x,
        .min_y = quad[0].y,
        .max_x = quad[0].x,
        .max_y = quad[0].y,
    };
    for (quad[1..]) |point| {
        bounds.min_x = @min(bounds.min_x, point.x);
        bounds.min_y = @min(bounds.min_y, point.y);
        bounds.max_x = @max(bounds.max_x, point.x);
        bounds.max_y = @max(bounds.max_y, point.y);
    }
    return bounds;
}

fn horizontalPlacementFor(
    relative: f32,
    offset_x: f32,
    card_w: u32,
    card_h: u32,
    selected_x: f32,
    selected_y: f32,
    side_scale: f32,
    gap: f32,
    mirror_axis_x: f32,
    stack_step: ?f32,
) HorizontalPlacement {
    const side_factor = @min(1.0, @abs(relative));
    const card_width = @as(f32, @floatFromInt(card_w));
    const card_height = @as(f32, @floatFromInt(card_h));
    const outer_step = stack_step orelse card_width * side_scale + gap;
    const outer_offset = @max(0.0, @abs(relative) - 1.0) * outer_step;
    const center_quad: Quad = .{
        .{ .x = selected_x, .y = selected_y },
        .{ .x = selected_x + card_width, .y = selected_y },
        .{ .x = selected_x + card_width, .y = selected_y + card_height },
        .{ .x = selected_x, .y = selected_y + card_height },
    };

    const side_width = card_width * side_scale;
    const side_height = card_height * side_scale;
    const side_top = selected_y + (card_height - side_height) / 2.0;
    const side_bottom = side_top + side_height;
    const side_inner_x = selected_x + card_width + gap;
    const right_quad: Quad = .{
        .{ .x = side_inner_x, .y = side_top },
        .{ .x = side_inner_x + side_width, .y = side_top },
        .{ .x = side_inner_x + side_width, .y = side_bottom },
        .{ .x = side_inner_x, .y = side_bottom },
    };
    const left_quad: Quad = .{
        .{ .x = mirror_axis_x - right_quad[1].x, .y = right_quad[1].y },
        .{ .x = mirror_axis_x - right_quad[0].x, .y = right_quad[0].y },
        .{ .x = mirror_axis_x - right_quad[3].x, .y = right_quad[3].y },
        .{ .x = mirror_axis_x - right_quad[2].x, .y = right_quad[2].y },
    };

    const endpoint = if (relative < 0.0) left_quad else right_quad;
    var quad: Quad = .{
        lerpPoint(center_quad[0], endpoint[0], side_factor),
        lerpPoint(center_quad[1], endpoint[1], side_factor),
        lerpPoint(center_quad[2], endpoint[2], side_factor),
        lerpPoint(center_quad[3], endpoint[3], side_factor),
    };
    const outward_offset = if (relative < 0.0) -outer_offset else outer_offset;
    for (&quad) |*point| point.x += offset_x + outward_offset;
    return .{
        .quad = quad,
        .bounds = quadBounds(quad),
        .width = lerp(card_width, side_width, side_factor),
        .height = lerp(card_height, side_height, side_factor),
        .scale = lerp(1.0, side_scale, side_factor),
    };
}

fn horizontalPlacement(relative: f32, offset_x: f32) HorizontalPlacement {
    return horizontalPlacementFor(
        relative,
        offset_x,
        art_mod.CARD_SEL_W,
        art_mod.CARD_SEL_H,
        H_SEL_X,
        H_SEL_Y,
        H_SIDE_SCALE,
        H_GAP,
        SCREEN_W,
        null,
    );
}

fn horizontalPlacementForLayout(layout: anytype, relative: f32, offset_x: f32) HorizontalPlacement {
    const factor = @as(f32, @floatFromInt(layout.scale)) / 2.0;
    const viewport_left = @as(f32, @floatFromInt(layout.origin_x));
    const viewport_width = @as(f32, @floatFromInt(layout.px(layout.viewport_width)));
    const selected_width = @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) * factor;
    const selected_x = @floor(viewport_left + (viewport_width - selected_width) / 2.0);
    const side_width = selected_width * H_SIDE_SCALE;
    const gap = H_GAP * factor;
    const right_inner = selected_x + selected_width + gap;
    const stack_step = @max(0.0, viewport_left + viewport_width - side_width - right_inner);
    var placement = horizontalPlacementFor(
        relative,
        0,
        @intFromFloat(selected_width),
        @intFromFloat(@as(f32, @floatFromInt(art_mod.CARD_SEL_H)) * factor),
        selected_x,
        @as(f32, @floatFromInt(layout.origin_y)) + H_SEL_Y * factor,
        H_SIDE_SCALE,
        gap,
        2.0 * viewport_left + viewport_width,
        stack_step,
    );
    const shift = if (placement.bounds.min_x < viewport_left)
        viewport_left - placement.bounds.min_x
    else if (placement.bounds.max_x > viewport_left + viewport_width)
        viewport_left + viewport_width - placement.bounds.max_x
    else
        0.0;
    for (&placement.quad) |*point| point.x += shift + offset_x;
    placement.bounds.min_x += shift + offset_x;
    placement.bounds.max_x += shift + offset_x;
    return placement;
}

fn horizontalDrawOrder(relative: [5]f32) [5]usize {
    var order = [_]usize{ 0, 1, 2, 3, 4 };
    var i: usize = 1;
    while (i < order.len) : (i += 1) {
        const candidate = order[i];
        var j = i;
        while (j > 0 and @abs(relative[order[j - 1]]) < @abs(relative[candidate])) : (j -= 1) {
            order[j] = order[j - 1];
        }
        order[j] = candidate;
    }
    return order;
}

fn horizontalFrame(roms_len: usize, current_pos: f32, selected: usize) HorizontalFrame {
    var frame = HorizontalFrame{
        .cards = std.mem.zeroes([5]HorizontalCard),
        .present = .{ false, false, false, false, false },
        .order = .{ 0, 1, 2, 3, 4 },
    };
    if (roms_len == 0) return frame;

    const sel = @min(selected, roms_len - 1);
    if (sel >= 2) {
        frame.cards[0] = .{ .rom_index = sel - 2, .relative = @as(f32, @floatFromInt(sel - 2)) - current_pos };
        frame.present[0] = true;
    }
    if (sel > 0) {
        frame.cards[1] = .{ .rom_index = sel - 1, .relative = @as(f32, @floatFromInt(sel - 1)) - current_pos };
        frame.present[1] = true;
    }
    frame.cards[2] = .{ .rom_index = sel, .relative = @as(f32, @floatFromInt(sel)) - current_pos };
    frame.present[2] = true;
    if (sel + 1 < roms_len) {
        frame.cards[3] = .{ .rom_index = sel + 1, .relative = @as(f32, @floatFromInt(sel + 1)) - current_pos };
        frame.present[3] = true;
    }
    if (roms_len - sel > 2) {
        frame.cards[4] = .{ .rom_index = sel + 2, .relative = @as(f32, @floatFromInt(sel + 2)) - current_pos };
        frame.present[4] = true;
    }

    var relative: [5]f32 = .{ 0.0, 0.0, 0.0, 0.0, 0.0 };
    for (frame.cards, 0..) |card, index| {
        if (frame.present[index]) relative[index] = card.relative;
    }
    frame.order = horizontalDrawOrder(relative);
    return frame;
}

fn horizontalPlacementWithTransition(relative: f32, transition_x: f32, transition_y: f32) HorizontalPlacement {
    var placement = horizontalPlacement(relative, transition_x);
    placement.bounds.min_y += transition_y;
    placement.bounds.max_y += transition_y;
    for (&placement.quad) |*point| point.y += transition_y;
    return placement;
}

fn horizontalPlacementForLayoutWithTransition(layout: anytype, relative: f32, transition_x: f32, transition_y: f32) HorizontalPlacement {
    var placement = horizontalPlacementForLayout(layout, relative, transition_x);
    placement.bounds.min_y += transition_y;
    placement.bounds.max_y += transition_y;
    for (&placement.quad) |*point| point.y += transition_y;
    return placement;
}

fn horizontalLogicalRect(placement: HorizontalPlacement) art_frame_plan.Rect {
    const min_x = @floor(placement.bounds.min_x);
    const min_y = @floor(placement.bounds.min_y);
    const max_x = @ceil(placement.bounds.max_x);
    const max_y = @ceil(placement.bounds.max_y);
    return .{
        .x = @intFromFloat(min_x),
        .y = @intFromFloat(min_y),
        .width = @intFromFloat(@max(1.0, max_x - min_x)),
        .height = @intFromFloat(@max(1.0, max_y - min_y)),
    };
}

fn requiresViewportCrop(layout: anytype, placement: HorizontalPlacement) bool {
    const left = @as(f32, @floatFromInt(layout.origin_x));
    const top = @as(f32, @floatFromInt(layout.origin_y));
    const right = left + @as(f32, @floatFromInt(layout.px(layout.viewport_width)));
    const bottom = top + @as(f32, @floatFromInt(layout.px(layout.viewport_height)));
    if (layout.origin_x == 0 and layout.origin_y == 0 and right == @as(f32, @floatFromInt(layout.screen_width)) and bottom == @as(f32, @floatFromInt(layout.screen_height))) return false;
    return placement.bounds.min_x < left or placement.bounds.min_y < top or
        placement.bounds.max_x > right or placement.bounds.max_y > bottom;
}

fn drawScaledImage(
    dst_sfc: *z2d.Surface,
    source: []const u8,
    source_w: u32,
    source_h: u32,
    placement: HorizontalPlacement,
) void {
    drawScaledImageNative(dst_sfc, source, source_w, source_h, placement, SCREEN_W, SCREEN_H, 0, 0, SCREEN_W, SCREEN_H);
}

fn drawScaledImageForLayout(dst_sfc: *z2d.Surface, source: []const u8, source_w: u32, source_h: u32, placement: HorizontalPlacement, layout: anytype) void {
    drawScaledImageNative(dst_sfc, source, source_w, source_h, placement, layout.screen_width, layout.screen_height, layout.origin_x, layout.origin_y, layout.origin_x + layout.px(layout.viewport_width), layout.origin_y + layout.px(layout.viewport_height));
}

fn drawScaledImageNative(
    dst_sfc: *z2d.Surface,
    source: []const u8,
    source_w: u32,
    source_h: u32,
    placement: HorizontalPlacement,
    screen_w: u32,
    screen_h: u32,
    clip_left: u32,
    clip_top: u32,
    clip_right: u32,
    clip_bottom: u32,
) void {
    const expected_byte_len = @as(usize, source_w) * @as(usize, source_h) * 4;
    if (source.len != expected_byte_len) return;

    const source_pixels = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(source.ptr)))[0 .. source.len / @sizeOf(z2d.pixel.ARGB)];
    const dst_buf = dst_sfc.image_surface_argb.buf;
    const min_x_f = @max(@as(f32, @floatFromInt(clip_left)), @floor(placement.bounds.min_x));
    const min_y_f = @max(@as(f32, @floatFromInt(clip_top)), @floor(placement.bounds.min_y));
    const max_x_f = @min(@as(f32, @floatFromInt(@min(screen_w, clip_right) - 1)), @ceil(placement.bounds.max_x) - 1.0);
    const max_y_f = @min(@as(f32, @floatFromInt(@min(screen_h, clip_bottom) - 1)), @ceil(placement.bounds.max_y) - 1.0);
    if (min_x_f > max_x_f or min_y_f > max_y_f) return;

    const min_x: i32 = @intFromFloat(min_x_f);
    const min_y: i32 = @intFromFloat(min_y_f);
    const max_x: i32 = @intFromFloat(max_x_f);
    const max_y: i32 = @intFromFloat(max_y_f);
    var logical_y = min_y;
    while (logical_y <= max_y) : (logical_y += 1) {
        const source_y_ratio = (@as(f32, @floatFromInt(logical_y)) + 0.5 - placement.quad[0].y) / placement.height;
        if (source_y_ratio < 0.0 or source_y_ratio >= 1.0) continue;

        var source_y: u32 = @intFromFloat(@floor(source_y_ratio * @as(f32, @floatFromInt(source_h))));
        if (source_y >= source_h) source_y = source_h - 1;
        source_y = source_h - 1 - source_y;

        var logical_x = min_x;
        while (logical_x <= max_x) : (logical_x += 1) {
            const source_x_ratio = (@as(f32, @floatFromInt(logical_x)) + 0.5 - placement.quad[0].x) / placement.width;
            if (source_x_ratio < 0.0 or source_x_ratio >= 1.0) continue;

            var source_x: u32 = @intFromFloat(@floor(source_x_ratio * @as(f32, @floatFromInt(source_w))));
            if (source_x >= source_w) source_x = source_w - 1;
            source_x = source_w - 1 - source_x;
            const src = source_pixels[@as(usize, source_y) * source_w + source_x];
            if (src.a == 0) continue;

            const destination = atlas.sourcePixelPosition(atlas.pixelTarget(), screen_w, screen_h, logical_x, logical_y);
            if (destination.x < 0 or destination.y < 0 or destination.x >= @as(i32, @intCast(screen_w)) or destination.y >= @as(i32, @intCast(screen_h))) continue;
            const dst_index = @as(usize, @intCast(destination.y)) * screen_w + @as(usize, @intCast(destination.x));
            if (dst_index >= dst_buf.len) continue;
            if (src.a == 0xff) {
                dst_buf[dst_index] = src;
            } else {
                dst_sfc.compositeStride(destination.x, destination.y, 1, src.asPixel(), .src_over, 255);
            }
        }
    }
}

fn drawScaledCard(
    dst_sfc: *z2d.Surface,
    source: []const u8,
    placement: HorizontalPlacement,
) void {
    drawScaledImage(dst_sfc, source, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H, placement);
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
    try std.testing.expectEqual(@as(f32, 256.0), placement.quad[0].x);
    try std.testing.expectEqual(@as(f32, 82.0), placement.quad[0].y);
    try std.testing.expectEqual(@as(f32, 240.0), placement.width);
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

test "horizontal placements leave a gap between adjacent cards" {
    const center = horizontalPlacement(0.0, 0.0);
    const near_right = horizontalPlacement(1.0, 0.0);
    const outer_right = horizontalPlacement(2.0, 0.0);
    try std.testing.expectApproxEqAbs(16.0, near_right.quad[0].x - center.quad[1].x, 0.01);
    try std.testing.expectApproxEqAbs(16.0, outer_right.quad[0].x - near_right.quad[1].x, 0.01);

    const near_left = horizontalPlacement(-1.0, 0.0);
    const outer_left = horizontalPlacement(-2.0, 0.0);
    try std.testing.expectApproxEqAbs(16.0, center.quad[0].x - near_left.quad[1].x, 0.01);
    try std.testing.expectApproxEqAbs(16.0, near_left.quad[0].x - outer_left.quad[1].x, 0.01);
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

test "horizontal coverflow draws the second flanking card" {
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
    );

    const background = z2d.pixel.ARGB{ .b = 0x10, .g = 0x10, .r = 0x10, .a = 0xff };
    const samples = [_]struct { x: i32, expected: z2d.pixel.ARGB }{
        .{ .x = 20, .expected = colors[0] },
        .{ .x = 45, .expected = colors[0] },
        .{ .x = 100, .expected = colors[1] },
        .{ .x = 248, .expected = background },
        .{ .x = 300, .expected = colors[2] },
        .{ .x = 504, .expected = background },
        .{ .x = 600, .expected = colors[3] },
        .{ .x = 707, .expected = colors[4] },
        .{ .x = 740, .expected = colors[4] },
    };
    for (samples) |sample| {
        try std.testing.expectEqual(sample.expected, logicalCardPixel(surface.image_surface_argb.buf, .software, sample.x, 200));
    }
}

test "horizontal draw order puts distant cards behind near cards" {
    const order = horizontalDrawOrder(.{ -2.0, -1.0, 0.0, 1.0, 2.0 });
    try std.testing.expectEqual(@as(usize, 0), order[0]);
    try std.testing.expectEqual(@as(usize, 4), order[1]);
    try std.testing.expectEqual(@as(usize, 1), order[2]);
    try std.testing.expectEqual(@as(usize, 3), order[3]);
    try std.testing.expectEqual(@as(usize, 2), order[4]);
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

    const physical = atlas.sourcePixelPosition(.software, SCREEN_W, SCREEN_H, 376, 262);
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
    try std.testing.expectEqual(@as(u8, 0), destination[82 * SCREEN_W + 256].b);

    drawScaledCard(&surface, source, horizontalPlacement(0.0, 0.0));
    const pixel = destination[82 * SCREEN_W + 256];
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

fn blitCard(
    dst_sfc: *z2d.Surface,
    art_pixels: []const u8,
    card_w: u32,
    card_h: u32,
    source_is_software_rotated: bool,
    dest_x: i32,
    dest_y: i32,
) void {
    const expected_byte_len = @as(usize, card_w) * @as(usize, card_h) * 4;
    if (art_pixels.len != expected_byte_len) return;

    const art_argb_aligned = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(art_pixels.ptr)))[0 .. art_pixels.len / @sizeOf(z2d.pixel.ARGB)];

    var art_sfc: z2d.Surface = .{ .image_surface_argb = .{
        .buf = @constCast(art_argb_aligned),
        .width = @intCast(card_w),
        .height = @intCast(card_h),
    } };

    if (atlas.pixelTarget() == .hardware and source_is_software_rotated) {
        const source = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(art_pixels.ptr)))[0 .. art_pixels.len / @sizeOf(z2d.pixel.ARGB)];
        const dst_buf = dst_sfc.image_surface_argb.buf;
        for (0..card_h) |logical_y| {
            for (0..card_w) |logical_x| {
                const dst_x = dest_x + @as(i32, @intCast(logical_x));
                const dst_y = dest_y + @as(i32, @intCast(logical_y));
                if (dst_x < 0 or dst_y < 0 or dst_x >= @as(i32, @intCast(SCREEN_W)) or dst_y >= @as(i32, @intCast(SCREEN_H))) continue;

                const source_x = card_w - 1 - @as(u32, @intCast(logical_x));
                const source_y = card_h - 1 - @as(u32, @intCast(logical_y));
                const src = source[@as(usize, source_y) * card_w + source_x];
                if (src.a == 0) continue;
                const dst_index = @as(usize, @intCast(dst_y)) * SCREEN_W + @as(usize, @intCast(dst_x));
                if (src.a == 0xFF) {
                    dst_buf[dst_index] = src;
                } else {
                    dst_sfc.compositeStride(dst_x, dst_y, 1, src.asPixel(), .src_over, 255);
                }
            }
        }
        return;
    }

    const destination = atlas.sourceRectOrigin(atlas.pixelTarget(), SCREEN_W, SCREEN_H, dest_x, dest_y, card_w, card_h);
    dst_sfc.composite(&art_sfc, .src_over, destination.x, destination.y, .{});
}

fn renderHorizontalCard(
    sfc: *z2d.Surface,
    rom: anytype,
    rom_index: usize,
    relative: f32,
    placement: HorizontalPlacement,
    art_cache: ?*const art_mod.ArtCache,
) void {
    const expected_byte_len = @as(usize, art_mod.CARD_SEL_W) * @as(usize, art_mod.CARD_SEL_H) * 4;

    if (art_cache) |cache| {
        if (cache.getPixels(rom_index, rom.file_path)) |art_pixels| {
            if (art_pixels.len == expected_byte_len) {
                if (relative == 0.0) {
                    blitCard(
                        sfc,
                        art_pixels,
                        art_mod.CARD_SEL_W,
                        art_mod.CARD_SEL_H,
                        true,
                        @intFromFloat(placement.quad[0].x),
                        @intFromFloat(placement.quad[0].y),
                    );
                } else {
                    drawScaledCard(sfc, art_pixels, placement);
                }
                return;
            }
        }
    }
}

/// Renders a full-width horizontal ROM coverflow with selected artwork, neighbors, and transition offsets.
pub fn renderHorizontalCoverflow(
    sfc: *z2d.Surface,
    layout: anytype,
    roms: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    transition_x: f64,
    transition_y: f64,
) void {
    if (roms.len == 0) return;
    const horizontal_offset: f32 = @floatCast(transition_x);
    const vertical_offset: f32 = @floatCast(transition_y);
    const frame = horizontalFrame(roms.len, current_pos, selected);
    for (frame.order) |slot| {
        if (!frame.present[slot]) continue;
        const card = frame.cards[slot];
        const placement = horizontalPlacementForLayoutWithTransition(layout, card.relative, horizontal_offset, vertical_offset);
        const cache = art_cache orelse continue;
        const source = cache.getSource(card.rom_index, roms[card.rom_index].file_path) orelse continue;
        drawScaledImageForLayout(sfc, source.pixels, source.width, source.height, placement, layout);
    }
}

/// Builds a hardware card plan with the current horizontal coverflow geometry.
pub fn buildHorizontalCardPlan(
    roms: anytype,
    layout: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    transition_x: f64,
    transition_y: f64,
    plan: *art_frame_plan.Plan,
) bool {
    if (roms.len == 0) return false;
    const cache = art_cache orelse return false;
    const frame = horizontalFrame(roms.len, current_pos, selected);
    const horizontal_offset: f32 = @floatCast(transition_x);
    const vertical_offset: f32 = @floatCast(transition_y);
    for (frame.order) |slot| {
        if (!frame.present[slot]) continue;
        const card = frame.cards[slot];
        const placement = horizontalPlacementForLayoutWithTransition(layout, card.relative, horizontal_offset, vertical_offset);
        // The hardware card op cannot crop its source. Let the frame loop draw
        // the complete frame in software when a card reaches the viewport remainder.
        if (requiresViewportCrop(layout, placement)) return false;
        const source = cache.getSource(card.rom_index, roms[card.rom_index].file_path) orelse continue;
        if (!plan.append(.{
            .source = source,
            .logical_rect = horizontalLogicalRect(placement),
            .source_orientation = .software_rotated,
        })) return false;
    }
    return plan.valid;
}
