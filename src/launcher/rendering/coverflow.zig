//! Defines coverflow geometry and card rendering.

const std = @import("std");
const z2d = @import("z2d");
const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const atlas = @import("atlas");
const device = @import("device");

const SCREEN_W: u32 = device.config.screen_width;
const SCREEN_H: u32 = device.config.screen_height;

const H_SEL_X: f32 = 196.0;
const H_SEL_Y: f32 = 74.0;
const H_SIDE_SCALE: f32 = 0.78;
const H_GAP: f32 = 16.0;
/// Brightness lost per card of distance from the selected cover.
const H_DISTANCE_FADE: f32 = 0.15;
/// Logical layout units from the footer up to the horizontal title's top edge.
pub const H_TITLE_RISE: u32 = 35;
/// Logical layout units kept between the cover bottom and the title top.
const H_TITLE_GAP: u32 = 4;
/// Logical footer height, matching the shared launcher layout.
const FOOTER_HEIGHT: u32 = 28;

/// Returns the horizontal title's top edge in native pixels, measured up from the footer.
pub fn horizontalTitleTop(layout: anytype) u32 {
    return layout.origin_y + layout.px(layout.viewport_height - FOOTER_HEIGHT - H_TITLE_RISE);
}

/// Returns the scale for selected cover art: the Flip's 2x factor, shrunk when the covers would reach the title.
fn horizontalCoverFactor(layout: anytype) f32 {
    const factor = @as(f32, @floatFromInt(layout.scale)) / 2.0;
    const top = @as(f32, @floatFromInt(layout.origin_y)) + H_SEL_Y * factor;
    const limit = @as(f32, @floatFromInt(horizontalTitleTop(layout) - layout.px(H_TITLE_GAP)));
    return @min(factor, @max(0.0, limit - top) / @as(f32, @floatFromInt(art_mod.CARD_SEL_H)));
}

/// Returns the bottom edge of the selected cover in native pixels.
pub fn horizontalCoverBottom(layout: anytype) u32 {
    const factor = @as(f32, @floatFromInt(layout.scale)) / 2.0;
    const top = @as(f32, @floatFromInt(layout.origin_y)) + H_SEL_Y * factor;
    return @intFromFloat(top + @floor(@as(f32, @floatFromInt(art_mod.CARD_SEL_H)) * horizontalCoverFactor(layout)));
}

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
    cards: [7]HorizontalCard,
    present: [7]bool,
    order: [7]usize,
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
    var placement = horizontalPlacementFor(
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
    const shift = if (placement.bounds.min_x < 0)
        -placement.bounds.min_x
    else if (placement.bounds.max_x > @as(f32, @floatFromInt(SCREEN_W)))
        @as(f32, @floatFromInt(SCREEN_W)) - placement.bounds.max_x
    else
        0.0;
    for (&placement.quad) |*point| point.x += shift;
    placement.bounds.min_x += shift;
    placement.bounds.max_x += shift;
    return placement;
}

fn horizontalPlacementForLayout(layout: anytype, relative: f32, offset_x: f32) HorizontalPlacement {
    const factor = @as(f32, @floatFromInt(layout.scale)) / 2.0;
    const cover_factor = horizontalCoverFactor(layout);
    const viewport_left = @as(f32, @floatFromInt(layout.origin_x));
    const viewport_width = @as(f32, @floatFromInt(layout.px(layout.viewport_width)));
    const selected_width = @floor(@as(f32, @floatFromInt(art_mod.CARD_SEL_W)) * cover_factor);
    const selected_x = @floor(viewport_left + (viewport_width - selected_width) / 2.0);
    const gap = H_GAP * factor;
    const stack_step = gap;
    const side_width_limit = @max(0.0, (viewport_width - selected_width) / 2.0 - gap - stack_step);
    const side_scale = @min(H_SIDE_SCALE, side_width_limit / selected_width);
    var placement = horizontalPlacementFor(
        relative,
        0,
        @intFromFloat(selected_width),
        @intFromFloat(@floor(@as(f32, @floatFromInt(art_mod.CARD_SEL_H)) * cover_factor)),
        selected_x,
        @as(f32, @floatFromInt(layout.origin_y)) + H_SEL_Y * factor,
        side_scale,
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

fn horizontalDrawOrder(relative: [7]f32) [7]usize {
    var order = [_]usize{ 0, 1, 2, 3, 4, 5, 6 };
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
        .cards = std.mem.zeroes([7]HorizontalCard),
        .present = .{ false, false, false, false, false, false, false },
        .order = .{ 0, 1, 2, 3, 4, 5, 6 },
    };
    if (roms_len == 0) return frame;

    const sel = @min(selected, roms_len - 1);
    for (0..frame.cards.len) |slot| {
        const delta: i32 = @as(i32, @intCast(slot)) - 3;
        const distance: usize = @intCast(@abs(delta));
        const rom_index = if (delta < 0) blk: {
            if (sel < distance) continue;
            break :blk sel - distance;
        } else blk: {
            if (distance >= roms_len - sel) continue;
            break :blk sel + distance;
        };
        frame.cards[slot] = .{
            .rom_index = rom_index,
            .relative = @as(f32, @floatFromInt(rom_index)) - current_pos,
        };
        frame.present[slot] = true;
    }

    var relative: [7]f32 = .{ 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    for (frame.cards, 0..) |card, index| {
        if (frame.present[index]) relative[index] = card.relative;
    }
    frame.order = horizontalDrawOrder(relative);
    return frame;
}

fn horizontalScrollOpacity(relative: f32) u8 {
    const edge_fade = std.math.clamp(3.0 - @abs(relative), 0.0, 1.0);
    return @intFromFloat(@round(edge_fade * 255.0));
}

fn horizontalScrollBrightness(relative: f32) u8 {
    const dim = 1.0 - H_DISTANCE_FADE * @abs(relative);
    return @intFromFloat(@round(std.math.clamp(dim, 0.0, 1.0) * 255.0));
}

fn scaleChannel(value: u8, brightness: u8) u8 {
    return @intCast((@as(u16, value) * brightness + 127) / 255);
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
    drawScaledImageNative(dst_sfc, source, source_w, source_h, placement, SCREEN_W, SCREEN_H, 0, 0, SCREEN_W, SCREEN_H, 255, 255);
}

fn drawScaledImageForLayout(dst_sfc: *z2d.Surface, source: []const u8, source_w: u32, source_h: u32, placement: HorizontalPlacement, layout: anytype) void {
    drawScaledImageNative(dst_sfc, source, source_w, source_h, placement, layout.screen_width, layout.screen_height, layout.origin_x, layout.origin_y, layout.origin_x + layout.px(layout.viewport_width), layout.origin_y + layout.px(layout.viewport_height), 255, 255);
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
    opacity: u8,
    brightness: u8,
) void {
    drawScaledImageNativeFor(device.config.panel_orientation, dst_sfc, source, source_w, source_h, placement, screen_w, screen_h, clip_left, clip_top, clip_right, clip_bottom, opacity, brightness);
}

fn drawScaledImageNativeFor(
    comptime panel: device.PanelOrientation,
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
    opacity: u8,
    brightness: u8,
) void {
    if (opacity == 0) return;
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
        source_y = @intCast(device.panel_order.index(panel, source_y, source_h));

        var logical_x = min_x;
        while (logical_x <= max_x) : (logical_x += 1) {
            const source_x_ratio = (@as(f32, @floatFromInt(logical_x)) + 0.5 - placement.quad[0].x) / placement.width;
            if (source_x_ratio < 0.0 or source_x_ratio >= 1.0) continue;

            var source_x: u32 = @intFromFloat(@floor(source_x_ratio * @as(f32, @floatFromInt(source_w))));
            if (source_x >= source_w) source_x = source_w - 1;
            source_x = @intCast(device.panel_order.index(panel, source_x, source_w));
            var src = source_pixels[@as(usize, source_y) * source_w + source_x];
            if (src.a == 0) continue;
            if (brightness < 255) {
                src.r = scaleChannel(src.r, brightness);
                src.g = scaleChannel(src.g, brightness);
                src.b = scaleChannel(src.b, brightness);
            }

            const destination = atlas.sourcePixelPositionFor(panel, atlas.pixelTarget(), screen_w, screen_h, logical_x, logical_y);
            if (destination.x < 0 or destination.y < 0 or destination.x >= @as(i32, @intCast(screen_w)) or destination.y >= @as(i32, @intCast(screen_h))) continue;
            const dst_index = @as(usize, @intCast(destination.y)) * screen_w + @as(usize, @intCast(destination.x));
            if (dst_index >= dst_buf.len) continue;
            if (src.a == 0xff and opacity == 255) {
                dst_buf[dst_index] = src;
            } else {
                dst_sfc.compositeStride(destination.x, destination.y, 1, src.asPixel(), .src_over, opacity);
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

fn blitCard(
    dst_sfc: *z2d.Surface,
    art_pixels: []const u8,
    card_w: u32,
    card_h: u32,
    source_is_native_order: bool,
    dest_x: i32,
    dest_y: i32,
) void {
    blitCardFor(device.config.panel_orientation, dst_sfc, art_pixels, card_w, card_h, source_is_native_order, dest_x, dest_y);
}

fn blitCardFor(
    comptime panel: device.PanelOrientation,
    dst_sfc: *z2d.Surface,
    art_pixels: []const u8,
    card_w: u32,
    card_h: u32,
    source_is_native_order: bool,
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

    if (atlas.pixelTarget() == .hardware and source_is_native_order) {
        const source = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(art_pixels.ptr)))[0 .. art_pixels.len / @sizeOf(z2d.pixel.ARGB)];
        const dst_buf = dst_sfc.image_surface_argb.buf;
        for (0..card_h) |logical_y| {
            for (0..card_w) |logical_x| {
                const dst_x = dest_x + @as(i32, @intCast(logical_x));
                const dst_y = dest_y + @as(i32, @intCast(logical_y));
                if (dst_x < 0 or dst_y < 0 or dst_x >= @as(i32, @intCast(SCREEN_W)) or dst_y >= @as(i32, @intCast(SCREEN_H))) continue;

                const source_x: u32 = @intCast(device.panel_order.index(panel, logical_x, card_w));
                const source_y: u32 = @intCast(device.panel_order.index(panel, logical_y, card_h));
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

    const destination = atlas.sourceRectOriginFor(panel, atlas.pixelTarget(), SCREEN_W, SCREEN_H, dest_x, dest_y, card_w, card_h);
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

/// Renders horizontal coverflow artwork and neighbors with transition offsets and opacity without modifying cached pixels.
pub fn renderHorizontalCoverflow(
    sfc: *z2d.Surface,
    layout: anytype,
    roms: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    transition_x: f64,
    transition_y: f64,
    opacity: u8,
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
        const card_opacity = horizontalScrollOpacity(card.relative);
        const combined_opacity: u8 = @intFromFloat(@round(@as(f32, @floatFromInt(opacity)) * @as(f32, @floatFromInt(card_opacity)) / 255.0));
        drawScaledImageNative(sfc, source.pixels, source.width, source.height, placement, layout.screen_width, layout.screen_height, layout.origin_x, layout.origin_y, layout.origin_x + layout.px(layout.viewport_width), layout.origin_y + layout.px(layout.viewport_height), combined_opacity, horizontalScrollBrightness(card.relative));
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
        // Hardware cards cannot crop sources. Use software composition when a card reaches the viewport remainder.
        if (requiresViewportCrop(layout, placement)) return false;
        const source = cache.getSource(card.rom_index, roms[card.rom_index].file_path) orelse continue;
        if (!plan.append(.{
            .source = source,
            .logical_rect = horizontalLogicalRect(placement),
            .source_orientation = .native_order,
        })) return false;
        const op = &plan.ops[@as(usize, plan.len) - 1];
        op.opacity = horizontalScrollOpacity(card.relative);
        op.brightness = horizontalScrollBrightness(card.relative);
    }
    return plan.valid;
}

/// Places a whole cover inside the right content panel, clamping movement and transition offsets before rounding.
pub fn verticalCardRect(layout: anytype, position: f32, transition_x: f64) art_frame_plan.Rect {
    const left = layout.origin_x + layout.px(layout.viewport_width) * 3 / 5 + layout.px(8);
    const right = layout.origin_x + layout.px(layout.viewport_width) - layout.px(14);
    const top = layout.origin_y + layout.px(32);
    const bottom = layout.origin_y + layout.px(layout.viewport_height - 28);
    const size = @min(layout.px(180), @min(right - left, bottom - top));
    const travel = @as(f32, @floatFromInt(bottom - top - size));
    const y = @as(f32, @floatFromInt(top)) + travel * (std.math.clamp(position, -1, 1) + 1) / 2;
    const x = @as(f64, @floatFromInt(left + (right - left - size) / 2)) + transition_x;
    return .{
        .x = @intFromFloat(std.math.clamp(x, @as(f64, @floatFromInt(left)), @as(f64, @floatFromInt(right - size)))),
        .y = @intFromFloat(@round(y)),
        .width = size,
        .height = size,
    };
}

fn placementForRect(rect: art_frame_plan.Rect) HorizontalPlacement {
    const x = @as(f32, @floatFromInt(rect.x));
    const y = @as(f32, @floatFromInt(rect.y));
    const width = @as(f32, @floatFromInt(rect.width));
    const height = @as(f32, @floatFromInt(rect.height));
    return .{
        .quad = .{ .{ .x = x, .y = y }, .{ .x = x + width, .y = y }, .{ .x = x + width, .y = y + height }, .{ .x = x, .y = y + height } },
        .bounds = .{ .min_x = x, .min_y = y, .max_x = x + width, .max_y = y + height },
        .width = width,
        .height = height,
        .scale = 1,
    };
}

fn rectFitsScreen(layout: anytype, rect: art_frame_plan.Rect) bool {
    return rect.width > 0 and rect.height > 0 and rect.x >= 0 and rect.y >= 0 and
        @as(i64, rect.x) + rect.width <= layout.screen_width and
        @as(i64, rect.y) + rect.height <= layout.screen_height;
}

/// Renders at most two fully contained covers using their current positions and opacity.
pub fn renderVerticalCoverflow(sfc: *z2d.Surface, layout: anytype, roms: anytype, cards: anytype, art_cache: ?*const art_mod.ArtCache, opacity: u8) void {
    const cache = art_cache orelse return;
    for (cards) |entry| {
        const card = entry orelse continue;
        if (card.index >= roms.len) continue;
        const alpha: u8 = @intFromFloat(@round(std.math.clamp(card.opacity, 0, 1) * @as(f32, @floatFromInt(opacity))));
        if (alpha == 0) continue;
        const source = cache.getSource(card.index, roms[card.index].file_path) orelse continue;
        const rect = verticalCardRect(layout, card.position, 0);
        if (!rectFitsScreen(layout, rect)) continue;
        drawScaledImageNative(sfc, source.pixels, source.width, source.height, placementForRect(rect), layout.screen_width, layout.screen_height, 0, 0, layout.screen_width, layout.screen_height, alpha, 255);
    }
}

/// Retains up to two visible covers; rejects any destination extending beyond the screen before hardware submission.
pub fn buildVerticalCardPlan(roms: anytype, layout: anytype, cards: anytype, art_cache: ?*const art_mod.ArtCache, plan: *art_frame_plan.Plan) bool {
    const cache = art_cache orelse return false;
    for (cards) |entry| {
        const card = entry orelse continue;
        if (card.index >= roms.len) continue;
        const opacity: u8 = @intFromFloat(@round(std.math.clamp(card.opacity, 0, 1) * 255));
        if (opacity == 0) continue;
        const source = cache.getSource(card.index, roms[card.index].file_path) orelse continue;
        const rect = verticalCardRect(layout, card.position, 0);
        if (!rectFitsScreen(layout, rect)) return false;
        if (!plan.append(.{ .source = source, .logical_rect = rect, .source_orientation = .native_order, .opacity = opacity })) return false;
    }
    return plan.valid;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const H_SEL_X = ModuleTestOwner.H_SEL_X;
    /// Provides the original declaration for regression tests.
    pub const H_SEL_Y = ModuleTestOwner.H_SEL_Y;
    /// Provides the original declaration for regression tests.
    pub const H_SIDE_SCALE = ModuleTestOwner.H_SIDE_SCALE;
    /// Provides the original declaration for regression tests.
    pub const SCREEN_H = ModuleTestOwner.SCREEN_H;
    /// Provides the original declaration for regression tests.
    pub const SCREEN_W = ModuleTestOwner.SCREEN_W;
    /// Provides the original declaration for regression tests.
    pub const art_frame_plan = ModuleTestOwner.art_frame_plan;
    /// Provides the original declaration for regression tests.
    pub const art_mod = ModuleTestOwner.art_mod;
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const blitCard = ModuleTestOwner.blitCard;
    /// Provides the original declaration for regression tests.
    pub const blitCardFor = ModuleTestOwner.blitCardFor;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const drawScaledImageNativeFor = ModuleTestOwner.drawScaledImageNativeFor;
    /// Provides the original declaration for regression tests.
    pub const drawScaledCard = ModuleTestOwner.drawScaledCard;
    /// Provides the original declaration for regression tests.
    pub const drawScaledImageForLayout = ModuleTestOwner.drawScaledImageForLayout;
    /// Provides the original declaration for regression tests.
    pub const horizontalDrawOrder = ModuleTestOwner.horizontalDrawOrder;
    /// Exposes the seven-card transition window to regression tests.
    pub const horizontalFrame = ModuleTestOwner.horizontalFrame;
    /// Reports cover opacity through the outer scrolling slot.
    pub const horizontalScrollOpacity = ModuleTestOwner.horizontalScrollOpacity;
    /// Reports cover brightness by distance from the selection.
    pub const horizontalScrollBrightness = ModuleTestOwner.horizontalScrollBrightness;
    /// Provides the original declaration for regression tests.
    pub const horizontalLogicalRect = ModuleTestOwner.horizontalLogicalRect;
    /// Provides the original declaration for regression tests.
    pub const horizontalPlacement = ModuleTestOwner.horizontalPlacement;
    /// Provides the original declaration for regression tests.
    pub const horizontalPlacementForLayout = ModuleTestOwner.horizontalPlacementForLayout;
    /// Provides the original declaration for regression tests.
    pub const horizontalPlacementForLayoutWithTransition = ModuleTestOwner.horizontalPlacementForLayoutWithTransition;
    /// Provides the original declaration for regression tests.
    pub const requiresViewportCrop = ModuleTestOwner.requiresViewportCrop;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
