//! Computes runner geometry and lookup tables.
const std = @import("std");
const device = @import("device");
const libretro = @import("libretro");
const osd = @import("osd");
const log = @import("runner_log");
const video_state = @import("video_state.zig");

fn parseAspectString(value: []const u8) ?f32 {
    const colon = std.mem.indexOfScalar(u8, value, ':') orelse return null;
    const num = std.fmt.parseInt(u32, value[0..colon], 10) catch return null;
    const den = std.fmt.parseInt(u32, value[colon + 1 ..], 10) catch return null;
    if (den == 0) return null;
    return @as(f32, @floatFromInt(num)) / @as(f32, @floatFromInt(den));
}

fn computeNearestLuts(src_w: u32, src_h: u32) void {
    const state = &video_state.current().scale;
    var dc: u32 = 0;
    while (dc < state.scale_draw_w) : (dc += 1) state.col_lut[dc] = @intCast((@as(u64, dc + state.crop_x) * src_w) / state.full_w);
    var dr: u32 = 0;
    while (dr < state.scale_draw_h) : (dr += 1) state.row_lut[dr] = @intCast((@as(u64, dr + state.crop_y) * src_h) / state.full_h);
    fillPhysicalColumnLut(device.config.panel_orientation, &state.col_lut_rev, &state.col_lut, state.scale_draw_w);
}

fn applyRect(state: *video_state.ScaleState, draw_w: u32, draw_h: u32, x_off: u32, y_off: u32) void {
    state.scale_draw_w = draw_w;
    state.scale_draw_h = draw_h;
    state.scale_x_off = x_off;
    state.scale_y_off = y_off;
    state.full_w = draw_w;
    state.full_h = draw_h;
    state.crop_x = 0;
    state.crop_y = 0;
}

fn applyOverscaleRect(state: *video_state.ScaleState, src_w: u32, src_h: u32) void {
    const rect = computeOverscaleRect(src_w, src_h, device.config.screen_width, device.config.screen_height);
    applyRect(state, rect.draw_w, rect.draw_h, rect.x_off, rect.y_off);
    state.full_w = rect.full_w;
    state.full_h = rect.full_h;
    state.crop_x = rect.crop_x;
    state.crop_y = rect.crop_y;
}

fn applyIntegerRect(state: *video_state.ScaleState, src_w: u32, src_h: u32) void {
    const rect = computeIntegerRect(src_w, src_h);
    applyRect(state, rect.draw_w, rect.draw_h, rect.x_off, rect.y_off);
    // A frame larger than the screen stays at 1x and is cropped around its centre.
    state.full_w = @max(rect.draw_w, src_w);
    state.full_h = @max(rect.draw_h, src_h);
    state.crop_x = (state.full_w - rect.draw_w) / 2;
    state.crop_y = (state.full_h - rect.draw_h) / 2;
}

/// Fills the column lookup in the order a presenter's panel scans a frame row from the logical-order
/// lookup for `draw_w` columns. Only a half turn reverses it; a quarter-turned panel's presenter turns
/// whole logical frames, so it keeps logical order.
pub fn fillPhysicalColumnLut(comptime orientation: device.PanelOrientation, physical: []u32, logical: []const u32, draw_w: u32) void {
    if (comptime !device.panel_order.reversesColumns(orientation)) {
        @memcpy(physical[0..draw_w], logical[0..draw_w]);
        return;
    }
    for (physical[0..draw_w], 0..) |*column, i| column.* = logical[draw_w - 1 - i];
}

/// Refreshes lookup tables when dimensions change.
pub fn refreshLutsForSourceDimensions(src_w: u32, src_h: u32) bool {
    const state = &video_state.current().scale;
    if (!state.scale_ready) return false;
    if (src_w == state.last_src_w and src_h == state.last_src_h) return false;

    // Integer and Overscale rects depend on source size, so they follow the new dimensions.
    if (src_w > 0 and src_h > 0) switch (state.mode) {
        .overscale => applyOverscaleRect(state, src_w, src_h),
        .integer => applyIntegerRect(state, src_w, src_h),
        else => {},
    };
    computeNearestLuts(src_w, src_h);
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
    const draw_w = @min(src_w * multiplier, fb_w);
    const draw_h = @min(src_h * multiplier, fb_h);
    return .{ .draw_w = draw_w, .draw_h = draw_h, .x_off = (fb_w - draw_w) / 2, .y_off = (fb_h - draw_h) / 2 };
}

/// Computes the smallest whole multiple covering one screen axis, clamped to the screen with a centered crop.
pub fn computeOverscaleRect(src_w: u32, src_h: u32, fb_w: u32, fb_h: u32) struct { draw_w: u32, draw_h: u32, x_off: u32, y_off: u32, full_w: u32, full_h: u32, crop_x: u32, crop_y: u32 } {
    const multiplier = @max(@min(std.math.divCeil(u32, fb_w, src_w) catch 1, std.math.divCeil(u32, fb_h, src_h) catch 1), 1);
    const full_w = src_w * multiplier;
    const full_h = src_h * multiplier;
    const draw_w = @min(full_w, fb_w);
    const draw_h = @min(full_h, fb_h);
    return .{
        .draw_w = draw_w,
        .draw_h = draw_h,
        .x_off = (fb_w - draw_w) / 2,
        .y_off = (fb_h - draw_h) / 2,
        .full_w = full_w,
        .full_h = full_h,
        .crop_x = (full_w - draw_w) / 2,
        .crop_y = (full_h - draw_h) / 2,
    };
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
        .integer => applyIntegerRect(state, state.base_w, state.base_h),
        .overscale => applyOverscaleRect(state, state.base_w, state.base_h),
        .stretch => applyRect(state, device.config.screen_width, device.config.screen_height, 0, 0),
        .fit => {
            const rect = computeFitRect(ar);
            applyRect(state, rect.draw_w, rect.draw_h, rect.x_off, rect.y_off);
        },
    }
    computeNearestLuts(geo.base_width, geo.base_height);
    state.last_src_w = geo.base_width;
    state.last_src_h = geo.base_height;
    state.scale_ready = true;
    var buffer: [128]u8 = undefined;
    log.info(std.fmt.bufPrint(&buffer, "video: setScaleParams ar={d:.4} src={d}x{d} draw={d}x{d} off=({d},{d})", .{ ar, geo.base_width, geo.base_height, state.scale_draw_w, state.scale_draw_h, state.scale_x_off, state.scale_y_off }) catch "video: setScaleParams (fmt err)");
}
