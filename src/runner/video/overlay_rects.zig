//! Partitions the screen around the viewport into the blend rects an overlay needs.

const std = @import("std");
const device = @import("device");
const video_state = @import("video_state.zig");

const request_types = device.frame_request;
const OverlaySpan = video_state.OverlaySpan;

/// Lists non-overlapping screen rects that together cover every visible overlay pixel.
pub const OverlayRects = request_types.OverlayRects;

const Bounds = struct {
    x0: u32,
    y0: u32,
    x1: u32,
    y1: u32,
    found: bool = false,

    fn include(self: *Bounds, x0: u32, x1: u32, y: u32) void {
        if (!self.found) {
            self.* = .{ .x0 = x0, .y0 = y, .x1 = x1, .y1 = y + 1, .found = true };
            return;
        }
        self.x0 = @min(self.x0, x0);
        self.x1 = @max(self.x1, x1);
        self.y0 = @min(self.y0, y);
        self.y1 = @max(self.y1, y + 1);
    }
};

/// Returns blend rects for spans laid out `screen_width` pixels per row, with 4-pixel-aligned x origins.
pub fn overlayRects(spans: []const OverlaySpan, screen_width: u32, viewport: request_types.Rect) OverlayRects {
    std.debug.assert(screen_width % 4 == 0);
    const left = @min(viewport.x, screen_width) & ~@as(u32, 3);
    const right = @min(std.mem.alignForward(u32, @min(viewport.x + viewport.width, screen_width), 4), screen_width);
    const top = viewport.y;
    const bottom = viewport.y + viewport.height;

    // Regions: top strip, bottom strip, left strip, right strip, viewport.
    const regions = [5]request_types.Rect{
        .{ .x = 0, .y = 0, .width = screen_width, .height = top },
        .{ .x = 0, .y = bottom, .width = screen_width, .height = std.math.maxInt(u32) - bottom },
        .{ .x = 0, .y = top, .width = left, .height = bottom - top },
        .{ .x = right, .y = top, .width = screen_width - right, .height = bottom - top },
        .{ .x = left, .y = top, .width = right - left, .height = bottom - top },
    };
    var bounds: [5]Bounds = @splat(.{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 });

    for (spans) |span| {
        if (span.len == 0) continue;
        const y = span.dst_offset / screen_width;
        const span_x0 = span.dst_offset % screen_width;
        const span_x1 = span_x0 + span.len;
        for (regions, 0..) |region, index| {
            if (region.width == 0 or region.height == 0) continue;
            if (y < region.y or y - region.y >= region.height) continue;
            const x0 = @max(span_x0, region.x);
            const x1 = @min(span_x1, region.x + region.width);
            if (x0 >= x1) continue;
            bounds[index].include(x0, x1, y);
        }
    }

    var result = OverlayRects{ .rects = undefined, .len = 0 };
    for (bounds, regions) |item, region| {
        if (!item.found) continue;
        const x0 = @max(item.x0 & ~@as(u32, 3), region.x);
        const x1 = @min(std.mem.alignForward(u32, item.x1, 4), region.x + region.width);
        result.rects[result.len] = .{ .x = x0, .y = item.y0, .width = x1 - x0, .height = item.y1 - item.y0 };
        result.len += 1;
    }
    return result;
}
