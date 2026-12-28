//! Rebuilds on the CPU the pixels a layer plan puts on screen, for screenshots and for frames
//! the display engine failed to show. Scaling is bilinear and blending is straight alpha, as
//! the engine does them.

const std = @import("std");
const layer_plan = @import("layer_plan.zig");

/// Borrows the bytes behind each buffer a plan can name.
pub const Views = struct { staging: []const u8, osd: []const u8, badge: []const u8, overlay: []const u8, lcd: []const u8 };

fn viewFor(views: Views, kind: layer_plan.BufferKind) []const u8 {
    return switch (kind) {
        .staging => views.staging,
        .osd => views.osd,
        .badge => views.badge,
        .overlay => views.overlay,
        .lcd => views.lcd,
    };
}

const bilinear_levels: u32 = 256;

const Tap = struct { first: u32, last: u32, weight: u32 };

/// Matches the Flip presenter's bilinear taps: pixel centres, clamped at the edges.
fn bilinearTap(source: u32, output: u32, index: u32) Tap {
    const coordinate = (@as(f64, @floatFromInt(index)) + 0.5) * @as(f64, @floatFromInt(source)) / @as(f64, @floatFromInt(output)) - 0.5;
    const bounded = std.math.clamp(coordinate, 0, @as(f64, @floatFromInt(source - 1)));
    const first: u32 = @intFromFloat(@floor(bounded));
    const weight: u32 = @intFromFloat(@round((bounded - @floor(bounded)) * bilinear_levels));
    return .{ .first = first, .last = @min(first + 1, source - 1), .weight = weight };
}

/// Mixes all four channels of two pixels by `weight` of 256.
fn mix(a: u32, b: u32, weight: u32) u32 {
    if (weight == 0) return a;
    const inverse = bilinear_levels - weight;
    const rb = (((a & 0x00ff00ff) * inverse + (b & 0x00ff00ff) * weight + 0x00800080) >> 8) & 0x00ff00ff;
    const ag = ((((a >> 8) & 0x00ff00ff) * inverse + ((b >> 8) & 0x00ff00ff) * weight + 0x00800080) >> 8) & 0x00ff00ff;
    return rb | (ag << 8);
}

fn blendChannel(src: u32, dst: u32, alpha: u32) u32 {
    return (src * alpha + dst * (255 - alpha) + 127) / 255;
}

/// Blends a straight-alpha pixel over an opaque one.
fn blend(src: u32, dst: u32) u32 {
    const alpha = src >> 24;
    if (alpha == 255) return src;
    if (alpha == 0) return dst;
    const r = blendChannel((src >> 16) & 0xff, (dst >> 16) & 0xff, alpha);
    const g = blendChannel((src >> 8) & 0xff, (dst >> 8) & 0xff, alpha);
    const b = blendChannel(src & 0xff, dst & 0xff, alpha);
    return 0xff000000 | (r << 16) | (g << 8) | b;
}

fn read(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn drawLayer(page: []u8, screen_width: u32, screen_height: u32, layer: layer_plan.Layer, view: []const u8) bool {
    const crop = layer.crop;
    const dst = layer.screen;
    if (crop.width == 0 or crop.height == 0 or dst.width == 0 or dst.height == 0) return false;
    if (crop.x > layer.buffer_width or crop.width > layer.buffer_width - crop.x or
        crop.y > layer.buffer_height or crop.height > layer.buffer_height - crop.y) return false;
    if (dst.x > screen_width or dst.width > screen_width - dst.x or
        dst.y > screen_height or dst.height > screen_height - dst.y) return false;
    const stride = @as(usize, layer.buffer_width) * 4;
    const last_byte = (@as(usize, crop.y) + crop.height - 1) * stride + (@as(usize, crop.x) + crop.width) * 4;
    if (last_byte > view.len) return false;

    const page_stride = @as(usize, screen_width) * 4;
    const scaled = crop.width != dst.width or crop.height != dst.height;
    for (0..dst.height) |dy| {
        const row_tap: Tap = if (scaled) bilinearTap(crop.height, dst.height, @intCast(dy)) else .{ .first = @intCast(dy), .last = @intCast(dy), .weight = 0 };
        const top_row = (@as(usize, crop.y) + row_tap.first) * stride;
        const bottom_row = (@as(usize, crop.y) + row_tap.last) * stride;
        const out_row = (@as(usize, dst.y) + dy) * page_stride;
        for (0..dst.width) |dx| {
            const col_tap: Tap = if (scaled) bilinearTap(crop.width, dst.width, @intCast(dx)) else .{ .first = @intCast(dx), .last = @intCast(dx), .weight = 0 };
            const left = (@as(usize, crop.x) + col_tap.first) * 4;
            const right = (@as(usize, crop.x) + col_tap.last) * 4;
            const top = mix(read(view, top_row + left), read(view, top_row + right), col_tap.weight);
            const sample = if (row_tap.weight == 0) top else mix(top, mix(read(view, bottom_row + left), read(view, bottom_row + right), col_tap.weight), row_tap.weight);
            const out = page[out_row + (@as(usize, dst.x) + dx) * 4 ..][0..4];
            const value = if (layer.per_pixel_alpha) blend(sample, std.mem.readInt(u32, out, .little)) else sample | 0xff000000;
            std.mem.writeInt(u32, out, value, .little);
        }
    }
    return true;
}

/// Fills `page` (tight `screen_width * 4` rows) with the plan's final pixels, all opaque.
/// Returns false when the page is short or any layer reads outside its view or the page.
pub fn composePlan(page: []u8, screen_width: u32, screen_height: u32, plan: layer_plan.Plan, views: Views) bool {
    const used = @as(usize, screen_width) * screen_height * 4;
    if (page.len < used) return false;
    var i: usize = 0;
    while (i < used) : (i += 4) std.mem.writeInt(u32, page[i..][0..4], 0xff000000, .little);
    // Positions are listed bottom to top.
    for (plan.layers) |maybe| {
        const layer = maybe orelse continue;
        if (!drawLayer(page, screen_width, screen_height, layer, viewFor(views, layer.buffer))) return false;
    }
    return true;
}
