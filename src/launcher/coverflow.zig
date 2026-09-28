//! Defines coverflow geometry and card rendering.

const std = @import("std");
const z2d = @import("z2d");
const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const art_placeholder = @import("art_placeholder");
const atlas = @import("atlas");

const SCREEN_W: u32 = 752;
const SCREEN_H: u32 = 560;

/// Sets vertical cover panel origin.
pub const VERT_PANEL_X: i32 = 452;

/// Sets vertical cover panel width.
pub const VERT_PANEL_W: u32 = 300;

/// Sets vertical cover panel height.
pub const VERT_PANEL_H: u32 = 560;

/// Matches vertical artwork width.
pub const VERT_CARD_W: u32 = art_mod.CARD_SEL_W;
/// Matches vertical artwork height.
pub const VERT_CARD_H: u32 = art_mod.CARD_SEL_H;

const VERT_GAP: i32 = 16;

/// Sets vertical selected-card position.
pub const VERT_SEL_Y: i32 = 100;

/// Sets vertical preceding-card position.
pub const VERT_ABOVE_Y: i32 = VERT_SEL_Y - VERT_GAP - @as(i32, @intCast(VERT_CARD_H));

/// Sets vertical following-card position.
pub const VERT_BELOW_Y: i32 = VERT_SEL_Y + @as(i32, @intCast(VERT_CARD_H)) + VERT_GAP;

/// Gives vertical card movement distance.
pub const VERT_CARD_STEP: i32 = VERT_BELOW_Y - VERT_SEL_Y;

/// Gives vertical interpolation speed.
pub const VERT_LERP_SPEED: f32 = 40.0;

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

const VerticalCard = struct {
    rom_index: usize,
    x: i32,
    y: i32,
};

const VerticalFrame = struct {
    cards: [3]VerticalCard,
    len: u8,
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
) HorizontalPlacement {
    const side_factor = @min(1.0, @abs(relative));
    const card_width = @as(f32, @floatFromInt(card_w));
    const card_height = @as(f32, @floatFromInt(card_h));
    const outer_step = card_width * side_scale + gap;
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
        .{ .x = @as(f32, @floatFromInt(SCREEN_W)) - right_quad[1].x, .y = right_quad[1].y },
        .{ .x = @as(f32, @floatFromInt(SCREEN_W)) - right_quad[0].x, .y = right_quad[0].y },
        .{ .x = @as(f32, @floatFromInt(SCREEN_W)) - right_quad[3].x, .y = right_quad[3].y },
        .{ .x = @as(f32, @floatFromInt(SCREEN_W)) - right_quad[2].x, .y = right_quad[2].y },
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
    );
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

fn verticalFrame(roms_len: usize, current_pos: f32, selected: usize, media_x: f64) VerticalFrame {
    var frame = VerticalFrame{ .cards = undefined, .len = 0 };
    if (roms_len == 0) return frame;
    const sel = @min(selected, roms_len - 1);
    const offset = current_pos - @as(f32, @floatFromInt(sel));
    const pixel_offset_y: i32 = @intFromFloat(offset * @as(f32, @floatFromInt(VERT_CARD_STEP)));
    const dest_x: i32 = @intFromFloat(@as(f64, @floatFromInt(VERT_PANEL_X + @as(i32, @intCast((VERT_PANEL_W - VERT_CARD_W) / 2)))) + media_x);

    if (sel > 0) {
        frame.cards[@intCast(frame.len)] = .{ .rom_index = sel - 1, .x = dest_x, .y = VERT_ABOVE_Y - pixel_offset_y };
        frame.len += 1;
    }
    if (sel + 1 < roms_len) {
        frame.cards[@intCast(frame.len)] = .{ .rom_index = sel + 1, .x = dest_x, .y = VERT_BELOW_Y - pixel_offset_y };
        frame.len += 1;
    }
    frame.cards[@intCast(frame.len)] = .{ .rom_index = sel, .x = dest_x, .y = VERT_SEL_Y - pixel_offset_y };
    frame.len += 1;
    return frame;
}

fn drawScaledImage(
    dst_sfc: *z2d.Surface,
    source: []const u8,
    source_w: u32,
    source_h: u32,
    placement: HorizontalPlacement,
    source_orientation: CardSourceOrientation,
) void {
    const expected_byte_len = @as(usize, source_w) * @as(usize, source_h) * 4;
    if (source.len != expected_byte_len) return;

    const source_pixels = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(source.ptr)))[0 .. source.len / @sizeOf(z2d.pixel.ARGB)];
    const dst_buf = dst_sfc.image_surface_argb.buf;
    const min_x_f = @max(0.0, @floor(placement.bounds.min_x));
    const min_y_f = @max(0.0, @floor(placement.bounds.min_y));
    const max_x_f = @min(@as(f32, @floatFromInt(SCREEN_W - 1)), @ceil(placement.bounds.max_x) - 1.0);
    const max_y_f = @min(@as(f32, @floatFromInt(SCREEN_H - 1)), @ceil(placement.bounds.max_y) - 1.0);
    if (min_x_f > max_x_f or min_y_f > max_y_f) return;

    const min_x: i32 = @intFromFloat(min_x_f);
    const min_y: i32 = @intFromFloat(min_y_f);
    const max_x: i32 = @intFromFloat(max_x_f);
    const max_y: i32 = @intFromFloat(max_y_f);
    const reverse_source = switch (source_orientation) {
        .software_rotated => true,
        .card_local => false,
    };

    var logical_y = min_y;
    while (logical_y <= max_y) : (logical_y += 1) {
        const source_y_ratio = (@as(f32, @floatFromInt(logical_y)) + 0.5 - placement.quad[0].y) / placement.height;
        if (source_y_ratio < 0.0 or source_y_ratio >= 1.0) continue;

        var source_y: u32 = @intFromFloat(@floor(source_y_ratio * @as(f32, @floatFromInt(source_h))));
        if (source_y >= source_h) source_y = source_h - 1;
        if (reverse_source) source_y = source_h - 1 - source_y;

        var logical_x = min_x;
        while (logical_x <= max_x) : (logical_x += 1) {
            const source_x_ratio = (@as(f32, @floatFromInt(logical_x)) + 0.5 - placement.quad[0].x) / placement.width;
            if (source_x_ratio < 0.0 or source_x_ratio >= 1.0) continue;

            var source_x: u32 = @intFromFloat(@floor(source_x_ratio * @as(f32, @floatFromInt(source_w))));
            if (source_x >= source_w) source_x = source_w - 1;
            if (reverse_source) source_x = source_w - 1 - source_x;
            const src = source_pixels[@as(usize, source_y) * source_w + source_x];
            if (src.a == 0) continue;

            const destination = atlas.sourcePixelPosition(atlas.pixelTarget(), SCREEN_W, SCREEN_H, logical_x, logical_y);
            if (destination.x < 0 or destination.y < 0 or destination.x >= @as(i32, @intCast(SCREEN_W)) or destination.y >= @as(i32, @intCast(SCREEN_H))) continue;
            const dst_index = @as(usize, @intCast(destination.y)) * SCREEN_W + @as(usize, @intCast(destination.x));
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
    source_orientation: CardSourceOrientation,
) void {
    drawScaledImage(dst_sfc, source, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H, placement, source_orientation);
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
        std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf)),
        SCREEN_W,
        roms,
        2.0,
        2,
        &cache,
        .{ .background = 0xff101010, .foreground = 0xffffffff, .accent = 0xff4477aa },
        false,
        0.0,
        0.0,
    );

    const background = z2d.pixel.ARGB{ .b = 0x10, .g = 0x10, .r = 0x10, .a = 0xff };
    const samples = [_]struct { x: i32, expected: z2d.pixel.ARGB }{
        .{ .x = 20, .expected = colors[0] },
        .{ .x = 45, .expected = background },
        .{ .x = 100, .expected = colors[1] },
        .{ .x = 248, .expected = background },
        .{ .x = 300, .expected = colors[2] },
        .{ .x = 504, .expected = background },
        .{ .x = 600, .expected = colors[3] },
        .{ .x = 707, .expected = background },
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
    drawScaledCard(&surface, source, horizontalPlacement(0.0, 0.0), .software_rotated);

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
    drawScaledCard(&surface, source[0 .. source.len - 1], horizontalPlacement(0.0, 0.0), .software_rotated);
    try std.testing.expectEqual(@as(u8, 0), destination[82 * SCREEN_W + 256].b);

    drawScaledCard(&surface, source, horizontalPlacement(0.0, 0.0), .software_rotated);
    const pixel = destination[82 * SCREEN_W + 256];
    try std.testing.expectEqual(@as(u8, 0xff), pixel.b);
}

test "scaled cached and placeholder sources preserve asymmetric orientation on both targets" {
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
    for ([_]CardSourceOrientation{ .software_rotated, .card_local }) |source_orientation| {
        @memset(source_pixels, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
        if (source_orientation == .software_rotated) {
            source_pixels[0] = logical_corners[3];
            source_pixels[art_mod.CARD_SEL_W - 1] = logical_corners[2];
            source_pixels[(art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W] = logical_corners[1];
            source_pixels[source_pixels.len - 1] = logical_corners[0];
        } else {
            source_pixels[0] = logical_corners[0];
            source_pixels[art_mod.CARD_SEL_W - 1] = logical_corners[1];
            source_pixels[(art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W] = logical_corners[2];
            source_pixels[source_pixels.len - 1] = logical_corners[3];
        }

        for ([_]atlas.PixelTarget{ .software, .hardware }) |target| {
            @memset(destination, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
            atlas.setPixelTarget(target);
            drawScaledCard(&surface, source, horizontalPlacement(0.0, 0.0), source_orientation);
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

test "scaled card-local placeholder preserves orientation on both targets" {
    const style = art_placeholder.Style{
        .background = 0xff112233,
        .foreground = 0xffffffff,
        .accent = 0xff445566,
    };
    var card_pixels: [art_mod.CARD_SEL_W * art_mod.CARD_SEL_H]u32 = undefined;
    art_placeholder.renderCard(&card_pixels, "A", style);
    const logical_corners = [_]u32{ 0xffe10011, 0xffe20033, 0xffe30055, 0xffe40077 };
    card_pixels[0] = logical_corners[0];
    card_pixels[art_mod.CARD_SEL_W - 1] = logical_corners[1];
    card_pixels[(art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W] = logical_corners[2];
    card_pixels[card_pixels.len - 1] = logical_corners[3];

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
    const logical_positions = [_][2]i32{
        .{ @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y) },
        .{ @intFromFloat(H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) - 1.0), @intFromFloat(H_SEL_Y) },
        .{ @intFromFloat(H_SEL_X), @intFromFloat(H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) - 1.0) },
        .{ @intFromFloat(H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) - 1.0), @intFromFloat(H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) - 1.0) },
    };
    for ([_]atlas.PixelTarget{ .software, .hardware }) |target| {
        @memset(destination, .{ .b = 0, .g = 0, .r = 0, .a = 0 });
        atlas.setPixelTarget(target);
        drawScaledCard(&surface, std.mem.sliceAsBytes(card_pixels[0..]), horizontalPlacement(0.0, 0.0), .card_local);
        for (logical_corners, logical_positions) |expected, position| {
            try std.testing.expectEqual(expected, @as(u32, @bitCast(logicalCardPixel(destination, target, position[0], position[1]))));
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
    placeholder_style: art_placeholder.Style,
    allow_placeholders: bool,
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
                    drawScaledCard(sfc, art_pixels, placement, .software_rotated);
                }
                return;
            }
        }
    }

    var confirmed_missing = false;
    if (art_cache) |cache| confirmed_missing = cache.hasEntry(rom_index, rom.file_path);
    if (!allow_placeholders and !confirmed_missing) return;

    var placeholder_pixels: [art_mod.CARD_SEL_W * art_mod.CARD_SEL_H]u32 = undefined;
    art_placeholder.renderCard(&placeholder_pixels, rom.display_name, placeholder_style);
    drawScaledCard(sfc, std.mem.sliceAsBytes(placeholder_pixels[0..]), placement, .card_local);
}

/// Renders a full-width horizontal ROM coverflow with selected artwork, neighbors, and transition offsets.
pub fn renderHorizontalCoverflow(
    sfc: *z2d.Surface,
    pixels: []u32,
    screen_width: u32,
    roms: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholders: bool,
    transition_x: f64,
    transition_y: f64,
) void {
    if (roms.len == 0) return;
    _ = pixels;
    _ = screen_width;
    const horizontal_offset: f32 = @floatCast(transition_x);
    const vertical_offset: f32 = @floatCast(transition_y);
    const frame = horizontalFrame(roms.len, current_pos, selected);
    for (frame.order) |slot| {
        if (!frame.present[slot]) continue;
        const card = frame.cards[slot];
        const placement = horizontalPlacementWithTransition(card.relative, horizontal_offset, vertical_offset);
        renderHorizontalCard(
            sfc,
            roms[card.rom_index],
            card.rom_index,
            card.relative,
            placement,
            art_cache,
            placeholder_style,
            allow_placeholders,
        );
    }
}

/// Builds a hardware card plan with the current horizontal coverflow geometry.
pub fn buildHorizontalCardPlan(
    roms: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholders: bool,
    transition_x: f64,
    transition_y: f64,
    plan: *art_frame_plan.Plan,
) bool {
    if (roms.len == 0) return false;
    const cache = art_cache orelse return false;
    const frame = horizontalFrame(roms.len, current_pos, selected);
    const horizontal_offset: f32 = @floatCast(transition_x);
    const vertical_offset: f32 = @floatCast(transition_y);
    const palette = art_mod.PlaceholderPalette{
        .background = placeholder_style.background,
        .foreground = placeholder_style.foreground,
        .accent = placeholder_style.accent,
    };
    for (frame.order) |slot| {
        if (!frame.present[slot]) continue;
        const card = frame.cards[slot];
        const placement = horizontalPlacementWithTransition(card.relative, horizontal_offset, vertical_offset);
        const info = cache.getCardSourceInfo(card.rom_index, roms[card.rom_index].file_path, allow_placeholders, palette) orelse return false;
        if (!plan.append(.{
            .source = info.source,
            .logical_rect = horizontalLogicalRect(placement),
            .source_orientation = if (info.kind == .image) .software_rotated else .card_local,
        })) return false;
    }
    return plan.valid;
}

/// Renders artwork and optionally fills cache misses with title placeholders.
pub fn renderVerticalCoverPanel(
    sfc: *z2d.Surface,
    pixels: []u32,
    screen_width: u32,
    roms: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholders: bool,
    media_x: f64,
) void {
    if (roms.len == 0) return;
    const frame = verticalFrame(roms.len, current_pos, selected, media_x);
    for (frame.cards[0..@intCast(frame.len)]) |card| {
        renderVerticalCard(
            sfc,
            pixels,
            screen_width,
            roms[card.rom_index],
            card.rom_index,
            card.x,
            card.y,
            art_cache,
            placeholder_style,
            allow_placeholders,
        );
    }
}

/// Builds a hardware card plan with the current vertical cover positions.
pub fn buildVerticalCardPlan(
    roms: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholders: bool,
    media_x: f64,
    plan: *art_frame_plan.Plan,
) bool {
    if (roms.len == 0) return false;
    const cache = art_cache orelse return false;
    const frame = verticalFrame(roms.len, current_pos, selected, media_x);
    const palette = art_mod.PlaceholderPalette{
        .background = placeholder_style.background,
        .foreground = placeholder_style.foreground,
        .accent = placeholder_style.accent,
    };
    for (frame.cards[0..@intCast(frame.len)]) |card| {
        const info = cache.getCardSourceInfo(card.rom_index, roms[card.rom_index].file_path, allow_placeholders, palette) orelse return false;
        if (!plan.append(.{
            .source = info.source,
            .logical_rect = .{ .x = card.x, .y = card.y, .width = VERT_CARD_W, .height = VERT_CARD_H },
            .source_orientation = if (info.kind == .image) .software_rotated else .card_local,
        })) return false;
    }
    return plan.valid;
}

fn renderVerticalCard(
    sfc: *z2d.Surface,
    pixels: []u32,
    screen_width: u32,
    rom: anytype,
    rom_index: usize,
    dest_x: i32,
    dest_y: i32,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholder: bool,
) void {
    if (art_cache) |cache| {
        if (cache.getPixels(rom_index, rom.file_path)) |art_pixels| {
            blitCard(sfc, art_pixels, VERT_CARD_W, VERT_CARD_H, true, dest_x, dest_y);
            return;
        }
        if (cache.hasEntry(rom_index, rom.file_path)) {
            art_placeholder.render(pixels, screen_width, SCREEN_H, rom.display_name, dest_x, dest_y, placeholder_style);
            return;
        }
    }

    if (allow_placeholder) {
        art_placeholder.render(pixels, screen_width, SCREEN_H, rom.display_name, dest_x, dest_y, placeholder_style);
    }
}
