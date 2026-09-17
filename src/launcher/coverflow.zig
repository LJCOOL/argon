//! Defines coverflow geometry and card rendering.

const std = @import("std");
const z2d = @import("z2d");
const art_mod = @import("art");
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

/// Sets save-browser panel origin.
pub const SS_PANEL_X: i32 = 300;

/// Sets save-browser panel width.
pub const SS_PANEL_W: u32 = 452;

/// Sets save-browser panel height.
pub const SS_PANEL_H: u32 = 560;

/// Sets save-browser card width.
pub const SS_CARD_W: u32 = 412;

/// Sets save-browser card height.
pub const SS_CARD_H: u32 = 307;

const SS_GAP: i32 = 16;

/// Sets save-browser selected-card position.
pub const SS_SEL_Y: i32 = 126;

/// Sets save-browser preceding-card position.
pub const SS_ABOVE_Y: i32 = SS_SEL_Y - SS_GAP - @as(i32, @intCast(SS_CARD_H));

/// Sets save-browser following-card position.
pub const SS_BELOW_Y: i32 = SS_SEL_Y + @as(i32, @intCast(SS_CARD_H)) + SS_GAP;

/// Gives save-browser card movement distance.
pub const SS_CARD_STEP: i32 = SS_BELOW_Y - SS_SEL_Y;

const H_SEL_X: f32 = 256.0;
const H_SEL_Y: f32 = 82.0;
const H_SIDE_STEP: f32 = 188.0;
const H_SIDE_SCALE: f32 = 0.78;
const H_SIDE_ANGLE_DEG: f32 = 58.0;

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
    side_angle_deg: f32,
};

const ProjectedSourceOrientation = enum {
    software_rotated,
    card_local,
};

const HorizontalCard = struct {
    rom_index: usize,
    relative: f32,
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

fn horizontalPlacement(relative: f32, offset_x: f32) HorizontalPlacement {
    const clamped_relative = @max(-1.0, @min(1.0, relative));
    const side_factor = @abs(clamped_relative);
    const center_quad: Quad = .{
        .{ .x = H_SEL_X, .y = H_SEL_Y },
        .{ .x = H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)), .y = H_SEL_Y },
        .{ .x = H_SEL_X + @as(f32, @floatFromInt(art_mod.CARD_SEL_W)), .y = H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) },
        .{ .x = H_SEL_X, .y = H_SEL_Y + @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) },
    };

    const side_width = @as(f32, @floatFromInt(art_mod.CARD_SEL_W)) * H_SIDE_SCALE;
    const side_height = @as(f32, @floatFromInt(art_mod.CARD_SEL_H)) * H_SIDE_SCALE;
    const side_top = H_SEL_Y + (@as(f32, @floatFromInt(art_mod.CARD_SEL_H)) - side_height) / 2.0;
    const side_bottom = side_top + side_height;
    const side_inner_x = H_SEL_X + H_SIDE_STEP;
    const angle_radians = H_SIDE_ANGLE_DEG * std.math.pi / 180.0;
    const side_outer_bottom_x = side_inner_x + side_width * @cos(angle_radians);
    const right_quad: Quad = .{
        .{ .x = side_inner_x, .y = side_top },
        .{ .x = side_inner_x + side_width, .y = side_top },
        .{ .x = side_outer_bottom_x, .y = side_bottom },
        .{ .x = side_inner_x, .y = side_bottom },
    };
    const left_quad: Quad = .{
        .{ .x = 752.0 - right_quad[1].x, .y = right_quad[1].y },
        .{ .x = 752.0 - right_quad[0].x, .y = right_quad[0].y },
        .{ .x = 752.0 - right_quad[3].x, .y = right_quad[3].y },
        .{ .x = 752.0 - right_quad[2].x, .y = right_quad[2].y },
    };

    const endpoint = if (clamped_relative < 0.0) left_quad else right_quad;
    var quad: Quad = .{
        lerpPoint(center_quad[0], endpoint[0], side_factor),
        lerpPoint(center_quad[1], endpoint[1], side_factor),
        lerpPoint(center_quad[2], endpoint[2], side_factor),
        lerpPoint(center_quad[3], endpoint[3], side_factor),
    };
    for (&quad) |*point| point.x += offset_x;
    return .{
        .quad = quad,
        .bounds = quadBounds(quad),
        .width = lerp(@as(f32, @floatFromInt(art_mod.CARD_SEL_W)), side_width, side_factor),
        .height = lerp(@as(f32, @floatFromInt(art_mod.CARD_SEL_H)), side_height, side_factor),
        .scale = lerp(1.0, H_SIDE_SCALE, side_factor),
        .side_angle_deg = H_SIDE_ANGLE_DEG * side_factor,
    };
}

fn horizontalDrawOrder(relative: [3]f32) [3]usize {
    var order = [_]usize{ 0, 1, 2 };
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

fn inverseBilinear(quad: Quad, point: Point) ?Point {
    const origin = quad[0];
    const along_u = Point{ .x = quad[1].x - origin.x, .y = quad[1].y - origin.y };
    const along_v = Point{ .x = quad[3].x - origin.x, .y = quad[3].y - origin.y };
    const cross_term = Point{
        .x = origin.x - quad[1].x - quad[3].x + quad[2].x,
        .y = origin.y - quad[1].y - quad[3].y + quad[2].y,
    };

    var uv = Point{ .x = 0.5, .y = 0.5 };
    for (0..8) |_| {
        const mapped = Point{
            .x = origin.x + along_u.x * uv.x + along_v.x * uv.y + cross_term.x * uv.x * uv.y,
            .y = origin.y + along_u.y * uv.x + along_v.y * uv.y + cross_term.y * uv.x * uv.y,
        };
        const mapping_error = Point{ .x = mapped.x - point.x, .y = mapped.y - point.y };
        const derivative_u = Point{
            .x = along_u.x + cross_term.x * uv.y,
            .y = along_u.y + cross_term.y * uv.y,
        };
        const derivative_v = Point{
            .x = along_v.x + cross_term.x * uv.x,
            .y = along_v.y + cross_term.y * uv.x,
        };
        const determinant = derivative_u.x * derivative_v.y - derivative_u.y * derivative_v.x;
        if (@abs(determinant) < 0.0001) return null;

        const delta_u = (mapping_error.x * derivative_v.y - mapping_error.y * derivative_v.x) / determinant;
        const delta_v = (derivative_u.x * mapping_error.y - derivative_u.y * mapping_error.x) / determinant;
        uv.x -= delta_u;
        uv.y -= delta_v;
    }
    return uv;
}

fn drawProjectedCard(
    dst_sfc: *z2d.Surface,
    source: []const u8,
    placement: HorizontalPlacement,
    source_orientation: ProjectedSourceOrientation,
) void {
    const card_w = art_mod.CARD_SEL_W;
    const card_h = art_mod.CARD_SEL_H;
    const expected_byte_len = @as(usize, card_w) * @as(usize, card_h) * 4;
    if (source.len != expected_byte_len) return;

    const source_pixels = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(source.ptr)))[0 .. source.len / @sizeOf(z2d.pixel.ARGB)];
    const dst_buf = dst_sfc.image_surface_argb.buf;
    const min_x_f = @max(0.0, @floor(placement.bounds.min_x));
    const min_y_f = @max(0.0, @floor(placement.bounds.min_y));
    const max_x_f = @min(@as(f32, @floatFromInt(SCREEN_W - 1)), @ceil(placement.bounds.max_x));
    const max_y_f = @min(@as(f32, @floatFromInt(SCREEN_H - 1)), @ceil(placement.bounds.max_y));
    if (min_x_f > max_x_f or min_y_f > max_y_f) return;

    const min_x: i32 = @intFromFloat(min_x_f);
    const min_y: i32 = @intFromFloat(min_y_f);
    const max_x: i32 = @intFromFloat(max_x_f);
    const max_y: i32 = @intFromFloat(max_y_f);
    var logical_y = min_y;
    while (logical_y <= max_y) : (logical_y += 1) {
        var logical_x = min_x;
        while (logical_x <= max_x) : (logical_x += 1) {
            const uv = inverseBilinear(placement.quad, .{
                .x = @as(f32, @floatFromInt(logical_x)) + 0.5,
                .y = @as(f32, @floatFromInt(logical_y)) + 0.5,
            }) orelse {
                continue;
            };
            if (uv.x < 0.0 or uv.x > 1.0 or uv.y < 0.0 or uv.y > 1.0) continue;

            var source_x: u32 = @intFromFloat(@round(uv.x * @as(f32, @floatFromInt(card_w - 1))));
            var source_y: u32 = @intFromFloat(@round(uv.y * @as(f32, @floatFromInt(card_h - 1))));
            // The cache scaler reverses both axes. sourcePixelPosition maps the
            // logical destination into either target buffer, so cached art
            // needs the same source correction for both targets. Card-local
            // placeholder pixels already use logical card order.
            const reverse_source = switch (source_orientation) {
                .software_rotated => true,
                .card_local => false,
            };
            if (reverse_source) {
                source_x = card_w - 1 - source_x;
                source_y = card_h - 1 - source_y;
            }
            const src = source_pixels[@as(usize, source_y) * card_w + source_x];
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

fn logicalProjectedPixel(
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

test "horizontal draw order puts distant cards behind near cards" {
    const order = horizontalDrawOrder(.{ -1.0, 0.0, 1.0 });
    try std.testing.expectEqual(@as(usize, 0), order[0]);
    try std.testing.expectEqual(@as(usize, 2), order[1]);
    try std.testing.expectEqual(@as(usize, 1), order[2]);
}

test "projected card samples source pixels through logical coordinates" {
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
    drawProjectedCard(&surface, source, horizontalPlacement(0.0, 0.0), .software_rotated);

    const physical = atlas.sourcePixelPosition(.software, SCREEN_W, SCREEN_H, 376, 262);
    const pixel = destination[@as(usize, @intCast(physical.y)) * SCREEN_W + @as(usize, @intCast(physical.x))];
    try std.testing.expectEqual(@as(u8, 0xff), pixel.r);
}

test "projected card reverses software-rotated source for hardware targets" {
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
    drawProjectedCard(&surface, source[0 .. source.len - 1], horizontalPlacement(0.0, 0.0), .software_rotated);
    try std.testing.expectEqual(@as(u8, 0), destination[82 * SCREEN_W + 256].b);

    drawProjectedCard(&surface, source, horizontalPlacement(0.0, 0.0), .software_rotated);
    const pixel = destination[82 * SCREEN_W + 256];
    try std.testing.expectEqual(@as(u8, 0xff), pixel.b);
}

test "projected cached and placeholder sources preserve asymmetric orientation on both targets" {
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
    for ([_]ProjectedSourceOrientation{ .software_rotated, .card_local }) |source_orientation| {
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
            drawProjectedCard(&surface, source, horizontalPlacement(0.0, 0.0), source_orientation);
            for (logical_corners, logical_positions) |expected, position| {
                const actual = logicalProjectedPixel(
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
            try std.testing.expectEqual(expected, logicalProjectedPixel(destination, target, position[0], position[1]));
        }
    }
}

test "projected card-local placeholder preserves orientation on both targets" {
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
        drawProjectedCard(&surface, std.mem.sliceAsBytes(card_pixels[0..]), horizontalPlacement(0.0, 0.0), .card_local);
        for (logical_corners, logical_positions) |expected, position| {
            try std.testing.expectEqual(expected, @as(u32, @bitCast(logicalProjectedPixel(destination, target, position[0], position[1]))));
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
    transition_x: f32,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholders: bool,
) void {
    const placement = horizontalPlacement(relative, transition_x);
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
                    drawProjectedCard(sfc, art_pixels, placement, .software_rotated);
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
    drawProjectedCard(sfc, std.mem.sliceAsBytes(placeholder_pixels[0..]), placement, .card_local);
}

/// Renders a full-width horizontal ROM coverflow with selected artwork, neighbors, and metadata.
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
) void {
    if (roms.len == 0) return;
    _ = pixels;
    _ = screen_width;
    const horizontal_offset: f32 = @floatCast(transition_x);
    const sel = @min(selected, roms.len - 1);

    var cards: [3]HorizontalCard = undefined;
    var present = [_]bool{ false, false, false };
    if (sel > 0) {
        cards[0] = .{
            .rom_index = sel - 1,
            .relative = @as(f32, @floatFromInt(sel - 1)) - current_pos,
        };
        present[0] = true;
    }
    cards[1] = .{
        .rom_index = sel,
        .relative = @as(f32, @floatFromInt(sel)) - current_pos,
    };
    present[1] = true;
    if (sel + 1 < roms.len) {
        cards[2] = .{
            .rom_index = sel + 1,
            .relative = @as(f32, @floatFromInt(sel + 1)) - current_pos,
        };
        present[2] = true;
    }

    var relative: [3]f32 = .{ 0.0, 0.0, 0.0 };
    for (cards, 0..) |card, index| {
        if (present[index]) relative[index] = card.relative;
    }
    const order = horizontalDrawOrder(relative);
    for (order) |slot| {
        if (!present[slot]) continue;
        const card = cards[slot];
        renderHorizontalCard(
            sfc,
            roms[card.rom_index],
            card.rom_index,
            card.relative,
            horizontal_offset,
            art_cache,
            placeholder_style,
            allow_placeholders,
        );
    }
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
    const sel: usize = @min(selected, roms.len - 1);

    const offset: f32 = current_pos - @as(f32, @floatFromInt(sel));
    const pixel_offset_y: i32 = @intFromFloat(offset * @as(f32, @floatFromInt(VERT_CARD_STEP)));

    const dest_x: i32 = @intFromFloat(@as(f64, @floatFromInt(VERT_PANEL_X + @as(i32, @intCast((VERT_PANEL_W - VERT_CARD_W) / 2)))) + media_x);

    if (sel > 0) {
        const above_idx = sel - 1;
        const dest_y = VERT_ABOVE_Y - pixel_offset_y;
        renderVerticalCard(sfc, pixels, screen_width, roms[above_idx], above_idx, dest_x, dest_y, art_cache, placeholder_style, allow_placeholders);
    }

    if (sel + 1 < roms.len) {
        const below_idx = sel + 1;
        const dest_y = VERT_BELOW_Y - pixel_offset_y;
        renderVerticalCard(sfc, pixels, screen_width, roms[below_idx], below_idx, dest_x, dest_y, art_cache, placeholder_style, allow_placeholders);
    }

    {
        const dest_y = VERT_SEL_Y - pixel_offset_y;
        renderVerticalCard(sfc, pixels, screen_width, roms[sel], sel, dest_x, dest_y, art_cache, placeholder_style, allow_placeholders);
    }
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

/// Renders neighboring screenshot cards around selection.
pub fn renderSaveBrowserCoverflow(
    sfc: *z2d.Surface,
    slots: anytype,
    current_pos: f32,
    selected: usize,
    getPixelsFn: *const fn (usize) ?[]const u8,
    media_x: f64,
) void {
    if (slots.len == 0) return;
    const sel: usize = @min(selected, slots.len - 1);

    const offset: f32 = current_pos - @as(f32, @floatFromInt(sel));
    const pixel_offset_y: i32 = @intFromFloat(offset * @as(f32, @floatFromInt(SS_CARD_STEP)));

    const dest_x: i32 = @intFromFloat(@as(f64, @floatFromInt(SS_PANEL_X + @as(i32, @intCast((SS_PANEL_W - SS_CARD_W) / 2)))) + media_x);

    if (sel > 0) {
        const dest_y = SS_ABOVE_Y - pixel_offset_y;
        if (getPixelsFn(sel - 1)) |pixels| {
            blitCard(sfc, pixels, SS_CARD_W, SS_CARD_H, false, dest_x, dest_y);
        }
    }

    if (sel + 1 < slots.len) {
        const dest_y = SS_BELOW_Y - pixel_offset_y;
        if (getPixelsFn(sel + 1)) |pixels| {
            blitCard(sfc, pixels, SS_CARD_W, SS_CARD_H, false, dest_x, dest_y);
        }
    }

    {
        const dest_y = SS_SEL_Y - pixel_offset_y;
        if (getPixelsFn(sel)) |pixels| {
            blitCard(sfc, pixels, SS_CARD_W, SS_CARD_H, false, dest_x, dest_y);
        }
    }
}
