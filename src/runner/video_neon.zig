//! Stages core pixels and renders bounded NEON fallback images into caller storage.

const std = @import("std");
const osd = @import("osd");
const filter_ops = @import("video_filter.zig");
var filter_plan: filter_ops.Plan = .{};
var crt_source_pixels: [device.config.screen_width * device.config.screen_height]u32 align(64) = undefined;
var crt_beam_cache: display_effect.CrtBeamCache(device.config.screen_height) = .{};
const device = @import("device");
const libretro = @import("libretro.zig");
const display_effect = @import("display_effect");
const frame_ops = @import("video_frame.zig");
const frame_request = device.frame_request;
const SoftwareFrame = frame_ops.SoftwareFrame;
const validateSoftwareFrameSpan = frame_ops.validateSoftwareFrameSpan;
const c_neon = @cImport(@cInclude("scale_neon.h"));

/// Describes borrowed core pixels, destination layout, and panel-order sampling lookups.
pub const NeonCoreInput = struct {
    frame: SoftwareFrame,
    format: u32,
    destination_stride: u32,
    draw_w: u32,
    draw_h: u32,
    x_offset: u32,
    y_offset: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
    filter: osd.ScalingFilter = .nearest,
    /// Applies horizontal CRT blending during sampling.
    crt: bool = false,
    /// Applies CRT beam attenuation for software presentation.
    beam: bool = false,
};

/// Describes a bounded destination viewport and borrowed nearest-neighbour lookups.
pub const NeonViewportGeometry = struct {
    x_offset: u32,
    y_offset: u32,
    draw_w: u32,
    draw_h: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
    filter: osd.ScalingFilter = .nearest,
    /// Selects CRT blending and beam attenuation.
    crt: bool = false,
};

/// Converts validated core pixels into panel-order ARGB staging; rejects incompatible formats, alignment, storage, or geometry.
pub fn stageNeonCoreFrame(destination: []u32, input: NeonCoreInput) bool {
    return stageNeonCoreFrameFor(device.config.panel_orientation, destination, input);
}

/// Stages core pixels in the given orientation's panel order; the column lookup must already be in that order.
pub fn stageNeonCoreFrameFor(comptime orientation: device.PanelOrientation, destination: []u32, input: NeonCoreInput) bool {
    const bytes_per_pixel: usize = switch (input.format) {
        libretro.RETRO_PIXEL_FORMAT_RGB565 => 2,
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => 4,
        else => return false,
    };
    if (input.frame.bytes_per_pixel != bytes_per_pixel or
        (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565 and input.frame.format != .rgb565) or
        (input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888 and input.frame.format != .xrgb8888)) return false;
    if (!validateSoftwareFrameSpan(input.frame, null)) return false;
    if (input.frame.width == 0 or input.frame.height == 0 or input.draw_w == 0 or input.draw_h == 0 or
        input.destination_stride < device.config.screen_width or
        input.draw_w > device.config.screen_width or input.draw_h > device.config.screen_height or
        input.x_offset > input.destination_stride or input.draw_w > input.destination_stride - input.x_offset or
        input.y_offset > device.config.screen_height or input.draw_h > device.config.screen_height - input.y_offset or
        input.col_lut_rev.len < @as(usize, input.draw_w) or input.row_lut.len < @as(usize, input.draw_h)) return false;

    const destination_pixels = std.math.mul(usize, @as(usize, input.destination_stride), @as(usize, device.config.screen_height)) catch return false;
    if (destination.len < destination_pixels) return false;

    const source_alignment: usize = if (bytes_per_pixel == 2) @alignOf(u16) else @alignOf(u32);
    if (@intFromPtr(input.frame.bytes) % source_alignment != 0 or @intFromPtr(destination.ptr) % @alignOf(u32) != 0) return false;

    var bounded_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var bounded_row_lut: [device.config.screen_height]u32 = undefined;
    var col: u32 = 0;
    while (col < input.draw_w) : (col += 1) {
        bounded_col_lut_rev[col] = @min(input.col_lut_rev[col], input.frame.width - 1);
    }
    var row: u32 = 0;
    while (row < input.draw_h) : (row += 1) {
        bounded_row_lut[row] = @min(input.row_lut[row], input.frame.height - 1);
    }

    const physical = device.panel_order.rect(
        orientation,
        .{ .x = input.x_offset, .y = input.y_offset, .width = input.draw_w, .height = input.draw_h },
        input.destination_stride,
        device.config.screen_height,
    );
    var source_frame = input.frame;
    var source_format = input.format;
    var direct_crt = input.crt;
    var sample_count = @as(u64, input.draw_w) * input.draw_h;
    if (input.crt and input.filter != .nearest) {
        if (!filter_plan.prepare(input.frame.width, input.frame.height, input.draw_w, input.draw_h, input.filter)) return false;
        var column_samples: u64 = 0;
        var row_samples: u64 = 0;
        for (filter_plan.columns[0..input.draw_w]) |tap| column_samples += if (tap.last_weight != 0 and tap.first != tap.last) @as(u64, 2) else 1;
        for (filter_plan.rows[0..input.draw_h]) |tap| row_samples += if (tap.last_weight != 0 and tap.first != tap.last) @as(u64, 2) else 1;
        sample_count = column_samples * row_samples;
    }
    if (input.crt and @as(u64, input.frame.width) * input.frame.height <= sample_count) {
        if (filter_ops.prefilterCrtFrame(&crt_source_pixels, input.frame)) |prefiltered| {
            source_frame = prefiltered;
            source_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
            direct_crt = false;
        }
    }
    const beam_rows = if (input.beam)
        (crt_beam_cache.prepare(input.frame.height, input.draw_h, input.draw_h) orelse return false)
    else
        null;

    if (input.filter != .nearest or direct_crt) {
        @memset(destination[0..destination_pixels], 0xff000000);
        filter_plan.crt = direct_crt;
        if (!filter_plan.prepare(input.frame.width, input.frame.height, input.draw_w, input.draw_h, input.filter)) return false;
        for (0..input.draw_h) |y| {
            const coverage = if (beam_rows) |rows| rows[y] else 0;
            const physical_y = physical.y + device.panel_order.index(orientation, y, input.draw_h);
            for (0..input.draw_w) |x| {
                const physical_x = physical.x + device.panel_order.index(orientation, x, input.draw_w);
                destination[physical_y * input.destination_stride + physical_x] = display_effect.attenuatePixelCoverage(filter_plan.sample(source_frame, @intCast(x), @intCast(y)), coverage);
            }
        }
        return true;
    }

    if (source_format == libretro.RETRO_PIXEL_FORMAT_RGB565) @memset(destination[0..destination_pixels], 0xff000000);
    switch (source_format) {
        libretro.RETRO_PIXEL_FORMAT_RGB565 => (if (device.panel_order.reversesRows(orientation)) &c_neon.scale_neon_rgb565_to_bgra32 else &c_neon.scale_neon_rgb565_to_bgra32_upright)(
            @ptrCast(@alignCast(source_frame.bytes)),
            @intCast(source_frame.pitch / @sizeOf(u16)),
            destination.ptr,
            input.destination_stride,
            device.config.screen_height,
            input.draw_w,
            input.draw_h,
            &bounded_col_lut_rev,
            &bounded_row_lut,
            physical.x,
            input.y_offset,
            @intFromEnum(display_effect.DisplayEffect.off),
        ),
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => (if (device.panel_order.reversesRows(orientation)) &c_neon.scale_neon_xrgb8888_beam_to_bgra32 else &c_neon.scale_neon_xrgb8888_beam_to_bgra32_upright)(
            @ptrCast(@alignCast(source_frame.bytes)),
            @intCast(source_frame.pitch / @sizeOf(u32)),
            destination.ptr,
            input.destination_stride,
            device.config.screen_height,
            input.draw_w,
            input.draw_h,
            &bounded_col_lut_rev,
            &bounded_row_lut,
            physical.x,
            input.y_offset,
            if (beam_rows) |rows| rows.ptr else null,
        ),
        else => unreachable,
    }
    if (source_format == libretro.RETRO_PIXEL_FORMAT_RGB565) {
        if (beam_rows) |rows| attenuateBeamRows(orientation, destination, rows, input.destination_stride, physical);
    }
    return true;
}

/// Attenuates each logical draw row by its beam coverage inside the physical rectangle `physical`.
/// Assume `rows.len == physical.height` and `physical.width` equals the draw width.
pub fn attenuateBeamRows(
    comptime orientation: device.PanelOrientation,
    destination: []u32,
    rows: []const u8,
    stride: u32,
    physical: frame_request.Rect,
) void {
    for (rows, 0..) |coverage, y| {
        if (coverage == 0) continue;
        const physical_y = physical.y + device.panel_order.index(orientation, y, rows.len);
        const first = physical_y * stride + physical.x;
        for (destination[first..][0..physical.width]) |*color| {
            color.* = display_effect.attenuatePixelCoverage(color.*, coverage);
        }
    }
}

/// Converts and replicates native pixels into upright staging; rejects invalid integer factors, storage, pitch, or alignment.
pub fn stageIntegerCoreFrame(destination: []u32, frame: SoftwareFrame, stride: u32, width: u32, height: u32) bool {
    if (!validateSoftwareFrameSpan(frame, null)) return false;
    if (width == 0 or height == 0 or width > device.config.screen_width or height > device.config.screen_height or stride < width or
        width % frame.width != 0 or height % frame.height != 0) return false;
    const required = std.math.mul(usize, stride, height) catch return false;
    if (destination.len < required or @intFromPtr(frame.bytes) % frame.bytes_per_pixel != 0) return false;
    c_neon.prescale_neon_to_bgra32(frame.bytes, @intCast(frame.pitch), frame.width, frame.height, @intCast(frame.bytes_per_pixel), destination.ptr, stride, width / frame.width, height / frame.height);
    return true;
}

/// Blends native horizontal neighbors before integer enlargement; rejects invalid storage or staging geometry.
pub fn stageIntegerCrtFrame(destination: []u32, frame: SoftwareFrame, stride: u32, width: u32, height: u32) bool {
    if (!validateSoftwareFrameSpan(frame, null)) return false;
    if (width == 0 or height == 0 or width > device.config.screen_width or height > device.config.screen_height or
        stride < width or width % frame.width != 0 or height % frame.height != 0) return false;
    const required = std.math.mul(usize, stride, height) catch return false;
    if (destination.len < required) return false;
    const factor_x = width / frame.width;
    const factor_y = height / frame.height;
    var row_pixels: [device.config.screen_width]u32 align(64) = undefined;
    for (0..frame.height) |y| {
        const output = destination[y * factor_y * stride ..];
        if (factor_x == 1) {
            if (!filter_ops.prefilterCrtRow(output, frame, @intCast(y))) return false;
            for (1..factor_y) |repeat| @memcpy(output[repeat * stride ..][0..width], output[0..width]);
        } else {
            if (!filter_ops.prefilterCrtRow(&row_pixels, frame, @intCast(y))) return false;
            c_neon.prescale_neon_to_bgra32(&row_pixels, frame.width * 4, frame.width, 1, 4, output.ptr, stride, factor_x, factor_y);
        }
    }
    return true;
}

/// Fills panel-order column and forward-row nearest-neighbour lookups; rejects invalid dimensions or insufficient storage.
pub fn fillNeonFallbackLuts(
    col_lut_rev: []u32,
    row_lut: []u32,
    source_width: u32,
    source_height: u32,
    draw_w: u32,
    draw_h: u32,
) bool {
    return fillNeonFallbackLutsFor(device.config.panel_orientation, col_lut_rev, row_lut, source_width, source_height, draw_w, draw_h);
}

/// Fills nearest-neighbour lookups with columns in the given orientation's panel order; rejects invalid input.
pub fn fillNeonFallbackLutsFor(
    comptime orientation: device.PanelOrientation,
    col_lut_rev: []u32,
    row_lut: []u32,
    source_width: u32,
    source_height: u32,
    draw_w: u32,
    draw_h: u32,
) bool {
    if (source_width == 0 or source_height == 0 or draw_w == 0 or draw_h == 0 or
        draw_w > device.config.screen_width or draw_h > device.config.screen_height or
        col_lut_rev.len < @as(usize, draw_w) or row_lut.len < @as(usize, draw_h)) return false;

    var col: u32 = 0;
    while (col < draw_w) : (col += 1) {
        const source_col = (@as(u64, device.panel_order.index(orientation, col, draw_w)) * source_width) / draw_w;
        col_lut_rev[col] = @intCast(@min(source_col, @as(u64, source_width - 1)));
    }
    var row: u32 = 0;
    while (row < draw_h) : (row += 1) {
        const source_row = (@as(u64, row) * source_height) / draw_h;
        row_lut[row] = @intCast(@min(source_row, @as(u64, source_height - 1)));
    }
    return true;
}

/// Renders a core image into supplied destination storage using bounded viewport lookups; rejects invalid frame or geometry.
pub fn renderNeonBaseFrame(destination: []u32, frame: SoftwareFrame, geometry: NeonViewportGeometry) bool {
    return renderNeonBaseFrameFor(device.config.panel_orientation, destination, frame, geometry);
}

/// Renders a core image in the given orientation's panel order; rejects invalid frame or geometry.
pub fn renderNeonBaseFrameFor(comptime orientation: device.PanelOrientation, destination: []u32, frame: SoftwareFrame, geometry: NeonViewportGeometry) bool {
    if (frame.width == 0 or frame.height == 0 or geometry.draw_w == 0 or geometry.draw_h == 0 or
        geometry.draw_w > device.config.screen_width or geometry.draw_h > device.config.screen_height or
        geometry.x_offset > device.config.screen_width or geometry.draw_w > device.config.screen_width - geometry.x_offset or
        geometry.y_offset > device.config.screen_height or geometry.draw_h > device.config.screen_height - geometry.y_offset or
        geometry.col_lut_rev.len < @as(usize, geometry.draw_w) or geometry.row_lut.len < @as(usize, geometry.draw_h)) return false;
    if (!validateSoftwareFrameSpan(frame, null)) return false;

    var bounded_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var bounded_row_lut: [device.config.screen_height]u32 = undefined;
    var col: u32 = 0;
    while (col < geometry.draw_w) : (col += 1) {
        bounded_col_lut_rev[col] = @min(geometry.col_lut_rev[col], frame.width - 1);
    }
    var row: u32 = 0;
    while (row < geometry.draw_h) : (row += 1) {
        bounded_row_lut[row] = @min(geometry.row_lut[row], frame.height - 1);
    }

    const format = switch (frame.format) {
        .rgb565 => libretro.RETRO_PIXEL_FORMAT_RGB565,
        .xrgb8888 => libretro.RETRO_PIXEL_FORMAT_XRGB8888,
    };
    return stageNeonCoreFrameFor(orientation, destination, .{
        .frame = frame,
        .format = format,
        .destination_stride = device.config.screen_width,
        .draw_w = geometry.draw_w,
        .draw_h = geometry.draw_h,
        .x_offset = geometry.x_offset,
        .y_offset = geometry.y_offset,
        .col_lut_rev = bounded_col_lut_rev[0..geometry.draw_w],
        .row_lut = bounded_row_lut[0..geometry.draw_h],
        .filter = geometry.filter,
        .crt = geometry.crt,
        .beam = geometry.crt,
    });
}

/// Copies active ARGB rows between explicit strides; rejects empty dimensions, overflow, or insufficient storage.
pub fn copyStagedArgbFrameToTightPage(
    destination: []u8,
    destination_stride_bytes: usize,
    source: []const u8,
    source_stride_bytes: usize,
    width: u32,
    height: u32,
) bool {
    const row_bytes = std.math.mul(usize, @as(usize, width), @sizeOf(u32)) catch return false;
    const source_bytes = std.math.mul(usize, source_stride_bytes, @as(usize, height)) catch return false;
    const destination_bytes = std.math.mul(usize, destination_stride_bytes, @as(usize, height)) catch return false;
    if (width == 0 or height == 0 or source_stride_bytes < row_bytes or destination_stride_bytes < row_bytes or
        source.len < source_bytes or destination.len < destination_bytes) return false;

    var row: usize = 0;
    while (row < height) : (row += 1) {
        const source_offset = row * source_stride_bytes;
        const destination_offset = row * destination_stride_bytes;
        @memcpy(
            destination[destination_offset..][0..row_bytes],
            source[source_offset..][0..row_bytes],
        );
    }
    return true;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const SoftwareFrame = ModuleTestOwner.SoftwareFrame;
    /// Provides the original declaration for regression tests.
    pub const c_neon = ModuleTestOwner.c_neon;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
} else struct {};
