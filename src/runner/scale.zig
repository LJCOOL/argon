//! Computes runner geometry and lookup tables.
const std = @import("std");
const device = @import("device");
const libretro = @import("libretro.zig");
const osd = @import("osd");
const log = @import("log.zig");
const video_state = @import("video_state.zig");


fn parseAspectString(value: []const u8) ?f32 {
    const colon = std.mem.indexOfScalar(u8, value, ':') orelse return null;
    const num = std.fmt.parseInt(u32, value[0..colon], 10) catch return null;
    const den = std.fmt.parseInt(u32, value[colon + 1 ..], 10) catch return null;
    if (den == 0) return null;
    return @as(f32, @floatFromInt(num)) / @as(f32, @floatFromInt(den));
}

fn computeNearestLuts(src_w: u32, src_h: u32, draw_w: u32, draw_h: u32) void {
    const state = &video_state.current().scale;
    var dc: u32 = 0;
    while (dc < draw_w) : (dc += 1) state.col_lut[dc] = @intCast((@as(u64, dc) * src_w) / draw_w);
    var dr: u32 = 0;
    while (dr < draw_h) : (dr += 1) state.row_lut[dr] = @intCast((@as(u64, dr) * src_h) / draw_h);
    fillPhysicalColumnLut(device.config.panel_orientation, &state.col_lut_rev, &state.col_lut, draw_w);
}

/// Fills a physical-order column lookup from the logical-order lookup for `draw_w` columns.
pub fn fillPhysicalColumnLut(comptime orientation: device.PanelOrientation, physical: []u32, logical: []const u32, draw_w: u32) void {
    var column: u32 = 0;
    while (column < draw_w) : (column += 1) physical[column] = logical[device.panel_order.index(orientation, column, draw_w)];
}

/// Refreshes lookup tables when dimensions change.
pub fn refreshLutsForSourceDimensions(src_w: u32, src_h: u32) bool {
    const state = &video_state.current().scale;
    if (!state.scale_ready) return false;
    if (src_w == state.last_src_w and src_h == state.last_src_h) return false;

    var dc: u32 = 0;
    while (dc < state.scale_draw_w) : (dc += 1) {
        state.col_lut[dc] = @intCast((@as(u64, dc) * src_w) / state.scale_draw_w);
    }
    fillPhysicalColumnLut(device.config.panel_orientation, &state.col_lut_rev, &state.col_lut, state.scale_draw_w);
    var dr: u32 = 0;
    while (dr < state.scale_draw_h) : (dr += 1) {
        state.row_lut[dr] = @intCast((@as(u64, dr) * src_h) / state.scale_draw_h);
    }
    state.last_src_w = src_w;
    state.last_src_h = src_h;
    return true;
}

/// Computes centered dimensions preserving aspect ratio.
pub fn computeFitRect(ar: f32) struct { draw_w: u32, draw_h: u32, x_off: u32, y_off: u32 } {
    const full_width = @as(f32, @floatFromInt(device.config.screen_height)) * ar;
    const draw_w: u32 = if (full_width <= @as(f32, @floatFromInt(device.config.screen_width))) @intFromFloat(@floor(full_width)) else device.config.screen_width;
    const draw_h: u32 = if (full_width <= @as(f32, @floatFromInt(device.config.screen_width))) device.config.screen_height else @intFromFloat(@floor(@as(f32, @floatFromInt(device.config.screen_width)) / ar));
    return .{ .draw_w = draw_w, .draw_h = draw_h, .x_off = (device.config.screen_width - draw_w) / 2, .y_off = (device.config.screen_height - draw_h) / 2 };
}

/// Computes centered integer-scaled dimensions.
pub fn computeIntegerRect(src_w: u32, src_h: u32) struct { draw_w: u32, draw_h: u32, x_off: u32, y_off: u32 } {
    const fb_w = device.config.screen_width;
    const fb_h = device.config.screen_height;
    const multiplier = @max(@min(fb_w / src_w, fb_h / src_h), 1);
    const draw_w = src_w * multiplier;
    const draw_h = src_h * multiplier;
    return .{ .draw_w = draw_w, .draw_h = draw_h, .x_off = (fb_w - draw_w) / 2, .y_off = (fb_h - draw_h) / 2 };
}

/// Applies geometry, mode, and lookup tables.
pub fn setScaleParams(scale_mode: osd.ScaleMode, aspect_override: ?[]const u8, geo: libretro.c.retro_game_geometry) void {
    const state = &video_state.current().scale;
    state.mode = scale_mode;
    state.base_w = geo.base_width;
    state.base_h = geo.base_height;
    var ar: f32 = 0.0;
    if (aspect_override) |value| {
        if (parseAspectString(value)) |parsed| ar = parsed;
    }
    if (ar <= 0.0 and geo.aspect_ratio > 0.0) ar = geo.aspect_ratio;
    if (ar <= 0.0 and geo.base_width > 0 and geo.base_height > 0) ar = @as(f32, @floatFromInt(geo.base_width)) / @as(f32, @floatFromInt(geo.base_height));
    if (ar <= 0.0) ar = 4.0 / 3.0;
    ar = @max(0.1, @min(10.0, ar));
    if (geo.base_width == 0 or geo.base_height == 0) {
        state.scale_ready = false;
        return;
    }
    switch (scale_mode) {
        .integer, .overscale => {
            const rect = computeIntegerRect(state.base_w, state.base_h);
            state.scale_draw_w = rect.draw_w;
            state.scale_draw_h = rect.draw_h;
            state.scale_x_off = rect.x_off;
            state.scale_y_off = rect.y_off;
        },
        .stretch => {
            state.scale_draw_w = device.config.screen_width;
            state.scale_draw_h = device.config.screen_height;
            state.scale_x_off = 0;
            state.scale_y_off = 0;
        },
        .fit => {
            const rect = computeFitRect(ar);
            state.scale_draw_w = rect.draw_w;
            state.scale_draw_h = rect.draw_h;
            state.scale_x_off = rect.x_off;
            state.scale_y_off = rect.y_off;
        },
    }
    computeNearestLuts(geo.base_width, geo.base_height, state.scale_draw_w, state.scale_draw_h);
    state.last_src_w = geo.base_width;
    state.last_src_h = geo.base_height;
    state.scale_ready = true;
    var buffer: [128]u8 = undefined;
    log.info(std.fmt.bufPrint(&buffer, "video: setScaleParams ar={d:.4} src={d}x{d} draw={d}x{d} off=({d},{d})", .{ ar, geo.base_width, geo.base_height, state.scale_draw_w, state.scale_draw_h, state.scale_x_off, state.scale_y_off }) catch "video: setScaleParams (fmt err)");
}
