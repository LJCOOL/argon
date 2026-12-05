//! Copies overlay, OSD tile, and badge pixels into presenter layer memory.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const osd = @import("osd");
const video_state = @import("video_state.zig");
const overlay_rects = @import("overlay_rects.zig");

const presenter = device.FramePresenter;
const OverlaySpan = video_state.OverlaySpan;

/// Copies a tile into a zeroed strided layer; returns false when dimensions or stride are invalid.
pub fn copyTileLayer(
    destination: []u8,
    destination_stride_bytes: u32,
    tile: []const z2d.pixel.ARGB,
    width: u32,
    height: u32,
) bool {
    if (width == 0 or height == 0 or width > device.config.screen_width or height > presenter.osdLayerDimensions(device.config.screen_width, device.config.default_ui_scale).height) return false;
    if (destination_stride_bytes == 0 or destination_stride_bytes % 16 != 0 or
        @as(u64, width) * @sizeOf(z2d.pixel.ARGB) > destination_stride_bytes)
    {
        return false;
    }

    const row_bytes = std.math.mul(usize, @as(usize, width), @sizeOf(z2d.pixel.ARGB)) catch return false;
    const used_bytes = std.math.mul(usize, @as(usize, height), @as(usize, destination_stride_bytes)) catch return false;
    const tile_bytes = std.math.mul(usize, @as(usize, width), @as(usize, height)) catch return false;
    if (destination.len < used_bytes or tile.len < tile_bytes) return false;

    @memset(destination[0..used_bytes], 0);
    const source_bytes = std.mem.sliceAsBytes(tile[0..tile_bytes]);
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const source_offset = @as(usize, row) * row_bytes;
        const destination_offset = @as(usize, row) * @as(usize, destination_stride_bytes);
        @memcpy(destination[destination_offset..][0..row_bytes], source_bytes[source_offset..][0..row_bytes]);
    }
    return true;
}

/// Rewrites tile rows `top..bottom` in a layer that already holds the rest of the tile.
pub fn copyTileRows(
    destination: []u8,
    destination_stride_bytes: u32,
    tile: []const z2d.pixel.ARGB,
    width: u32,
    height: u32,
    top: u32,
    bottom: u32,
) bool {
    if (top >= bottom or bottom > height) return false;
    if (destination_stride_bytes == 0 or @as(u64, width) * @sizeOf(z2d.pixel.ARGB) > destination_stride_bytes) return false;
    const row_bytes = @as(usize, width) * @sizeOf(z2d.pixel.ARGB);
    if (destination.len < @as(usize, bottom) * destination_stride_bytes or tile.len < @as(usize, width) * height) return false;
    const source_bytes = std.mem.sliceAsBytes(tile[0 .. @as(usize, width) * height]);
    var row = top;
    while (row < bottom) : (row += 1) {
        @memcpy(destination[@as(usize, row) * destination_stride_bytes ..][0..row_bytes], source_bytes[@as(usize, row) * row_bytes ..][0..row_bytes]);
    }
    return true;
}

/// Rewrites tile rows `top..bottom` in the OSD layer.
pub fn updateTileLayerRows(tile: []const z2d.pixel.ARGB, width: u32, height: u32, top: u32, bottom: u32) bool {
    const destination = presenter.layerBytes(.osd) orelse return false;
    const stride_bytes = presenter.layerStrideBytes(.osd) orelse return false;
    return copyTileRows(destination, stride_bytes, tile, width, height, top, bottom);
}

/// Expands overlay spans into a zeroed layer; returns false when spans exceed either buffer.
pub fn copyOverlayLayer(destination: []u8, spans: []const OverlaySpan, pixels: []const u32) bool {
    if (destination.len == 0 or destination.len % @sizeOf(u32) != 0) return false;
    @memset(destination, 0);

    const destination_pixels = destination.len / @sizeOf(u32);
    var source_offset: usize = 0;
    for (spans) |span| {
        const source_end = std.math.add(usize, source_offset, @as(usize, span.len)) catch return false;
        const destination_end = std.math.add(usize, @as(usize, span.dst_offset), @as(usize, span.len)) catch return false;
        if (source_end > pixels.len or destination_end > destination_pixels) return false;

        var pixel_index: usize = 0;
        while (pixel_index < span.len) : (pixel_index += 1) {
            const destination_pixel = std.math.add(usize, @as(usize, span.dst_offset), pixel_index) catch return false;
            const destination_offset = std.math.mul(usize, destination_pixel, @sizeOf(u32)) catch return false;
            std.mem.writeInt(u32, destination[destination_offset..][0..4], pixels[source_offset + pixel_index], .little);
        }
        source_offset = source_end;
    }
    return source_offset == pixels.len or spans.len == 0;
}

/// Reports whether a decoded overlay has visible spans.
pub fn overlayHasSpans() bool {
    const framebuffer = &video_state.current().framebuffer;
    return if (framebuffer.overlay_spans) |spans| spans.len != 0 else false;
}

/// Returns cached overlay blend rects around a physical viewport, or null without spans.
pub fn overlayRectsFor(cache: *video_state.OverlayRectsCache, viewport: device.frame_request.Rect) ?device.frame_request.OverlayRects {
    const spans = video_state.current().framebuffer.overlay_spans orelse return null;
    if (spans.len == 0) return null;
    if (!cache.valid or !std.meta.eql(cache.viewport, viewport)) {
        cache.rects = overlay_rects.overlayRects(spans, device.config.screen_width, viewport);
        cache.viewport = viewport;
        cache.valid = true;
    }
    return cache.rects;
}

/// Maps an upright viewport placement to its rect on the physical panel.
pub fn physicalViewport(x_offset: u32, y_offset: u32, width: u32, height: u32) device.frame_request.Rect {
    return .{
        .x = device.config.screen_width -| x_offset -| width,
        .y = device.config.screen_height -| y_offset -| height,
        .width = width,
        .height = height,
    };
}

/// Copies the overlay once and records success in `ready`.
pub fn prepareCachedOverlayLayer(destination: []u8, spans: []const OverlaySpan, pixels: []const u32, ready: *bool) bool {
    if (ready.*) return true;
    if (!copyOverlayLayer(destination, spans, pixels)) return false;
    ready.* = true;
    return true;
}

/// Fills the presenter overlay layer, caching through `ready`; returns false on failure.
pub fn prepareOverlayLayer(ready: *bool) bool {
    const framebuffer = &video_state.current().framebuffer;
    const destination = presenter.layerBytes(.overlay) orelse return false;
    const spans = framebuffer.overlay_spans;
    if (spans == null or spans.?.len == 0) {
        @memset(destination, 0);
        return true;
    }
    const pixels = framebuffer.overlay_pixels orelse return false;
    return prepareCachedOverlayLayer(destination, spans.?, pixels, ready);
}

/// Copies an OSD tile into the presenter OSD layer.
pub fn prepareTileLayer(tile: []const z2d.pixel.ARGB, width: u32, height: u32) bool {
    const destination = presenter.layerBytes(.osd) orelse return false;
    const stride_bytes = presenter.layerStrideBytes(.osd) orelse return false;
    return copyTileLayer(destination, stride_bytes, tile, width, height);
}

/// Copies the fast-forward badge into the presenter badge layer.
pub fn prepareBadgeLayer() bool {
    const destination = presenter.layerBytes(.badge) orelse return false;
    const stride_bytes = presenter.layerStrideBytes(.badge) orelse return false;
    return copyTileLayer(destination, stride_bytes, osd.ff_badge_tile[0..], osd.FF_BADGE_W, osd.BADGE_H);
}
