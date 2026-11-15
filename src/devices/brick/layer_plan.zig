//! Maps one runner frame onto the Brick's fixed display-engine layer positions, in upright
//! display pixels. A request the layers cannot show yields no plan, and the runner draws
//! that frame in software.

const std = @import("std");
const frame_request = @import("../frame_request.zig");

const Rect = frame_request.Rect;

/// Names the fixed layer positions, bottom to top.
pub const Position = enum(u3) { game, effect, overlay, osd, badge };

/// Places one position on the display engine.
pub const Placement = struct { channel: u32, layer_id: u32, zorder: u8 };

/// Channel, layer id and z-order per position, in `Position` order. Channel 1 is fbdev's own
/// layer at z 16, above every position; channel 3 never scales.
pub const placements = [5]Placement{
    .{ .channel = 0, .layer_id = 0, .zorder = 4 },
    .{ .channel = 2, .layer_id = 0, .zorder = 8 },
    .{ .channel = 3, .layer_id = 0, .zorder = 12 },
    .{ .channel = 3, .layer_id = 1, .zorder = 13 },
    .{ .channel = 3, .layer_id = 2, .zorder = 14 },
};

/// Names the buffer a layer reads; staging, OSD and badge buffers belong to the frame's slot.
pub const BufferKind = enum { staging, osd, badge, overlay, lcd };

/// Names how the engine reads a layer's 32-bit pixels.
pub const PixelFormat = enum { argb8888, xrgb8888 };

/// Describes one enabled layer.
pub const Layer = struct {
    buffer: BufferKind,
    /// Buffer width in pixels (stride / 4) and height in rows, as the engine reads them.
    buffer_width: u32,
    buffer_height: u32,
    /// Source pixels the layer shows.
    crop: Rect,
    /// Upright display pixels the crop is scaled onto.
    screen: Rect,
    format: PixelFormat,
    /// Blends by each pixel's alpha; false shows the layer at global alpha 255.
    per_pixel_alpha: bool,
};

/// Holds the layer at each position, or null for a disabled position.
pub const Plan = struct { layers: [5]?Layer = @splat(null) };

/// Describes the display and the layer buffers a plan may use.
pub const Limits = struct { screen_width: u32, screen_height: u32, osd_rows: u32, badge_width: u32, badge_rows: u32 };

/// Returns the staging row stride for `width` pixels, padded to 64 bytes, or null when the
/// width is zero or wider than the screen.
pub fn stagingStrideBytes(width: u32, screen_width: u32) ?u32 {
    if (width == 0 or width > screen_width) return null;
    return std.mem.alignForward(u32, width * 4, 64);
}

fn fits(r: Rect, limits: Limits) bool {
    return r.width != 0 and r.height != 0 and r.x <= limits.screen_width and r.width <= limits.screen_width - r.x and
        r.y <= limits.screen_height and r.height <= limits.screen_height - r.y;
}

fn fullScreen(limits: Limits) Rect {
    return .{ .x = 0, .y = 0, .width = limits.screen_width, .height = limits.screen_height };
}

fn fullScreenLayer(buffer: BufferKind, format: PixelFormat, per_pixel_alpha: bool, limits: Limits) Layer {
    return .{
        .buffer = buffer,
        .buffer_width = limits.screen_width,
        .buffer_height = limits.screen_height,
        .crop = fullScreen(limits),
        .screen = fullScreen(limits),
        .format = format,
        .per_pixel_alpha = per_pixel_alpha,
    };
}

fn viewportValid(v: frame_request.Viewport, limits: Limits) bool {
    return v.draw_width != 0 and v.draw_height != 0 and v.safe_width != 0 and v.safe_height != 0 and
        v.safe_width <= v.draw_width and v.safe_height <= v.draw_height and
        v.x_offset <= limits.screen_width and v.y_offset <= limits.screen_height and
        v.safe_width <= limits.screen_width - v.x_offset and v.safe_height <= limits.screen_height - v.y_offset;
}

fn planCore(core: frame_request.CoreFrame, limits: Limits, out: *Plan) bool {
    if (core.source_width == 0 or core.source_height == 0 or
        core.source_width > limits.screen_width or core.source_height > limits.screen_height) return false;
    const v = core.viewport;
    if (!viewportValid(v, limits)) return false;
    const staged = core.staged;
    const stride = stagingStrideBytes(staged.width, limits.screen_width) orelse return false;
    if (staged.stride_bytes != stride or staged.height == 0 or staged.height > limits.screen_height) return false;

    out.layers[@intFromEnum(Position.game)] = switch (core.staging) {
        .cpu_scaled => blk: {
            if (staged.width != limits.screen_width or staged.height != limits.screen_height) return false;
            break :blk fullScreenLayer(.staging, .xrgb8888, false, limits);
        },
        .device_scaled => blk: {
            if (v.safe_width != v.draw_width or v.safe_height != v.draw_height) return false;
            break :blk .{
                .buffer = .staging,
                .buffer_width = stride / 4,
                .buffer_height = staged.height,
                .crop = .{ .x = 0, .y = 0, .width = staged.width, .height = staged.height },
                .screen = .{ .x = v.x_offset, .y = v.y_offset, .width = v.safe_width, .height = v.safe_height },
                .format = .xrgb8888,
                .per_pixel_alpha = false,
            };
        },
    };
    switch (core.effect) {
        .none => {},
        .lcd => out.layers[@intFromEnum(Position.effect)] = fullScreenLayer(.lcd, .argb8888, true, limits),
    }
    return true;
}

fn planDual(dual: frame_request.DualScreen, limits: Limits, out: *Plan) bool {
    const place = dual.placement;
    const screen = dual.screen;
    if (!fits(place, limits) or screen.width == 0 or screen.height == 0) return false;
    if (screen.stride_bytes % 4 != 0 or screen.stride_bytes / 4 < screen.width) return false;
    const buffer_width = screen.stride_bytes / 4;
    const main_y: u32 = if (dual.swapped) screen.height else 0;
    const inset_y: u32 = if (dual.swapped) 0 else screen.height;
    out.layers[@intFromEnum(Position.game)] = .{
        .buffer = .staging,
        .buffer_width = buffer_width,
        .buffer_height = 2 * screen.height,
        .crop = .{ .x = 0, .y = main_y, .width = screen.width, .height = screen.height },
        .screen = place,
        .format = .xrgb8888,
        .per_pixel_alpha = false,
    };
    if (dual.inset) {
        const dx = (place.width + 1) / 2;
        const dy = (place.height + 1) / 2;
        if (place.width - dx == 0 or place.height - dy == 0) return false;
        out.layers[@intFromEnum(Position.effect)] = .{
            .buffer = .staging,
            .buffer_width = buffer_width,
            .buffer_height = 2 * screen.height,
            .crop = .{ .x = 0, .y = inset_y, .width = screen.width, .height = screen.height },
            .screen = .{ .x = place.x + dx, .y = place.y + dy, .width = place.width - dx, .height = place.height - dy },
            .format = .argb8888,
            .per_pixel_alpha = true,
        };
    }
    return true;
}

fn tile(buffer: BufferKind, buffer_width: u32, buffer_height: u32, r: Rect) Layer {
    return .{
        .buffer = buffer,
        .buffer_width = buffer_width,
        .buffer_height = buffer_height,
        .crop = .{ .x = 0, .y = 0, .width = r.width, .height = r.height },
        .screen = r,
        .format = .argb8888,
        .per_pixel_alpha = true,
    };
}

/// Plans the layers for one request, or returns null when the layers cannot show it.
pub fn plan(request: *const frame_request.FrameRequest, limits: Limits) ?Plan {
    var out: Plan = .{};
    const content_ok = switch (request.content) {
        .core => |core| planCore(core, limits, &out),
        .display_image => blk: {
            out.layers[@intFromEnum(Position.game)] = fullScreenLayer(.staging, .xrgb8888, false, limits);
            break :blk true;
        },
        .dual_screen => |dual| planDual(dual, limits, &out),
    };
    if (!content_ok) return null;

    // Transparent overlay pixels cost nothing at scan-out, so the overlay always covers the screen.
    if (request.overlay != null) out.layers[@intFromEnum(Position.overlay)] = fullScreenLayer(.overlay, .argb8888, true, limits);
    if (request.osd) |r| {
        // A rect below the screen is a hidden slide position.
        if (r.y < limits.screen_height) {
            if (!fits(r, limits) or r.height > limits.osd_rows) return null;
            out.layers[@intFromEnum(Position.osd)] = tile(.osd, limits.screen_width, limits.osd_rows, r);
        }
    }
    if (request.badge) |r| {
        if (!fits(r, limits) or r.width > limits.badge_width or r.height > limits.badge_rows) return null;
        out.layers[@intFromEnum(Position.badge)] = tile(.badge, limits.badge_width, limits.badge_rows, r);
    }
    return out;
}

/// Reports which positions differ between two plans, so the worker commits only those.
pub fn changed(previous: Plan, next: Plan) [5]bool {
    var result: [5]bool = undefined;
    for (&result, previous.layers, next.layers) |*flag, a, b| flag.* = !std.meta.eql(a, b);
    return result;
}
