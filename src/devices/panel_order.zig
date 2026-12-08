//! Maps upright logical pixels to physical panel order for a build-time orientation.

const PanelOrientation = @import("config.zig").PanelOrientation;
const Rect = @import("frame_request.zig").Rect;

/// Maps a logical index within `len` entries to its physical index; assumes `logical < len`.
pub fn index(comptime o: PanelOrientation, logical: usize, len: usize) usize {
    return switch (o) {
        .upright => logical,
        .rotated_180 => len - 1 - logical,
        .rotated_90, .rotated_270 => @compileError("quarter-turn panels have no 1-D index"),
    };
}

/// Maps a logical point on a `w` by `h` panel to its physical point.
pub fn point(comptime o: PanelOrientation, x: u32, y: u32, w: u32, h: u32) struct { x: u32, y: u32 } {
    return switch (o) {
        .upright, .rotated_180 => .{
            .x = @intCast(index(o, x, w)),
            .y = @intCast(index(o, y, h)),
        },
        .rotated_90 => .{ .x = h - 1 - y, .y = x },
        .rotated_270 => .{ .x = y, .y = w - 1 - x },
    };
}

/// Maps a logical span start to its physical start; allows spans extending past the panel.
pub fn spanStart(comptime o: PanelOrientation, start: i32, extent: u32, len: u32) i32 {
    return switch (o) {
        .upright => start,
        .rotated_180 => @as(i32, @intCast(len)) - start - @as(i32, @intCast(extent)),
        .rotated_90, .rotated_270 => @compileError("quarter-turn panels have no 1-D span"),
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
        .rotated_90 => .{ .x = h - r.y - r.height, .y = r.x, .width = r.height, .height = r.width },
        .rotated_270 => .{ .x = r.y, .y = w - r.x - r.width, .width = r.height, .height = r.width },
    };
}

/// Returns the physical panel size for a logical `w` by `h` screen.
pub fn physicalSize(comptime o: PanelOrientation, w: u32, h: u32) struct { w: u32, h: u32 } {
    return switch (o) {
        .upright, .rotated_180 => .{ .w = w, .h = h },
        .rotated_90, .rotated_270 => .{ .w = h, .h = w },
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
