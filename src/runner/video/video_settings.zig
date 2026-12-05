//! Caches the settings backdrop and blends the animated card onto software pages.

const std = @import("std");
const device = @import("device");
const core_frame = @import("core_frame");
const scale_mod = @import("scale.zig");
const preview_ops = @import("video_preview.zig");
const osd_plan = @import("video_osd_plan.zig");
const video_state = @import("video_state.zig");

/// Main-thread settings backdrop pixels; valid after `prepareSettingsBackground` succeeds.
var settings_background: [device.config.screen_width * device.config.screen_height]u32 align(64) = undefined;

/// Reorders logical pixels into panel order in place.
pub fn toPanelOrder(comptime orientation: device.PanelOrientation, pixels: []u32, width: usize) void {
    std.debug.assert(width != 0 and pixels.len % width == 0);
    const rows = pixels.len / width;
    const reverse_rows = comptime device.panel_order.reversesRows(orientation);
    const reverse_columns = comptime device.panel_order.reversesColumns(orientation);
    if (comptime reverse_rows and reverse_columns) {
        std.mem.reverse(u32, pixels);
        return;
    }
    if (comptime reverse_rows) {
        for (0..rows / 2) |row| {
            const opposite = rows - 1 - row;
            for (0..width) |col| std.mem.swap(u32, &pixels[row * width + col], &pixels[opposite * width + col]);
        }
    }
    if (comptime reverse_columns) {
        for (0..rows) |row| std.mem.reverse(u32, pixels[row * width ..][0..width]);
    }
}

/// Returns the cached backdrop as bytes.
pub fn backgroundBytes() []const u8 {
    return std.mem.sliceAsBytes(&settings_background);
}

/// Maps a logical coordinate to its panel-ordered pixel index.
pub fn panelPixelIndex(comptime orientation: device.PanelOrientation, logical_x: u32, logical_y: u32) usize {
    const physical = device.panel_order.point(orientation, logical_x, logical_y, device.config.screen_width, device.config.screen_height);
    return @as(usize, physical.y) * device.config.screen_width + physical.x;
}

/// Renders the retained core frame into the backdrop once; `ready` records success.
pub fn prepareSettingsBackground(ready: *bool) bool {
    const osd_state = &video_state.current().osd_state;
    if (osd_state.raw_snapshot_state != .ready) return false;
    const width = osd_state.raw_core_w;
    const height = osd_state.raw_core_h;
    const format: core_frame.PixelFormat = if (osd_state.raw_core_format == .rgb565) .rgb565 else .xrgb8888;
    const count = std.math.mul(usize, width, height) catch return false;
    const size = std.math.mul(usize, count, format.bytesPerPixel()) catch return false;
    if (width == 0 or height == 0 or size > osd_state.raw_core_buf.len or
        osd_state.raw_core_pitch != @as(usize, width) * format.bytesPerPixel()) return false;
    if (ready.*) return true;
    _ = scale_mod.refreshLutsForSourceDimensions(width, height);
    if (!preview_ops.renderCorePreview(&settings_background, .{
        .x = 0,
        .y = 0,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    }, .{ .width = width, .height = height, .format = format, .pixels = osd_state.raw_core_buf[0..size] })) return false;
    toPanelOrder(device.config.panel_orientation, &settings_background, device.config.screen_width);
    ready.* = true;
    return true;
}

/// Alpha-blends the OSD tile onto a software page in panel order.
pub fn blendSettingsCard(back: u32, tile: osd_plan.OsdTile) void {
    const framebuffer = &video_state.current().framebuffer;
    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    for (0..tile.height) |y| {
        for (0..tile.width) |x| {
            const logical_x = tile.logical_x + x;
            const logical_y = tile.logical_y + y;
            if (logical_x >= device.config.screen_width or logical_y >= device.config.screen_height) continue;
            const index = panelPixelIndex(device.config.panel_orientation, @intCast(logical_x), @intCast(logical_y));
            const source: u32 = @bitCast(tile.pixels[y * tile.width + x]);
            const alpha = source >> 24;
            const inverse = 255 - alpha;
            var result: u32 = 0xff000000;
            inline for (.{ 0, 8, 16 }) |shift| {
                const channel = (((source >> shift) & 255) * alpha + ((pixels[index] >> shift) & 255) * inverse) / 255;
                result |= channel << shift;
            }
            pixels[index] = result;
        }
    }
}

/// Blends a premultiplied card over a panel-ordered canvas, skipping clear pixels and copying opaque ones.
/// `tile` gives the logical rect; `premultiplied` holds its pixels row by row.
pub fn blendPremultipliedCard(comptime orientation: device.PanelOrientation, pixels: []u32, tile: osd_plan.OsdTile, premultiplied: []const u32) void {
    const sw = device.config.screen_width;
    const sh = device.config.screen_height;
    if (tile.width > sw or tile.height > sh or tile.logical_x > sw - tile.width or tile.logical_y > sh - tile.height) return;
    if (premultiplied.len < @as(usize, tile.width) * tile.height) return;
    for (0..tile.height) |y| for (0..tile.width) |x| {
        const src = premultiplied[y * tile.width + x];
        const a = src >> 24;
        if (a == 0) continue;
        const index = panelPixelIndex(orientation, @intCast(tile.logical_x + x), @intCast(tile.logical_y + y));
        pixels[index] = if (a == 255) src else premultipliedOver(src, pixels[index], a);
    };
}

fn premultipliedOver(src: u32, dst: u32, a: u32) u32 {
    var out: u32 = 0xff000000;
    inline for ([_]u5{ 0, 8, 16 }) |shift| {
        const s = (src >> shift) & 0xff;
        const d = (dst >> shift) & 0xff;
        out |= @as(u32, @min(255, s + d * (255 - a) / 255)) << shift;
    }
    return out;
}

/// 16.16 reciprocals of 255/alpha, for un-premultiplying without a division per channel.
const unpremultiply_lut: [256]u32 = blk: {
    var lut: [256]u32 = undefined;
    lut[0] = 0;
    for (1..256) |a| lut[a] = (255 << 16) / a;
    break :blk lut;
};

const unpremultiply_lanes = 8;
const UV = @Vector(unpremultiply_lanes, u32);

/// Converts a premultiplied tile into straight alpha, the form both hardware OSD layers blend.
/// Eight pixels per step; matches `unpremultiplyCardScalar` exactly.
pub fn unpremultiplyCard(destination: []u32, source: []const u32) void {
    std.debug.assert(destination.len >= source.len);
    const ff: UV = @splat(0xff);
    const sh16: @Vector(unpremultiply_lanes, u5) = @splat(16);
    const sh24: @Vector(unpremultiply_lanes, u5) = @splat(24);
    var i: usize = 0;
    while (i + unpremultiply_lanes <= source.len) : (i += unpremultiply_lanes) {
        const s: UV = source[i..][0..unpremultiply_lanes].*;
        const a = s >> sh24;
        const a0 = a[0];
        // Mixed alphas would need a per-lane table lookup, which is slow on NEON; do them per pixel.
        if (@reduce(.Or, a ^ @as(UV, @splat(a0))) != 0) {
            unpremultiplyCardScalar(destination[i..][0..unpremultiply_lanes], source[i..][0..unpremultiply_lanes]);
            continue;
        }
        if (a0 == 0 or a0 == 0xff) {
            destination[i..][0..unpremultiply_lanes].* = s;
            continue;
        }
        const r: UV = @splat(unpremultiply_lut[a0]);
        var out = a << sh24;
        inline for ([_]u5{ 0, 8, 16 }) |shift| {
            const sh: @Vector(unpremultiply_lanes, u5) = @splat(shift);
            const c = (s >> sh) & ff;
            const v: UV = @min(ff, (c * r + @as(UV, @splat(0x8000))) >> sh16);
            out |= v << sh;
        }
        destination[i..][0..unpremultiply_lanes].* = out;
    }
    unpremultiplyCardScalar(destination[i..source.len], source[i..]);
}

/// Per-pixel reference for `unpremultiplyCard`.
pub fn unpremultiplyCardScalar(destination: []u32, source: []const u32) void {
    std.debug.assert(destination.len >= source.len);
    for (destination[0..source.len], source) |*d, s| {
        const a = s >> 24;
        if (a == 255 or a == 0) {
            d.* = s;
            continue;
        }
        const r = unpremultiply_lut[a];
        var out: u32 = a << 24;
        inline for ([_]u5{ 0, 8, 16 }) |shift| {
            const c = (s >> shift) & 0xff;
            out |= @as(u32, @min(255, (c * r + 0x8000) >> 16)) << shift;
        }
        d.* = out;
    }
}
