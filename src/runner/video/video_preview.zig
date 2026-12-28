//! Composes retained core previews and restores temporary launcher settings.

const std = @import("std");
const device = @import("device");
const core_frame = @import("core_frame");
const osd = @import("osd");
const display_effect = @import("display_effect");
const video_state = @import("video_state.zig");
const scale_mod = @import("scale.zig");
const filter_ops = @import("video_filter.zig");
const neon_ops = @import("video_neon.zig");
const libretro = @import("libretro");
const argonrun_log = @import("runner_log");
const overlay_ops = @import("video_overlay.zig");
const OverlayData = overlay_ops.OverlayData;
// Overscale beams span the uncropped height, which may exceed the screen.
var crt_beam_cache: display_effect.CrtBeamCache(device.config.screen_height * 2) = .{};
/// Backs launcher previews composed while no game session has bound video state.
var launcher_preview_state: video_state.State = .{};

/// Describes a runner-video preview region in destination pixels.
pub const PreviewRect = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
};

/// Carries the launcher settings used to compose a retained core frame.
pub const CorePreviewSettings = struct {
    scale_mode: osd.ScaleMode,
    aspect_ratio_override: ?[]const u8 = null,
    display_effect: display_effect.DisplayEffect = .off,
    overlay_path: ?[:0]const u8 = null,
};

/// Maps a logical screen pixel on a `width` by `height` panel to its overlay staging offset.
pub fn overlayOffset(comptime orientation: device.PanelOrientation, screen_x: u32, screen_y: u32, width: u32, height: u32) usize {
    const physical = device.panel_order.point(orientation, screen_x, screen_y, width, height);
    return @as(usize, physical.y) * width + physical.x;
}

fn blendArgb(destination: u32, source: u32) u32 {
    const alpha = (source >> 24) & 0xff;
    if (alpha == 0) return destination;
    if (alpha == 0xff) return source;
    const inverse = 0xff - alpha;
    const red = ((((source >> 16) & 0xff) * alpha) + (((destination >> 16) & 0xff) * inverse)) / 0xff;
    const green = ((((source >> 8) & 0xff) * alpha) + (((destination >> 8) & 0xff) * inverse)) / 0xff;
    const blue = (((source & 0xff) * alpha) + ((destination & 0xff) * inverse)) / 0xff;
    return 0xff000000 | (red << 16) | (green << 8) | blue;
}

/// Draws a native frame using the current viewport, overlay, and display-effect settings.
pub fn renderCorePreview(destination: []u32, rect: PreviewRect, frame: core_frame.FrameView) bool {
    const framebuffer = &video_state.current().framebuffer;
    const scale_state = &video_state.current().scale;
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    if (frame.width == 0 or frame.height == 0 or rect.width == 0 or rect.height == 0 or
        rect.x > width or rect.width > width - rect.x or rect.y > height or rect.height > height - rect.y) return false;
    const bpp = frame.format.bytesPerPixel();
    const expected_payload = std.math.mul(usize, @as(usize, frame.width), @as(usize, frame.height)) catch return false;
    const expected_bytes = std.math.mul(usize, expected_payload, bpp) catch return false;
    if (frame.pixels.len != expected_bytes) return false;

    const tight_size = std.math.mul(usize, @as(usize, rect.width), @as(usize, rect.height)) catch return false;
    const stride: usize = if (rect.x == 0 and rect.y == 0 and destination.len == tight_size)
        rect.width
    else
        width;
    if (@as(usize, rect.x) + rect.width > stride) return false;
    const required_rows = std.math.add(usize, @as(usize, rect.y), @as(usize, rect.height)) catch return false;
    const required_pixels = std.math.mul(usize, stride, required_rows) catch return false;
    if (destination.len < required_pixels) return false;

    var draw_width: u32 = undefined;
    var draw_height: u32 = undefined;
    var offset_x: u32 = undefined;
    var offset_y: u32 = undefined;
    var full_width: u32 = undefined;
    var full_height: u32 = undefined;
    var crop_left: u32 = 0;
    var crop_top: u32 = 0;
    if (scale_state.scale_ready) {
        draw_width = @max(1, @as(u32, @intCast((@as(u64, scale_state.scale_draw_w) * rect.width) / width)));
        draw_height = @max(1, @as(u32, @intCast((@as(u64, scale_state.scale_draw_h) * rect.height) / height)));
        offset_x = @intCast((@as(u64, scale_state.scale_x_off) * rect.width) / width);
        offset_y = @intCast((@as(u64, scale_state.scale_y_off) * rect.height) / height);
        draw_width = @min(draw_width, rect.width -| offset_x);
        draw_height = @min(draw_height, rect.height -| offset_y);
        full_width = @max(draw_width, @as(u32, @intCast((@as(u64, scale_state.full_w) * rect.width) / width)));
        full_height = @max(draw_height, @as(u32, @intCast((@as(u64, scale_state.full_h) * rect.height) / height)));
        crop_left = @min(@as(u32, @intCast((@as(u64, scale_state.crop_x) * rect.width) / width)), full_width - draw_width);
        crop_top = @min(@as(u32, @intCast((@as(u64, scale_state.crop_y) * rect.height) / height)), full_height - draw_height);
    } else if (@as(u64, frame.width) * rect.height > @as(u64, frame.height) * rect.width) {
        draw_width = rect.width;
        draw_height = @max(1, @as(u32, @intCast((@as(u64, frame.height) * rect.width) / frame.width)));
        offset_x = 0;
        offset_y = (rect.height -| draw_height) / 2;
    } else {
        draw_height = rect.height;
        draw_width = @max(1, @as(u32, @intCast((@as(u64, frame.width) * rect.height) / frame.height)));
        offset_x = (rect.width -| draw_width) / 2;
        offset_y = 0;
    }
    if (draw_width == 0 or draw_height == 0) return false;
    if (!scale_state.scale_ready) {
        full_width = draw_width;
        full_height = draw_height;
    }
    const cropped = crop_left != 0 or crop_top != 0;

    const x0 = rect.x + offset_x;
    const y0 = rect.y + offset_y;
    var row: u32 = 0;
    while (row < rect.height) : (row += 1) {
        var col: u32 = 0;
        while (col < rect.width) : (col += 1) {
            const destination_offset = (@as(usize, rect.y + row) * stride) + rect.x + col;
            destination[destination_offset] = 0xff000000;
        }
    }

    const active_effect = video_state.drawnEffect(video_state.current());
    var filter_plan: filter_ops.Plan = .{};
    const selected_filter = scale_state.effectiveFilter();
    var software_frame = @import("video_frame.zig").SoftwareFrame{
        .bytes = frame.pixels.ptr,
        .width = frame.width,
        .height = frame.height,
        .pitch = @as(usize, frame.width) * bpp,
        .bytes_per_pixel = bpp,
        .format = if (frame.format == .rgb565) .rgb565 else .xrgb8888,
    };
    if (active_effect == .crt) {
        if (neon_ops.prefilterCrtSource(software_frame)) |prefiltered| software_frame = prefiltered;
    }
    // Cropped Overscale samples nearest pixels directly because its uncropped size can exceed the filter tables.
    if (!cropped and !filter_plan.prepare(frame.width, frame.height, draw_width, draw_height, selected_filter)) return false;
    const beam_rows = if (active_effect == .crt)
        (crt_beam_cache.prepare(frame.height, full_height, crop_top + draw_height) orelse return false)
    else
        null;
    const cell_width = display_effect.lcdGridCellsPerPeriod(frame.width, full_width);
    const cell_height = display_effect.lcdGridCellsPerPeriod(frame.height, full_height);
    row = 0;
    while (row < draw_height) : (row += 1) {
        const full_row = row + crop_top;
        const scanline_coverage = if (beam_rows) |rows| rows[full_row] else 0;
        const horizontal_grid_coverage = if (full_row == 0) @as(u8, 255) else display_effect.lcdGridCoverage(frame.height, full_height, full_row, cell_height);
        const source_row: u32 = @intCast((@as(u64, full_row) * frame.height) / full_height);
        var col: u32 = 0;
        while (col < draw_width) : (col += 1) {
            const full_col = col + crop_left;
            var color = if (cropped)
                filter_ops.pixel(software_frame, @intCast((@as(u64, full_col) * frame.width) / full_width), source_row)
            else
                filter_plan.sample(software_frame, col, row);
            switch (active_effect) {
                .off => {},
                .crt => color = display_effect.attenuatePixelCoverage(color, scanline_coverage),
                .lcd => {
                    const vertical_grid_coverage = if (full_col == 0) @as(u8, 255) else display_effect.lcdGridCoverage(frame.width, full_width, full_col, cell_width);
                    const lcd = display_effect.lcdOverlayPixelCoverage(
                        display_effect.lcdStripeColumnScaled(frame.width, full_width, panelColumn(device.config.panel_orientation, full_col, full_width)),
                        vertical_grid_coverage,
                        horizontal_grid_coverage,
                    );
                    color = blendArgb(color, lcd);
                },
            }

            const destination_offset = (@as(usize, y0 + row) * stride) + x0 + col;
            destination[destination_offset] = color;
        }
    }

    if (framebuffer.overlay_spans != null and framebuffer.overlay_pixels != null) {
        var overlay_row: u32 = 0;
        while (overlay_row < rect.height) : (overlay_row += 1) {
            const screen_y = @min(@as(u32, @intCast((@as(u64, overlay_row) * height) / rect.height)), height - 1);
            var overlay_col: u32 = 0;
            while (overlay_col < rect.width) : (overlay_col += 1) {
                const screen_x = @min(@as(u32, @intCast((@as(u64, overlay_col) * width) / rect.width)), width - 1);
                const overlay_offset = overlayOffset(.upright, screen_x, screen_y, width, height);
                const destination_offset = (@as(usize, rect.y + overlay_row) * stride) + rect.x + overlay_col;
                destination[destination_offset] = blendArgb(destination[destination_offset], overlay_ops.overlayPixelAt(framebuffer.overlay_spans.?, framebuffer.overlay_pixels.?, overlay_offset));
            }
        }
    }
    return true;
}

/// Composes a retained frame with temporary launcher settings and restores active game settings afterward.
/// Binds private state when called outside a game session, such as launcher boot.
pub fn renderCorePreviewWithSettings(
    allocator: std.mem.Allocator,
    destination: []u32,
    rect: PreviewRect,
    frame: core_frame.FrameView,
    settings: CorePreviewSettings,
) bool {
    if (video_state.tryCurrent() != null) return composeWithSettings(allocator, destination, rect, frame, settings);
    video_state.bind(&launcher_preview_state);
    defer video_state.unbind();
    return composeWithSettings(allocator, destination, rect, frame, settings);
}

/// Maps a logical column to the column that sets the LCD stripe phase, matching in-game output.
/// GPU presenters draw the mask in panel columns; a quarter-turned panel's columns run along logical
/// rows, so there the stripes follow logical columns and stay vertical on screen.
fn panelColumn(comptime panel: device.PanelOrientation, x: u32, width: u32) u32 {
    return switch (panel) {
        .upright, .rotated_90, .rotated_270 => x,
        .rotated_180 => width - 1 - x,
    };
}

fn composeWithSettings(
    allocator: std.mem.Allocator,
    destination: []u32,
    rect: PreviewRect,
    frame: core_frame.FrameView,
    settings: CorePreviewSettings,
) bool {
    const framebuffer = &video_state.current().framebuffer;
    const scale_state = &video_state.current().scale;
    const previous_scale = scale_state.*;
    const previous_effect = video_state.current().effect.active;
    const previous_overlay_spans = framebuffer.overlay_spans;
    const previous_overlay_pixels = framebuffer.overlay_pixels;
    var temporary_overlay: ?OverlayData = null;
    defer {
        framebuffer.overlay_spans = previous_overlay_spans;
        framebuffer.overlay_pixels = previous_overlay_pixels;
        if (temporary_overlay) |overlay| {
            allocator.free(overlay.spans);
            allocator.free(overlay.pixels);
        }
        scale_state.* = previous_scale;
        video_state.current().effect.active = previous_effect;
    }

    framebuffer.overlay_spans = null;
    framebuffer.overlay_pixels = null;

    const geometry: libretro.c.retro_game_geometry = .{
        .base_width = frame.width,
        .base_height = frame.height,
        .max_width = frame.width,
        .max_height = frame.height,
        .aspect_ratio = 0,
    };
    scale_mod.setScaleParams(settings.scale_mode, settings.aspect_ratio_override, geometry);
    video_state.current().effect.active = settings.display_effect;

    if (settings.overlay_path) |path| {
        switch (overlay_ops.decodeOverlay(allocator, path.ptr)) {
            .loaded => |overlay| {
                temporary_overlay = overlay;
                framebuffer.overlay_spans = overlay.spans;
                framebuffer.overlay_pixels = overlay.pixels;
            },
            .allocation_failed => argonrun_log.warn("preview: overlay preprocessing failed; composing without overlay"),
            .wrong_size => argonrun_log.warn("preview: overlay dimensions do not match the display; composing without overlay"),
            .decode_failed => argonrun_log.warn("preview: overlay could not be decoded; composing without overlay"),
        }
    }

    return renderCorePreview(destination, rect, frame);
}
