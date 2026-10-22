//! Maps upright logical pixels to physical panel order for a build-time orientation.

const PanelOrientation = @import("config.zig").PanelOrientation;
const Rect = @import("frame_request.zig").Rect;

/// Maps a logical index within `len` entries to its physical index; assumes `logical < len`.
pub fn index(comptime o: PanelOrientation, logical: usize, len: usize) usize {
    return switch (o) {
        .upright => logical,
        .rotated_180 => len - 1 - logical,
    };
}

/// Maps a logical point on a `w` by `h` panel to its physical point.
pub fn point(comptime o: PanelOrientation, x: u32, y: u32, w: u32, h: u32) struct { x: u32, y: u32 } {
    return .{
        .x = @intCast(index(o, x, w)),
        .y = @intCast(index(o, y, h)),
    };
}

/// Maps a logical span start to its physical start; allows spans extending past the panel.
pub fn spanStart(comptime o: PanelOrientation, start: i32, extent: u32, len: u32) i32 {
    return switch (o) {
        .upright => start,
        .rotated_180 => @as(i32, @intCast(len)) - start - @as(i32, @intCast(extent)),
    };
}

/// Maps a logical rectangle on a `w` by `h` panel to its physical rectangle; assumes it fits the panel.
pub fn rect(comptime o: PanelOrientation, r: Rect, w: u32, h: u32) Rect {
    return switch (o) {
        .upright => r,
        .rotated_180 => .{
            .x = w - r.x - r.width,
            .y = h - r.y - r.height,
            .width = r.width,
            .height = r.height,
        },
    };
}

/// Reports whether physical rows run opposite to logical rows.
pub fn reversesRows(comptime o: PanelOrientation) bool {
    return o == .rotated_180;
}

/// Reports whether physical columns run opposite to logical columns.
pub fn reversesColumns(comptime o: PanelOrientation) bool {
    return o == .rotated_180;
}
