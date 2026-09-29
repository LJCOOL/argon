//! Streams core frames and composes video.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");
const dev_screenshot = @import("dev_screenshot");
const libretro = @import("libretro.zig");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const argonrun_log = @import("log.zig");
const c_neon = @cImport(@cInclude("scale_neon.h"));
const c_stbi = @cImport(@cInclude("stb_image.h"));

const osd = @import("osd");
const UiLayout = @import("ui_layout");
const ff = @import("ff.zig");
const mi_gfx = @import("mi_gfx.zig");
const video_state = @import("video_state.zig");
const display_effect = @import("display_effect");
const scale_mod = @import("scale.zig");
const transition = @import("transition.zig");
const shutdown_lifecycle = @import("shutdown_lifecycle.zig");
const core_frame = @import("core_frame");

const framebuffer = &video_state.framebuffer;
const scale_state = &video_state.scale;
const osd_state = &video_state.osd_state;
const OverlaySpan = video_state.OverlaySpan;

var requested_ui_scale: ?u8 = null;

/// Selects launcher UI scale for OSD geometry without changing core video scaling.
pub fn setUiScale(requested: ?u8) void {
    requested_ui_scale = requested;
    osd.ensureLayout(UiLayout.init(device.config.screen_width, device.config.screen_height, requested, device.config.default_ui_scale));
}

var mi_gfx_active = std.atomic.Value(bool).init(false);
var mi_gfx_overlay_ready = false;

/// Requests skipping the next video frame.
pub var skip_frame: bool = false;
/// Suppresses presentation during fast-forward.
pub var ff_suppress_present: bool = false;
/// Accumulates blit time in nanoseconds.
pub var blit_ns_total: u64 = 0;
/// Counts frames included in blit timing.
pub var blit_frames: u32 = 0;
/// Accumulates page-pan time in nanoseconds.
pub var pan_ns_total: u64 = 0;
/// Counts pages included in pan timing.
pub var pan_frames: u32 = 0;
/// Accumulates scaled output production time in nanoseconds.
pub var scale_ns_total: u64 = 0;
/// Counts frames included in scaled output timing.
pub var scale_frames: u32 = 0;
/// Enables opt-in callback stage timing.
pub var blit_stage_timing_enabled: bool = false;
/// Accumulates raw core frame capture time in nanoseconds.
pub var raw_capture_ns_total: u64 = 0;
/// Counts successful raw snapshots in the current performance-log window.
pub var raw_capture_count: u64 = 0;
/// Accumulates framebuffer submission time in nanoseconds.
pub var submission_ns_total: u64 = 0;

const NUM_PAGES: u32 = 3;

const buf_size: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
const buf_size_pixels: usize = buf_size / @sizeOf(z2d.pixel.ARGB);

/// Counts successful raw snapshots since the video session reset.
pub const RawCaptureStats = struct {
    /// Counts successful raw snapshots since the video session reset.
    count: u64,
    /// Accumulates nanoseconds spent copying those snapshots.
    total_ns: u64,

    /// Returns a saturating delta between two session snapshots.
    pub fn subtract(after: RawCaptureStats, before: RawCaptureStats) RawCaptureStats {
        return .{
            .count = after.count -| before.count,
            .total_ns = after.total_ns -| before.total_ns,
        };
    }
};

var raw_capture_lifetime: RawCaptureStats = .{ .count = 0, .total_ns = 0 };

const benchmark_hash_offset: u64 = 1469598103934665603;
const benchmark_hash_prime: u64 = 1099511628211;
var benchmark_hash_request: ?u2 = null;
var benchmark_frame_hashes: [3]?u64 = .{ null, null, null };
var benchmark_hash_cost_ns: u64 = 0;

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

fn recordRawCapture(total_ns: u64) void {
    raw_capture_count += 1;
    raw_capture_ns_total += total_ns;
    raw_capture_lifetime.count += 1;
    raw_capture_lifetime.total_ns += total_ns;
}

/// Clears the current performance-log window without changing lifetime totals.
pub fn resetRawCaptureWindow() void {
    raw_capture_count = 0;
    raw_capture_ns_total = 0;
}

const OverlayData = struct {
    spans: []OverlaySpan,
    pixels: []u32,
};

fn preprocessOverlay(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) !OverlayData {
    const pixel_count = @as(usize, width) * height;
    std.debug.assert(rgba.len == pixel_count * 4);

    var span_count: usize = 0;
    var packed_pixel_count: usize = 0;
    var staging_row: u32 = 0;
    while (staging_row < height) : (staging_row += 1) {
        const screen_row = height - 1 - staging_row;
        var staging_col: u32 = 0;
        while (staging_col < width) {
            const screen_col = width - 1 - staging_col;
            const source_index = (@as(usize, screen_row) * width + screen_col) * 4;
            if (rgba[source_index + 3] == 0) {
                staging_col += 1;
                continue;
            }

            span_count += 1;
            while (staging_col < width) : (staging_col += 1) {
                const run_screen_col = width - 1 - staging_col;
                const run_source_index = (@as(usize, screen_row) * width + run_screen_col) * 4;
                if (rgba[run_source_index + 3] == 0) break;
                packed_pixel_count += 1;
            }
        }
    }

    const spans = try allocator.alloc(OverlaySpan, span_count);
    errdefer allocator.free(spans);
    const pixels = try allocator.alloc(u32, packed_pixel_count);
    errdefer allocator.free(pixels);

    var span_index: usize = 0;
    var pixel_index: usize = 0;
    staging_row = 0;
    while (staging_row < height) : (staging_row += 1) {
        const screen_row = height - 1 - staging_row;
        var staging_col: u32 = 0;
        while (staging_col < width) {
            const screen_col = width - 1 - staging_col;
            const source_index = (@as(usize, screen_row) * width + screen_col) * 4;
            if (rgba[source_index + 3] == 0) {
                staging_col += 1;
                continue;
            }

            const run_start = staging_col;
            const run_pixel_start = pixel_index;
            while (staging_col < width) : (staging_col += 1) {
                const run_screen_col = width - 1 - staging_col;
                const run_source_index = (@as(usize, screen_row) * width + run_screen_col) * 4;
                if (rgba[run_source_index + 3] == 0) break;
                pixels[pixel_index] = @as(u32, rgba[run_source_index + 2]) |
                    (@as(u32, rgba[run_source_index + 1]) << 8) |
                    (@as(u32, rgba[run_source_index]) << 16) |
                    (@as(u32, rgba[run_source_index + 3]) << 24);
                pixel_index += 1;
            }
            spans[span_index] = .{
                .dst_offset = staging_row * width + run_start,
                .len = staging_col - run_start,
                .pixels_offset = @intCast(run_pixel_start),
            };
            span_index += 1;
        }
    }

    return .{ .spans = spans, .pixels = pixels };
}

fn releaseOverlay(allocator: std.mem.Allocator) void {
    mi_gfx_overlay_ready = false;
    if (framebuffer.overlay_spans) |spans| {
        allocator.free(spans);
        framebuffer.overlay_spans = null;
    }
    if (framebuffer.overlay_pixels) |pixels| {
        allocator.free(pixels);
        framebuffer.overlay_pixels = null;
    }
}

fn copyRawCoreFrame(
    destination: []u8,
    source: []const u8,
    source_pitch: usize,
    width: u32,
    height: u32,
    bytes_per_pixel: usize,
) void {
    if (width == 0 or height == 0) return;

    const row_bytes = @as(usize, width) * bytes_per_pixel;
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const source_offset = @as(usize, row) * source_pitch;
        const destination_offset = @as(usize, row) * row_bytes;
        @memcpy(
            destination[destination_offset..][0..row_bytes],
            source[source_offset..][0..row_bytes],
        );
    }
}

const SoftwareFrame = struct {
    bytes: [*]const u8,
    width: u32,
    height: u32,
    pitch: usize,
    bytes_per_pixel: usize,
    format: video_state.RawCoreFormat,
};

const NeonCoreInput = struct {
    frame: SoftwareFrame,
    format: u32,
    destination_stride: u32,
    draw_w: u32,
    draw_h: u32,
    x_offset: u32,
    y_offset: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
};

const NeonViewportGeometry = struct {
    x_offset: u32,
    y_offset: u32,
    draw_w: u32,
    draw_h: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
};

fn stageNeonCoreFrame(destination: []u32, input: NeonCoreInput) bool {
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

    @memset(destination[0..destination_pixels], 0xff000000);

    switch (input.format) {
        libretro.RETRO_PIXEL_FORMAT_RGB565 => c_neon.scale_neon_rgb565_to_bgra32(
            @ptrCast(@alignCast(input.frame.bytes)),
            @intCast(input.frame.pitch / @sizeOf(u16)),
            destination.ptr,
            input.destination_stride,
            device.config.screen_height,
            input.draw_w,
            input.draw_h,
            &bounded_col_lut_rev,
            &bounded_row_lut,
            input.destination_stride - input.x_offset - input.draw_w,
            input.y_offset,
            @intFromEnum(display_effect.DisplayEffect.off),
        ),
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => c_neon.scale_neon_xrgb8888_to_bgra32(
            @ptrCast(@alignCast(input.frame.bytes)),
            @intCast(input.frame.pitch / @sizeOf(u32)),
            destination.ptr,
            input.destination_stride,
            device.config.screen_height,
            input.draw_w,
            input.draw_h,
            &bounded_col_lut_rev,
            &bounded_row_lut,
            input.destination_stride - input.x_offset - input.draw_w,
            input.y_offset,
        ),
        else => unreachable,
    }
    return true;
}

fn fillNeonFallbackLuts(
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
        const source_col = (@as(u64, draw_w - 1 - col) * source_width) / draw_w;
        col_lut_rev[col] = @intCast(@min(source_col, @as(u64, source_width - 1)));
    }
    var row: u32 = 0;
    while (row < draw_h) : (row += 1) {
        const source_row = (@as(u64, row) * source_height) / draw_h;
        row_lut[row] = @intCast(@min(source_row, @as(u64, source_height - 1)));
    }
    return true;
}

fn renderNeonBaseFrame(back: u32, frame: SoftwareFrame, geometry: NeonViewportGeometry) bool {
    if (back >= NUM_PAGES or frame.width == 0 or frame.height == 0 or geometry.draw_w == 0 or geometry.draw_h == 0 or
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
    const destination = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    return stageNeonCoreFrame(destination, .{
        .frame = frame,
        .format = format,
        .destination_stride = device.config.screen_width,
        .draw_w = geometry.draw_w,
        .draw_h = geometry.draw_h,
        .x_offset = geometry.x_offset,
        .y_offset = geometry.y_offset,
        .col_lut_rev = bounded_col_lut_rev[0..geometry.draw_w],
        .row_lut = bounded_row_lut[0..geometry.draw_h],
    });
}

const MiGfxPlanOrNeonFallback = union(enum) {
    hardware: *mi_gfx.FrameLease,
    software,
    failed,
};

inline fn selectMiGfxPlanOrRenderNeonFallback(
    plan: ?*mi_gfx.FrameLease,
    back: u32,
    frame: SoftwareFrame,
    geometry: NeonViewportGeometry,
) MiGfxPlanOrNeonFallback {
    if (plan) |lease| return .{ .hardware = lease };
    if (!renderNeonBaseFrame(back, frame, geometry)) return .failed;
    return .software;
}

fn copyStagedArgbFrameToTightPage(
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

fn validateSoftwareFrameSpan(frame: SoftwareFrame, storage_len: ?usize) bool {
    const expected_bytes_per_pixel: usize = switch (frame.format) {
        .rgb565 => 2,
        .xrgb8888 => 4,
    };
    if (frame.width == 0 or frame.height == 0 or frame.bytes_per_pixel != expected_bytes_per_pixel) return false;
    const row_bytes = std.math.mul(usize, @as(usize, frame.width), expected_bytes_per_pixel) catch return false;
    if (frame.pitch < row_bytes or frame.pitch % expected_bytes_per_pixel != 0 or frame.pitch > std.math.maxInt(u32)) return false;
    const span = std.math.mul(usize, frame.pitch, @as(usize, frame.height)) catch return false;
    if (storage_len) |available| if (span > available) return false;
    return true;
}

fn validateSoftwareFrame(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
    pixel_format: u32,
) ?SoftwareFrame {
    const ptr = data orelse return null;
    if (@intFromPtr(ptr) == std.math.maxInt(usize)) return null;

    const format: video_state.RawCoreFormat = switch (pixel_format) {
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => .xrgb8888,
        libretro.RETRO_PIXEL_FORMAT_RGB565 => .rgb565,
        else => return null,
    };
    const w: u32 = @intCast(width);
    const h: u32 = @intCast(height);
    if (w == 0 or h == 0 or w > device.config.screen_width * 4 or h > device.config.screen_height * 4) return null;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(ptr),
        .width = w,
        .height = h,
        .pitch = pitch,
        .bytes_per_pixel = if (format == .xrgb8888) 4 else 2,
        .format = format,
    };
    if (!validateSoftwareFrameSpan(frame, null)) return null;
    return frame;
}

fn benchmarkHashMixByte(hash: *u64, byte: u8) void {
    hash.* ^= byte;
    hash.* *%= benchmark_hash_prime;
}

fn benchmarkHashMixU32(hash: *u64, value: u32) void {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, value, .little);
    for (bytes) |byte| benchmarkHashMixByte(hash, byte);
}

fn benchmarkFrameHash(frame: SoftwareFrame) u64 {
    var hash = benchmark_hash_offset;
    benchmarkHashMixU32(&hash, frame.width);
    benchmarkHashMixU32(&hash, frame.height);
    benchmarkHashMixU32(&hash, @intCast(frame.bytes_per_pixel));

    const row_bytes = frame.width * frame.bytes_per_pixel;
    var row: u32 = 0;
    while (row < frame.height) : (row += 1) {
        const row_start = @as(usize, row) * frame.pitch;
        for (frame.bytes[row_start..][0..row_bytes]) |byte| benchmarkHashMixByte(&hash, byte);
    }
    return hash;
}

/// Requests a one-shot hash of the next valid software frame for a checkpoint.
pub fn requestBenchmarkFrameHash(slot: u2) void {
    if (slot >= benchmark_frame_hashes.len) return;
    benchmark_hash_request = slot;
    benchmark_hash_cost_ns = 0;
}

/// Returns the three checkpoint hashes captured during this video session.
pub fn benchmarkFrameHashes() [3]?u64 {
    return benchmark_frame_hashes;
}

/// Takes and clears the most recent checkpoint hash cost.
pub fn takeBenchmarkHashCostNs() u64 {
    const cost = benchmark_hash_cost_ns;
    benchmark_hash_cost_ns = 0;
    return cost;
}

/// Clears checkpoint hashes, pending requests, and one-shot timing state.
pub fn resetBenchmarkFrameHashes() void {
    benchmark_hash_request = null;
    benchmark_frame_hashes = .{ null, null, null };
    benchmark_hash_cost_ns = 0;
}

fn captureRawCoreFrame(frame: SoftwareFrame) bool {
    if (osd_state.raw_snapshot_state != .requested) return false;
    const copy_width = @min(frame.width, @as(u32, device.config.screen_width));
    const copy_height = @min(frame.height, @as(u32, device.config.screen_height));
    const row_bytes = std.math.mul(usize, @as(usize, copy_width), frame.bytes_per_pixel) catch {
        cancelRawSnapshot();
        return false;
    };
    const packed_bytes = std.math.mul(usize, row_bytes, @as(usize, copy_height)) catch {
        cancelRawSnapshot();
        return false;
    };
    if (packed_bytes > osd_state.raw_core_buf.len) {
        cancelRawSnapshot();
        return false;
    }

    const capture_start_ns = nowNs();
    var row: u32 = 0;
    while (row < copy_height) : (row += 1) {
        const source_offset = std.math.mul(usize, @as(usize, row), frame.pitch) catch {
            cancelRawSnapshot();
            return false;
        };
        const destination_offset = std.math.mul(usize, @as(usize, row), row_bytes) catch {
            cancelRawSnapshot();
            return false;
        };
        @memcpy(
            osd_state.raw_core_buf[destination_offset..][0..row_bytes],
            frame.bytes[source_offset..][0..row_bytes],
        );
    }
    const elapsed_ns = nowNs() -| capture_start_ns;
    recordRawCapture(elapsed_ns);
    osd_state.raw_core_w = copy_width;
    osd_state.raw_core_h = copy_height;
    osd_state.raw_core_format = frame.format;
    osd_state.raw_core_pitch = row_bytes;
    osd_state.raw_snapshot_state = .ready;
    return true;
}

fn captureSaveStateFrame(frame: SoftwareFrame) bool {
    const state = &video_state.save_state_frame;
    if (!state.tracking) return false;
    const allocator = state.allocator orelse {
        state.tracking = false;
        return false;
    };

    const row_bytes = std.math.mul(usize, @as(usize, frame.width), frame.bytes_per_pixel) catch {
        return false;
    };
    const packed_bytes = std.math.mul(usize, row_bytes, @as(usize, frame.height)) catch {
        return false;
    };
    const native_format: core_frame.PixelFormat = switch (frame.format) {
        .rgb565 => .rgb565,
        .xrgb8888 => .xrgb8888,
    };

    if (state.frame) |*retained| {
        if (retained.width == frame.width and retained.height == frame.height and
            retained.format == native_format and
            retained.pixels.len == packed_bytes)
        {
            var row: u32 = 0;
            while (row < frame.height) : (row += 1) {
                const source_offset = std.math.mul(usize, @as(usize, row), frame.pitch) catch return false;
                const destination_offset = std.math.mul(usize, @as(usize, row), row_bytes) catch return false;
                @memcpy(retained.pixels[destination_offset..][0..row_bytes], frame.bytes[source_offset..][0..row_bytes]);
            }
            return true;
        }
    }

    const pixels = allocator.alloc(u8, packed_bytes) catch {
        return false;
    };

    var row: u32 = 0;
    while (row < frame.height) : (row += 1) {
        const source_offset = std.math.mul(usize, @as(usize, row), frame.pitch) catch {
            allocator.free(pixels);
            return false;
        };
        const destination_offset = std.math.mul(usize, @as(usize, row), row_bytes) catch {
            allocator.free(pixels);
            return false;
        };
        @memcpy(pixels[destination_offset..][0..row_bytes], frame.bytes[source_offset..][0..row_bytes]);
    }

    state.capture(.{
        .width = frame.width,
        .height = frame.height,
        .format = native_format,
        .pixels = pixels,
    });
    return true;
}

/// Requests that the next valid software frame be retained for settings preview.
pub fn requestRawSnapshot() void {
    if (osd_state.raw_snapshot_state == .requested) return;
    clearRawSnapshot();
    osd_state.raw_snapshot_state = .requested;
}

/// Starts or continues retaining the latest valid core frame for Save States.
pub fn requestSaveStateFrame(allocator: std.mem.Allocator) void {
    video_state.save_state_frame.request(allocator);
}

/// Returns the retained packed frame used by the Save States menu.
pub fn saveStateFrameView() ?core_frame.FrameView {
    return video_state.save_state_frame.view();
}

/// Releases a pending capture or retained Save States frame.
pub fn clearSaveStateFrame() void {
    video_state.save_state_frame.clear();
}

/// Encodes the retained native frame to its existing `.screenshot.raw` path.
pub fn writeSaveStateFrame(path: [:0]const u8) bool {
    const frame = saveStateFrameView() orelse return false;
    const allocator = video_state.save_state_frame.allocator orelse return false;
    const encoded = core_frame.encode(allocator, frame) catch return false;
    defer allocator.free(encoded);

    var temp_buf: [1024]u8 = undefined;
    const temp_path = std.fmt.bufPrintZ(&temp_buf, "{s}.tmp", .{path}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);

    const fd_raw: isize = @bitCast(linux.open(temp_path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644));
    if (fd_raw < 0) return false;
    const fd: i32 = @intCast(fd_raw);

    const file_ok = blk: {
        defer _ = linux.close(fd);
        var written: usize = 0;
        while (written < encoded.len) {
            const n: isize = @bitCast(linux.write(fd, encoded.ptr + written, encoded.len - written));
            if (n <= 0) break :blk false;
            written += @intCast(n);
        }

        const sync_result: isize = @bitCast(linux.syscall1(.fsync, @intCast(fd)));
        if (sync_result < 0) break :blk false;
        break :blk true;
    };
    if (!file_ok) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);
        return false;
    }

    const rename_result: isize = @bitCast(linux.renameat(linux.AT.FDCWD, temp_path.ptr, linux.AT.FDCWD, path.ptr));
    if (rename_result < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);
        return false;
    }
    return true;
}

fn coreFrameArgb(frame: core_frame.FrameView, x: u32, y: u32) u32 {
    const bytes_per_pixel = frame.format.bytesPerPixel();
    const offset = (@as(usize, y) * frame.width + x) * bytes_per_pixel;
    return switch (frame.format) {
        .xrgb8888 => std.mem.readInt(u32, frame.pixels[offset..][0..4], .little) | 0xff000000,
        .rgb565 => blk: {
            const pixel = std.mem.readInt(u16, frame.pixels[offset..][0..2], .little);
            const r5 = @as(u32, (pixel >> 11) & 0x1f);
            const g6 = @as(u32, (pixel >> 5) & 0x3f);
            const b5 = @as(u32, pixel & 0x1f);
            const r = (r5 << 3) | (r5 >> 2);
            const g = (g6 << 2) | (g6 >> 4);
            const b = (b5 << 3) | (b5 >> 2);
            break :blk 0xff000000 | (r << 16) | (g << 8) | b;
        },
    };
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

fn overlayPixelAt(offset: usize) u32 {
    const spans = framebuffer.overlay_spans orelse return 0;
    const pixels = framebuffer.overlay_pixels orelse return 0;
    var low: usize = 0;
    var high: usize = spans.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const span = spans[middle];
        const start = @as(usize, span.dst_offset);
        if (offset < start) {
            high = middle;
        } else if (offset - start >= span.len) {
            low = middle + 1;
        } else {
            const pixel_index = @as(usize, span.pixels_offset) + (offset - start);
            return if (pixel_index < pixels.len) pixels[pixel_index] else 0;
        }
    }
    return 0;
}

/// Draws a native frame using the current viewport, overlay, and display-effect settings.
pub fn renderCorePreview(destination: []u32, rect: PreviewRect, frame: core_frame.FrameView) bool {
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
    if (scale_state.scale_ready) {
        draw_width = @max(1, @as(u32, @intCast((@as(u64, scale_state.scale_draw_w) * rect.width) / width)));
        draw_height = @max(1, @as(u32, @intCast((@as(u64, scale_state.scale_draw_h) * rect.height) / height)));
        offset_x = @intCast((@as(u64, scale_state.scale_x_off) * rect.width) / width);
        offset_y = @intCast((@as(u64, scale_state.scale_y_off) * rect.height) / height);
        draw_width = @min(draw_width, rect.width -| offset_x);
        draw_height = @min(draw_height, rect.height -| offset_y);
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

    const cell_width = display_effect.lcdGridCellsPerPeriod(frame.width, draw_width);
    const cell_height = display_effect.lcdGridCellsPerPeriod(frame.height, draw_height);
    row = 0;
    while (row < draw_height) : (row += 1) {
        const source_y = @min(@as(u32, @intCast((@as(u64, row) * frame.height) / draw_height)), frame.height - 1);
        var col: u32 = 0;
        while (col < draw_width) : (col += 1) {
            const source_x = @min(@as(u32, @intCast((@as(u64, col) * frame.width) / draw_width)), frame.width - 1);
            var color = coreFrameArgb(frame, source_x, source_y);
            switch (video_state.effect.active) {
                .off => {},
                .scanlines => if (display_effect.sourceBandDimmed(source_y)) {
                    const red = display_effect.attenuateChannel(.scanlines, @intCast((color >> 16) & 0xff));
                    const green = display_effect.attenuateChannel(.scanlines, @intCast((color >> 8) & 0xff));
                    const blue = display_effect.attenuateChannel(.scanlines, @intCast(color & 0xff));
                    color = 0xff000000 | (@as(u32, red) << 16) | (@as(u32, green) << 8) | blue;
                },
                .lcd => {
                    const lcd = display_effect.lcdOverlayPixel(
                        source_x,
                        source_y,
                        source_x % cell_width == 0,
                        source_y % cell_height == 0,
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
                const physical_x = width - 1 - screen_x;
                const physical_y = height - 1 - screen_y;
                const overlay_offset = @as(usize, physical_y) * width + physical_x;
                const destination_offset = (@as(usize, rect.y + overlay_row) * stride) + rect.x + overlay_col;
                destination[destination_offset] = blendArgb(destination[destination_offset], overlayPixelAt(overlay_offset));
            }
        }
    }
    return true;
}

/// Draws a native frame with explicit launcher settings through the same
/// compositor used by Save States, without changing the active game settings.
pub fn renderCorePreviewWithSettings(
    allocator: std.mem.Allocator,
    destination: []u32,
    rect: PreviewRect,
    frame: core_frame.FrameView,
    settings: CorePreviewSettings,
) bool {
    const previous_scale = scale_state.*;
    const previous_effect = video_state.effect.active;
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
        video_state.effect.active = previous_effect;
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
    video_state.effect.active = settings.display_effect;

    if (settings.overlay_path) |path| {
        var overlay_width: c_int = 0;
        var overlay_height: c_int = 0;
        var overlay_channels: c_int = 0;
        const decoded = c_stbi.stbi_load(path.ptr, &overlay_width, &overlay_height, &overlay_channels, 4);
        if (decoded != null) {
            defer c_stbi.stbi_image_free(decoded);
            if (overlay_width == @as(c_int, @intCast(device.config.screen_width)) and
                overlay_height == @as(c_int, @intCast(device.config.screen_height)))
            {
                const overlay_byte_count = device.config.screen_width * device.config.screen_height * 4;
                if (preprocessOverlay(
                    allocator,
                    decoded[0..overlay_byte_count],
                    device.config.screen_width,
                    device.config.screen_height,
                )) |overlay| {
                    temporary_overlay = overlay;
                    framebuffer.overlay_spans = overlay.spans;
                    framebuffer.overlay_pixels = overlay.pixels;
                } else |_| {
                    argonrun_log.warn("preview: overlay preprocessing failed; composing without overlay");
                }
            } else {
                argonrun_log.warn("preview: overlay dimensions do not match the display; composing without overlay");
            }
        } else {
            argonrun_log.warn("preview: overlay could not be decoded; composing without overlay");
        }
    }

    return renderCorePreview(destination, rect, frame);
}

/// Presents a runner-owned UI canvas through the normal framebuffer/page path.
pub fn presentUiFrame(pixels: []const u32) void {
    const pixel_count = buf_size / @sizeOf(u32);
    if (pixels.len < pixel_count) return;
    const page_count = @max(framebuffer.active_pages, 1);
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % page_count else 0;
    framebuffer.blit_thread.waitUntilPageAvailable(back);
    const destination = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    @memcpy(destination[0..pixel_count], pixels[0..pixel_count]);
    submitVideoBuffer(back, false);
}

/// Reports whether a retained settings preview frame is ready.
pub fn rawSnapshotReady() bool {
    return osd_state.raw_snapshot_state == .ready;
}

/// Cancels a pending settings preview request.
pub fn cancelRawSnapshot() void {
    if (osd_state.raw_snapshot_state != .requested) return;
    clearRawSnapshot();
}

/// Discards a retained settings preview frame.
pub fn clearRawSnapshot() void {
    osd_state.raw_snapshot_state = .empty;
    osd_state.raw_core_w = 0;
    osd_state.raw_core_h = 0;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = 0;
}

/// Returns raw snapshot counters since the video session reset.
pub fn rawCaptureStats() RawCaptureStats {
    return raw_capture_lifetime;
}

fn fillMiGfxScanlineRows(
    destination: []u32,
    frame_height: u32,
    y_offset: u32,
    safe_h: u32,
    row_lut: []const u32,
) void {
    if (frame_height == 0 or destination.len < frame_height or safe_h == 0 or
        @as(usize, @intCast(safe_h)) > row_lut.len or y_offset > frame_height or
        safe_h > frame_height - y_offset)
    {
        return;
    }

    @memset(destination[0..frame_height], 0);
    const dst_y = frame_height - y_offset - safe_h;
    var destination_row: u32 = 0;
    while (destination_row < safe_h) : (destination_row += 1) {
        const source_row = row_lut[safe_h - 1 - destination_row];
        destination[dst_y + destination_row] = source_row;
    }
}

const MiGfxFrameInfo = struct {
    hardware_available: bool,
    present_ready: bool,
    scale_ready: bool,
    draw_w: u32,
    draw_h: u32,
    safe_w: u32,
    safe_h: u32,
    clear_source_available: bool = false,
    overlay_layer_available: bool = false,
    osd_layer_available: bool = false,
    badge_layer_available: bool = false,
    source_width: ?u32 = null,
    source_height: ?u32 = null,
    overlay_active: bool,
    effect_active: bool,
    lcd_effect_active: bool = false,
    scanline_mask_available: bool = true,
    lcd_mask_available: bool = true,
    osd_active: bool,
    fast_forward_active: bool,
};

fn miGfxSourceFitsStaging(width: u32, height: u32) bool {
    return width > 0 and height > 0 and
        width <= device.config.screen_width and height <= device.config.screen_height;
}

fn miGfxFrameEligible(info: MiGfxFrameInfo) bool {
    const effect_ready = if (!info.effect_active)
        true
    else if (info.lcd_effect_active)
        info.lcd_mask_available
    else
        info.scanline_mask_available;
    const source_fits_staging = if (info.source_width != null and info.source_height != null)
        miGfxSourceFitsStaging(info.source_width.?, info.source_height.?)
    else
        true;
    return info.hardware_available and info.present_ready and
        source_fits_staging and
        info.clear_source_available and
        info.scale_ready and info.draw_w > 0 and info.draw_h > 0 and
        info.draw_w <= device.config.screen_width and info.draw_h <= device.config.screen_height and
        info.safe_w > 0 and info.safe_h > 0 and info.safe_w <= info.draw_w and
        info.safe_h <= info.draw_h and
        (!info.overlay_active or info.overlay_layer_available) and
        effect_ready and
        (!info.osd_active or info.osd_layer_available) and
        (!info.fast_forward_active or info.badge_layer_available);
}

const MiGfxTile = struct {
    pixels: []const z2d.pixel.ARGB,
    width: u32,
    height: u32,
    logical_x: u32,
    logical_y: u32,
};

const MiGfxOsdState = union(enum) {
    inactive,
    offscreen: MiGfxTile,
    visible: MiGfxTile,
    unavailable,
};

const MiGfxFrameInput = struct {
    frame: SoftwareFrame,
    back: u32,
    format: u32,
    x_offset: u32,
    y_offset: u32,
    draw_w: u32,
    draw_h: u32,
    safe_w: u32,
    safe_h: u32,
    col_lut_rev: []const u32 = &.{},
    row_lut: []const u32 = &.{},
};

const MiGfxLcdMaskRequest = struct {
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
};

fn miGfxRgb565LcdMaskRequest(x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) MiGfxLcdMaskRequest {
    const destination = miGfxDestinationRect(x_offset, y_offset, safe_w, safe_h);
    return .{
        .dst_x = destination.x,
        .dst_y = destination.y,
        .dst_w = safe_w,
        .dst_h = safe_h,
    };
}

const MiGfxPlanResources = struct {
    clear_source: ?mi_gfx.PlanSource = null,
    core_source: ?mi_gfx.PlanSource = null,
    effect_source: ?mi_gfx.PlanSource = null,
    overlay_source: ?mi_gfx.PlanSource = null,
    osd_source: ?mi_gfx.PlanSource = null,
    badge_source: ?mi_gfx.PlanSource = null,
    effect: display_effect.DisplayEffect = .off,
    overlay_active: bool = false,
    osd_tile: ?MiGfxTile = null,
    badge_active: bool = false,
};

fn copyMiGfxTileLayer(
    destination: []u8,
    destination_stride_bytes: u32,
    tile: []const z2d.pixel.ARGB,
    width: u32,
    height: u32,
) bool {
    if (width == 0 or height == 0 or width > device.config.screen_width or height > mi_gfx.osdLayerDimensions(device.config.screen_width, device.config.default_ui_scale).height) return false;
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

fn copyMiGfxOverlayLayer(destination: []u8, spans: []const OverlaySpan, pixels: []const u32) bool {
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

fn miGfxOverlayHasSpans() bool {
    return if (framebuffer.overlay_spans) |spans| spans.len != 0 else false;
}

fn prepareCachedMiGfxOverlayLayer(destination: []u8, spans: []const OverlaySpan, pixels: []const u32, ready: *bool) bool {
    if (ready.*) return true;
    if (!copyMiGfxOverlayLayer(destination, spans, pixels)) return false;
    ready.* = true;
    return true;
}

fn prepareMiGfxOverlayLayer() bool {
    const destination = mi_gfx.layerBytes(.overlay) orelse return false;
    const spans = framebuffer.overlay_spans;
    if (spans == null or spans.?.len == 0) {
        @memset(destination, 0);
        return true;
    }
    const pixels = framebuffer.overlay_pixels orelse return false;
    return prepareCachedMiGfxOverlayLayer(destination, spans.?, pixels, &mi_gfx_overlay_ready);
}

fn prepareMiGfxTileLayer(tile: []const z2d.pixel.ARGB, width: u32, height: u32) bool {
    const destination = mi_gfx.layerBytes(.osd) orelse return false;
    const stride_bytes = mi_gfx.layerStrideBytes(.osd) orelse return false;
    return copyMiGfxTileLayer(destination, stride_bytes, tile, width, height);
}

fn prepareMiGfxBadgeLayer() bool {
    const destination = mi_gfx.layerBytes(.badge) orelse return false;
    const stride_bytes = mi_gfx.layerStrideBytes(.badge) orelse return false;
    return copyMiGfxTileLayer(destination, stride_bytes, osd.ff_badge_tile[0..], osd.FF_BADGE_W, osd.BADGE_H);
}

fn miGfxOsdStateForTile(tile: MiGfxTile) MiGfxOsdState {
    if (tile.logical_y >= device.config.screen_height) return .{ .offscreen = tile };

    var visible_tile = tile;
    visible_tile.height = @min(tile.height, device.config.screen_height - tile.logical_y);
    return .{ .visible = visible_tile };
}

fn activeMiGfxOsdState() MiGfxOsdState {
    const ui_layout = UiLayout.init(device.config.screen_width, device.config.screen_height, requested_ui_scale, device.config.default_ui_scale);
    osd.ensureLayout(ui_layout);
    if (!osd.usesLegacyFlipTiles(ui_layout)) {
        if (osd.active_osd == .none) return .inactive;
        const kind = osd.getActiveCardType();
        const level = if (kind == .disc) osd.disc_num_cache else osd.osd_level_cache;
        const tile = osd.renderLayoutTile(framebuffer.g_io, framebuffer.g_allocator, ui_layout, kind, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        const pos = osd.layoutTilePosition(ui_layout, kind, osd.anim_t, osd.anim_state != .dismissing);
        return miGfxOsdStateForTile(.{
            .pixels = tile.pixels,
            .width = tile.width,
            .height = tile.height,
            .logical_x = pos.x,
            .logical_y = pos.y,
        });
    }
    switch (osd.active_osd) {
        .volume, .brightness, .disc, .warning => {
            if (!osd.strip_tile_ready) {
                const card_type = osd.getActiveCardType();
                const level = if (card_type == .disc) osd.disc_num_cache else osd.osd_level_cache;
                osd.renderStripTile(framebuffer.g_io, framebuffer.g_allocator, card_type, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.strip_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedStripY(osd.anim_t, osd.anim_state != .dismissing);
            const tile = MiGfxTile{
                .pixels = osd.strip_tile[0..],
                .width = osd.STRIP_W,
                .height = osd.STRIP_H,
                .logical_x = 0,
                .logical_y = logical_y,
            };
            return miGfxOsdStateForTile(tile);
        },
        .hints => {
            if (!osd.hints_card_tile_ready) {
                osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .hints, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.hints_card_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedHintsCardY(osd.anim_t, osd.anim_state != .dismissing);
            const tile = MiGfxTile{
                .pixels = osd.hints_card_tile[0..],
                .width = osd.HINTS_CARD_TILE_W,
                .height = osd.HINTS_CARD_TILE_H,
                .logical_x = HINTS_CARD_X_LOGICAL,
                .logical_y = logical_y,
            };
            return miGfxOsdStateForTile(tile);
        },
        .settings => {
            if (!osd.settings_card_tile_ready) {
                osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .settings, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.settings_card_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedSettingsCardY(osd.anim_t, osd.anim_state != .dismissing);
            const tile = MiGfxTile{
                .pixels = osd.settings_card_tile[0..],
                .width = osd.SETTINGS_CARD_TILE_W,
                .height = osd.SETTINGS_CARD_TILE_H,
                .logical_x = SETTINGS_CARD_X_LOGICAL,
                .logical_y = logical_y,
            };
            return miGfxOsdStateForTile(tile);
        },
        .none => return .inactive,
    }
}

fn activeMiGfxOsdTile() ?MiGfxTile {
    return switch (activeMiGfxOsdState()) {
        .inactive, .unavailable => null,
        .offscreen, .visible => |tile| tile,
    };
}

fn miGfxOsdLayerRequired(state: MiGfxOsdState) bool {
    return switch (state) {
        .inactive, .offscreen => false,
        .visible, .unavailable => true,
    };
}

fn miGfxVisibleOsdTile(state: MiGfxOsdState) ?MiGfxTile {
    return switch (state) {
        .visible => |tile| tile,
        .inactive, .offscreen, .unavailable => null,
    };
}

fn appendMiGfxBlendSource(
    lease: *mi_gfx.FrameLease,
    source: ?mi_gfx.PlanSource,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: @TypeOf(@as(mi_gfx.PrimaryOperation, undefined).rotation),
) bool {
    const source_value = source orelse return false;
    return lease.plan.append(.{ .blend = .{
        .source = source_value,
        .dst_x = dst_x,
        .dst_y = dst_y,
        .dst_w = dst_w,
        .dst_h = dst_h,
        .rotation = rotation,
    } });
}

fn appendMiGfxOverlaySource(lease: *mi_gfx.FrameLease, source: ?mi_gfx.PlanSource) bool {
    return appendMiGfxBlendSource(lease, source, 0, 0, device.config.screen_width, device.config.screen_height, .none);
}

fn appendMiGfxOsdSource(lease: *mi_gfx.FrameLease, source: ?mi_gfx.PlanSource, tile: MiGfxTile) bool {
    if (tile.width == 0 or tile.height == 0 or tile.logical_x > device.config.screen_width or
        tile.width > device.config.screen_width - tile.logical_x or tile.logical_y > device.config.screen_height or
        tile.height > device.config.screen_height - tile.logical_y)
    {
        return false;
    }
    return appendMiGfxBlendSource(
        lease,
        source,
        device.config.screen_width - tile.logical_x - tile.width,
        device.config.screen_height - tile.logical_y - tile.height,
        tile.width,
        tile.height,
        .rotate_180,
    );
}

fn appendMiGfxBadgeSource(lease: *mi_gfx.FrameLease, source: ?mi_gfx.PlanSource) bool {
    return appendMiGfxBlendSource(
        lease,
        source,
        device.config.screen_width - FF_BADGE_X - osd.FF_BADGE_W,
        device.config.screen_height - FF_BADGE_Y - osd.BADGE_H,
        osd.FF_BADGE_W,
        osd.BADGE_H,
        .rotate_180,
    );
}

fn appendMiGfxOverlay(lease: *mi_gfx.FrameLease, dst_padd: u64) bool {
    _ = dst_padd;
    if (!miGfxOverlayHasSpans()) return true;
    const source = mi_gfx.layerSource(.overlay, device.config.screen_width, device.config.screen_height, mi_gfx.overlayLayerUsedBytes());
    return appendMiGfxOverlaySource(lease, source);
}

fn appendMiGfxOsd(lease: *mi_gfx.FrameLease, tile: MiGfxTile) bool {
    const stride_bytes = mi_gfx.layerStrideBytes(.osd) orelse return false;
    const used_bytes = std.math.mul(u32, tile.height, stride_bytes) catch return false;
    const source = mi_gfx.layerSource(.osd, tile.width, tile.height, used_bytes);
    return appendMiGfxOsdSource(lease, source, tile);
}

fn appendMiGfxBadge(lease: *mi_gfx.FrameLease) bool {
    const stride_bytes = mi_gfx.layerStrideBytes(.badge) orelse return false;
    const used_bytes = std.math.mul(u32, osd.BADGE_H, stride_bytes) catch return false;
    const source = mi_gfx.layerSource(.badge, osd.FF_BADGE_W, osd.BADGE_H, used_bytes);
    return appendMiGfxBadgeSource(lease, source);
}

fn buildMiGfxFramePlan(
    lease: *mi_gfx.FrameLease,
    input: MiGfxFrameInput,
    resources: MiGfxPlanResources,
) bool {
    lease.plan = .{};
    if (input.frame.width == 0 or input.frame.height == 0 or input.draw_w == 0 or input.draw_h == 0 or
        input.safe_w == 0 or input.safe_h == 0 or input.safe_w > input.draw_w or input.safe_h > input.draw_h or
        input.x_offset > device.config.screen_width or input.y_offset > device.config.screen_height or
        input.safe_w > device.config.screen_width - input.x_offset or input.safe_h > device.config.screen_height - input.y_offset)
    {
        return false;
    }

    const clear_source = resources.clear_source orelse return false;
    const core_source = resources.core_source orelse return false;
    if (!lease.plan.append(.{ .primary = .{
        .source = clear_source,
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = device.config.screen_width,
        .dst_h = device.config.screen_height,
        .rotation = .none,
    } })) return false;

    const destination = miGfxDestinationRect(input.x_offset, input.y_offset, input.safe_w, input.safe_h);
    if (!mi_gfx.isValidArgb8888Blit(core_source.width, core_source.height, core_source.stride_bytes, 0, 0, device.config.screen_width, device.config.screen_height)) return false;
    if (!lease.plan.append(.{ .primary = .{
        .source = core_source,
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = device.config.screen_width,
        .dst_h = device.config.screen_height,
        .rotation = .none,
    } })) return false;

    const is_xrgb = input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888;

    switch (resources.effect) {
        .off => {},
        .scanlines => {
            const source = resources.effect_source orelse return false;
            const dst_x = if (is_xrgb) destination.x else 0;
            const dst_y = if (is_xrgb) destination.y else 0;
            const dst_w = if (is_xrgb) input.safe_w else device.config.screen_width;
            const dst_h = if (is_xrgb) input.safe_h else device.config.screen_height;
            const rotation: @TypeOf(@as(mi_gfx.PrimaryOperation, undefined).rotation) = if (is_xrgb) .rotate_180 else .none;
            if (!appendMiGfxBlendSource(lease, source, dst_x, dst_y, dst_w, dst_h, rotation)) return false;
        },
        .lcd => {
            const source = resources.effect_source orelse return false;
            const dst_x = if (is_xrgb) destination.x else 0;
            const dst_y = if (is_xrgb) destination.y else 0;
            const dst_w = if (is_xrgb) input.safe_w else device.config.screen_width;
            const dst_h = if (is_xrgb) input.safe_h else device.config.screen_height;
            const rotation: @TypeOf(@as(mi_gfx.PrimaryOperation, undefined).rotation) = if (is_xrgb) .rotate_180 else .none;
            if (!appendMiGfxBlendSource(lease, source, dst_x, dst_y, dst_w, dst_h, rotation)) return false;
        },
    }

    if (resources.overlay_active and !appendMiGfxOverlaySource(lease, resources.overlay_source)) return false;
    if (resources.osd_tile) |tile| {
        if (tile.logical_y < device.config.screen_height and !appendMiGfxOsdSource(lease, resources.osd_source, tile)) return false;
    }
    if (resources.badge_active and !appendMiGfxBadgeSource(lease, resources.badge_source)) return false;
    return lease.plan.validate();
}

fn buildMiGfxPlanThenStageCore(
    lease: *mi_gfx.FrameLease,
    input: MiGfxFrameInput,
    resources: MiGfxPlanResources,
    staging_pixels: []u32,
    stage_core: *const fn ([]u32, NeonCoreInput) bool,
) bool {
    if (!buildMiGfxFramePlan(lease, input, resources)) return false;
    const core_source = resources.core_source orelse return false;
    const col_lut_rev = if (input.col_lut_rev.len != 0) input.col_lut_rev else scale_state.col_lut_rev[0..];
    const row_lut = if (input.row_lut.len != 0) input.row_lut else scale_state.row_lut[0..];
    return stage_core(staging_pixels, .{
        .frame = input.frame,
        .format = input.format,
        .destination_stride = core_source.stride_bytes / @sizeOf(u32),
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .x_offset = input.x_offset,
        .y_offset = input.y_offset,
        .col_lut_rev = col_lut_rev,
        .row_lut = row_lut,
    });
}

fn softwareCaptureSurface(back: u32) z2d.Surface {
    const pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, framebuffer.pixel_bufs[back][0..]);
    return .{ .image_surface_argb = .{
        .buf = pixels,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    } };
}

fn capturePendingSoftwareFrame(back: u32) void {
    if (!dev_screenshot.claim()) return;
    dev_screenshot.capture(framebuffer.g_io, softwareCaptureSurface(back), .framebuffer_rotated_180) catch {
        argonrun_log.err("video: development screenshot capture failed");
        dev_screenshot.restoreClaim();
        return;
    };
    dev_screenshot.completeClaim();
}

fn disableMiGfx() callconv(.c) void {
    mi_gfx_active.store(false, .release);
    argonrun_log.warn("video: MI_GFX present failed; using software fallback");
}

fn copyMappedPageToTightBuffer(page: u32, destination: []u8) bool {
    const mapped = framebuffer.mmap_ptr orelse return false;
    if (destination.len < buf_size or page >= framebuffer.active_pages or page >= NUM_PAGES) return false;

    const row_bytes = std.math.mul(usize, @as(usize, device.config.screen_width), device.config.bytes_per_pixel) catch return false;
    const line_length = @as(usize, framebuffer.fb_line_length);
    const page_stride = framebuffer.mmap_page_stride;
    if (framebuffer.mmap_size == 0 or line_length < row_bytes or page_stride < row_bytes) return false;

    const page_offset = std.math.mul(usize, @as(usize, page), page_stride) catch return false;
    const page_end = std.math.add(usize, page_offset, page_stride) catch return false;
    if (page_end > framebuffer.mmap_size) return false;

    var row: usize = 0;
    while (row < device.config.screen_height) : (row += 1) {
        const row_offset = std.math.mul(usize, row, line_length) catch return false;
        const source_offset = std.math.add(usize, page_offset, row_offset) catch return false;
        const source_end = std.math.add(usize, source_offset, row_bytes) catch return false;
        const destination_offset = std.math.mul(usize, row, row_bytes) catch return false;
        const destination_end = std.math.add(usize, destination_offset, row_bytes) catch return false;
        if (source_end > page_end or source_end > framebuffer.mmap_size or destination_end > destination.len) return false;
        @memcpy(destination[destination_offset..destination_end], mapped[source_offset..source_end]);
    }
    return true;
}

fn hardwareCaptureSurface(page: u32) ?z2d.Surface {
    if (!copyMappedPageToTightBuffer(page, framebuffer.anim_source[0..])) return null;
    const mapped_bytes: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(framebuffer.anim_source[0..buf_size]);
    const pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, mapped_bytes);
    return .{ .image_surface_argb = .{
        .buf = pixels,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    } };
}

fn capturePendingMiGfxFrame(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    if (!job.gfx_callback_capture_screenshot) return;
    const page = job.gfx_callback_page;

    if (hardwareCaptureSurface(page)) |surface| {
        dev_screenshot.capture(framebuffer.g_io, surface, .framebuffer_rotated_180) catch {
            argonrun_log.err("video: development screenshot capture failed");
            restoreMiGfxScreenshotClaim(job);
            return;
        };
    } else {
        argonrun_log.err("video: development screenshot capture failed; mapped page unavailable");
        dev_screenshot.completeClaim();
        job.gfx_callback_capture_screenshot = false;
        return;
    }
    dev_screenshot.completeClaim();
    job.gfx_callback_capture_screenshot = false;
}

fn miGfxPageAddress(page: u32) u64 {
    return mi_gfx.pagePhysicalAddress(
        framebuffer.fb_phys_addr,
        page,
        framebuffer.db_var_info.yres,
        framebuffer.fb_line_length,
    );
}

fn miGfxDestinationRect(x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) struct { x: u32, y: u32 } {
    return .{
        .x = device.config.screen_width -| x_offset -| safe_w,
        .y = device.config.screen_height -| y_offset -| safe_h,
    };
}

fn miGfxDestinationGeometryCompatible() bool {
    return framebuffer.fb_line_length == device.config.screen_width * device.config.bytes_per_pixel and
        framebuffer.db_var_info.yres == device.config.screen_height;
}

fn miGfxShutdownDestinationReady() bool {
    return miGfxDestinationGeometryCompatible();
}

fn miGfxPresentReady() bool {
    return framebuffer.mmap_ptr != null and framebuffer.db_enabled and
        framebuffer.active_pages >= 2 and framebuffer.fb_phys_addr != 0 and
        miGfxDestinationGeometryCompatible();
}

fn copyDisplayedMappedPageToAnimSource() bool {
    return copyMappedPageToTightBuffer(framebuffer.db_page, framebuffer.anim_source[0..]);
}

fn miGfxLeaseStillActive() bool {
    return mi_gfx_active.load(.acquire);
}

fn claimMiGfxScreenshotAtPlanBoundary() bool {
    return dev_screenshot.claim();
}

fn restoreMiGfxScreenshotClaim(job: *fb_mod.BlitJob) void {
    if (!job.gfx_callback_capture_screenshot) return;
    dev_screenshot.restoreClaim();
    job.gfx_callback_capture_screenshot = false;
}

fn copyStagedArgbFrameToFallbackPage(page: u32, source: []const u8, source_stride_bytes: usize) bool {
    if (page >= NUM_PAGES) return false;
    if (device.config.bytes_per_pixel != @sizeOf(u32)) return false;
    const destination_stride_bytes = @as(usize, device.config.screen_width) * device.config.bytes_per_pixel;
    return copyStagedArgbFrameToTightPage(
        framebuffer.pixel_bufs[page][0..],
        destination_stride_bytes,
        source,
        source_stride_bytes,
        device.config.screen_width,
        device.config.screen_height,
    );
}

fn presentMiGfxFailureFallback(job: *fb_mod.BlitJob, source: []const u8, source_stride_bytes: usize) bool {
    const page = job.gfx_callback_page;
    const capture_screenshot = job.gfx_callback_capture_screenshot;
    disableMiGfx();
    if (!copyStagedArgbFrameToFallbackPage(page, source, source_stride_bytes)) {
        argonrun_log.err("video: could not copy the staged MI_GFX frame for software fallback");
        restoreMiGfxScreenshotClaim(job);
        return false;
    }
    presentSoftwareBuffer(page);
    if (capture_screenshot) {
        restoreMiGfxScreenshotClaim(job);
        capturePendingSoftwareFrame(page);
    }
    return true;
}

fn handleMiGfxPresentFailure(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    const staging_stride_bytes = mi_gfx.stagingArgb8888StrideBytes(device.config.screen_width) orelse {
        disableMiGfx();
        restoreMiGfxScreenshotClaim(job);
        argonrun_log.err("video: MI_GFX staging stride unavailable for software fallback");
        return;
    };
    const staging = mi_gfx.stagingPtr() orelse {
        disableMiGfx();
        restoreMiGfxScreenshotClaim(job);
        argonrun_log.err("video: MI_GFX staging buffer unavailable for software fallback");
        return;
    };
    const source = @as([*]const u8, @ptrCast(staging))[0..mi_gfx.stagingAllocationBytes()];
    _ = presentMiGfxFailureFallback(job, source, staging_stride_bytes);
}

fn prepareMiGfxEffectSource(input: MiGfxFrameInput) ?mi_gfx.PlanSource {
    const col_lut_rev = if (input.col_lut_rev.len != 0) input.col_lut_rev else scale_state.col_lut_rev[0..];
    const row_lut = if (input.row_lut.len != 0) input.row_lut else scale_state.row_lut[0..];
    switch (video_state.effect.active) {
        .off => return null,
        .scanlines => switch (input.format) {
            libretro.RETRO_PIXEL_FORMAT_XRGB8888 => {
                var mask_rows: [device.config.screen_height]u32 = undefined;
                var source_row: u32 = 0;
                while (source_row < input.frame.height) : (source_row += 1) mask_rows[source_row] = source_row;
                if (!mi_gfx.prepareScanlineMask(mask_rows[0..@as(usize, input.frame.height)])) return null;
                const mask_bytes = std.math.mul(u32, input.frame.height, mi_gfx.scanlineMaskStrideBytes() orelse return null) catch return null;
                return mi_gfx.scanlineMaskSource(input.frame.height, mask_bytes);
            },
            libretro.RETRO_PIXEL_FORMAT_RGB565 => {
                var bounded_rows: [device.config.screen_height]u32 = undefined;
                var row: u32 = 0;
                while (row < input.safe_h) : (row += 1) {
                    bounded_rows[row] = @min(row_lut[row], input.frame.height - 1);
                }
                var mask_rows: [device.config.screen_height]u32 = undefined;
                fillMiGfxScanlineRows(mask_rows[0..], device.config.screen_height, input.y_offset, input.safe_h, bounded_rows[0..input.safe_h]);
                if (!mi_gfx.prepareScanlineMask(mask_rows[0..device.config.screen_height])) return null;
                const mask_bytes = std.math.mul(u32, device.config.screen_height, mi_gfx.scanlineMaskStrideBytes() orelse return null) catch return null;
                return mi_gfx.scanlineMaskSource(device.config.screen_height, mask_bytes);
            },
            else => return null,
        },
        .lcd => {
            var bounded_cols: [device.config.screen_width]u32 = undefined;
            var bounded_rows: [device.config.screen_height]u32 = undefined;
            var col: u32 = 0;
            while (col < input.safe_w) : (col += 1) {
                bounded_cols[col] = @min(col_lut_rev[col], input.frame.width - 1);
            }
            var row: u32 = 0;
            while (row < input.safe_h) : (row += 1) {
                bounded_rows[row] = @min(row_lut[row], input.frame.height - 1);
            }
            const destination = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565)
                miGfxRgb565LcdMaskRequest(input.x_offset, input.y_offset, input.safe_w, input.safe_h)
            else
                MiGfxLcdMaskRequest{
                    .dst_x = miGfxDestinationRect(input.x_offset, input.y_offset, input.safe_w, input.safe_h).x,
                    .dst_y = miGfxDestinationRect(input.x_offset, input.y_offset, input.safe_w, input.safe_h).y,
                    .dst_w = input.safe_w,
                    .dst_h = input.safe_h,
                };
            const rotation: @TypeOf(@as(mi_gfx.PrimaryOperation, undefined).rotation) = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565) .none else .rotate_180;
            if (!mi_gfx.prepareLcdMask(
                destination.dst_x,
                destination.dst_y,
                destination.dst_w,
                destination.dst_h,
                bounded_cols[0..destination.dst_w],
                bounded_rows[0..destination.dst_h],
                input.frame.width,
                input.frame.height,
                input.draw_w,
                input.draw_h,
                rotation,
            )) return null;
            const mask_stride_bytes = mi_gfx.lcdMaskStrideBytes() orelse return null;
            const source_width = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565) device.config.screen_width else destination.dst_w;
            const source_height = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565) device.config.screen_height else input.safe_h;
            const mask_bytes = std.math.mul(u32, source_height, mask_stride_bytes) catch return null;
            return mi_gfx.lcdMaskSource(source_width, source_height, mask_bytes);
        },
    }
}

fn releaseMiGfxFramePlan(context: *anyopaque) callconv(.c) void {
    mi_gfx.releaseFrameLease(context);
}

fn releaseMiGfxFramePlanJob(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    restoreMiGfxScreenshotClaim(job);
}

fn tryBuildMiGfxFramePlan(input: MiGfxFrameInput) ?*mi_gfx.FrameLease {
    const overlay_active = miGfxOverlayHasSpans();
    const osd_plan_state = activeMiGfxOsdState();
    const osd_tile = miGfxVisibleOsdTile(osd_plan_state);
    const badge_active = ff.ff_active;
    const clear_source = mi_gfx.clearSource();
    if (osd_plan_state == .unavailable) return null;

    if (!miGfxFrameEligible(.{
        .hardware_available = mi_gfx_active.load(.acquire),
        .present_ready = miGfxPresentReady(),
        .scale_ready = scale_state.scale_ready,
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .safe_w = input.safe_w,
        .safe_h = input.safe_h,
        .clear_source_available = if (clear_source) |source| mi_gfx.isValidPlanSource(source) else false,
        .overlay_layer_available = mi_gfx.layerBytes(.overlay) != null,
        .osd_layer_available = mi_gfx.layerBytes(.osd) != null,
        .badge_layer_available = mi_gfx.layerBytes(.badge) != null,
        .source_width = input.frame.width,
        .source_height = input.frame.height,
        .overlay_active = overlay_active,
        .effect_active = video_state.effect.active != .off,
        .lcd_effect_active = video_state.effect.active == .lcd,
        .scanline_mask_available = mi_gfx.scanlineMaskAvailable(),
        .lcd_mask_available = mi_gfx.lcdMaskAvailable(),
        .osd_active = miGfxOsdLayerRequired(osd_plan_state),
        .fast_forward_active = badge_active,
    })) return null;

    const lease = mi_gfx.acquireFrameLease() orelse return null;
    var keep_lease = true;
    defer if (keep_lease) mi_gfx.releaseFrameLease(@ptrCast(lease));
    if (!miGfxLeaseStillActive()) return null;

    const staging_stride_bytes = mi_gfx.stagingArgb8888StrideBytes(device.config.screen_width) orelse return null;
    const staging = mi_gfx.stagingPtr() orelse return null;
    const staging_pixels = @as([*]u32, @ptrCast(@alignCast(staging)))[0 .. mi_gfx.stagingAllocationBytes() / @sizeOf(u32)];
    const staging_used_bytes = std.math.mul(u32, device.config.screen_height, staging_stride_bytes) catch return null;
    const core_source = mi_gfx.stagingSource(.argb8888, device.config.screen_width, device.config.screen_height, staging_stride_bytes, staging_used_bytes) orelse return null;
    const effect_source = prepareMiGfxEffectSource(input);
    if (video_state.effect.active != .off and effect_source == null) return null;

    if (overlay_active and !prepareMiGfxOverlayLayer()) return null;
    if (osd_tile) |tile| if (!prepareMiGfxTileLayer(tile.pixels, tile.width, tile.height)) return null;
    if (badge_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        if (!osd.ff_badge_tile_ready or !prepareMiGfxBadgeLayer()) return null;
    }

    const resources = MiGfxPlanResources{
        .clear_source = clear_source,
        .core_source = core_source,
        .effect_source = effect_source,
        .overlay_source = if (overlay_active) mi_gfx.layerSource(.overlay, device.config.screen_width, device.config.screen_height, mi_gfx.overlayLayerUsedBytes()) else null,
        .osd_source = if (osd_tile) |tile| blk: {
            const stride_bytes = mi_gfx.layerStrideBytes(.osd) orelse break :blk null;
            const used_bytes = std.math.mul(u32, tile.height, stride_bytes) catch break :blk null;
            break :blk mi_gfx.layerSource(.osd, tile.width, tile.height, used_bytes);
        } else null,
        .badge_source = if (badge_active) blk: {
            const stride_bytes = mi_gfx.layerStrideBytes(.badge) orelse break :blk null;
            const used_bytes = std.math.mul(u32, osd.BADGE_H, stride_bytes) catch break :blk null;
            break :blk mi_gfx.layerSource(.badge, osd.FF_BADGE_W, osd.BADGE_H, used_bytes);
        } else null,
        .effect = video_state.effect.active,
        .overlay_active = overlay_active,
        .osd_tile = osd_tile,
        .badge_active = badge_active,
    };

    if (!miGfxLeaseStillActive()) return null;
    if (!buildMiGfxPlanThenStageCore(lease, input, resources, staging_pixels, stageNeonCoreFrame)) return null;
    keep_lease = false;
    return lease;
}

fn tryBuildSettingsMiGfxFramePlan(back: u32, col_lut_rev: []const u32, row_lut: []const u32) ?*mi_gfx.FrameLease {
    if (back >= NUM_PAGES or osd_state.raw_snapshot_state != .ready or
        osd_state.raw_core_w == 0 or osd_state.raw_core_h == 0 or osd_state.raw_core_pitch == 0 or
        !scale_state.scale_ready)
    {
        return null;
    }

    const frame = SoftwareFrame{
        .bytes = @ptrCast(@alignCast(&osd_state.raw_core_buf)),
        .width = osd_state.raw_core_w,
        .height = osd_state.raw_core_h,
        .pitch = osd_state.raw_core_pitch,
        .bytes_per_pixel = if (osd_state.raw_core_format == .rgb565) 2 else 4,
        .format = osd_state.raw_core_format,
    };
    if (!validateSoftwareFrameSpan(frame, osd_state.raw_core_buf.len)) return null;

    const draw_w = scale_state.scale_draw_w;
    const draw_h = scale_state.scale_draw_h;
    const x_offset = scale_state.scale_x_off;
    const y_offset = scale_state.scale_y_off;
    const safe_w = @min(draw_w, @as(u32, device.config.screen_width) -| x_offset);
    const safe_h = @min(draw_h, @as(u32, device.config.screen_height) -| y_offset);
    return tryBuildMiGfxFramePlan(.{
        .frame = frame,
        .back = back,
        .format = switch (osd_state.raw_core_format) {
            .xrgb8888 => libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .rgb565 => libretro.RETRO_PIXEL_FORMAT_RGB565,
        },
        .x_offset = x_offset,
        .y_offset = y_offset,
        .draw_w = draw_w,
        .draw_h = draw_h,
        .safe_w = safe_w,
        .safe_h = safe_h,
        .col_lut_rev = col_lut_rev,
        .row_lut = row_lut,
    });
}

fn queueMiGfxFramePlan(lease: *mi_gfx.FrameLease, back: u32, screenshot_pending: bool) void {
    const capture_screenshot = screenshot_pending and claimMiGfxScreenshotAtPlanBoundary();
    framebuffer.blit_thread.submit(back, .{
        .ptr = &framebuffer.pixel_bufs[back],
        .len = buf_size,
        .gfx_submit_plan = mi_gfx.submitFramePlan,
        .gfx_dst_padd = miGfxPageAddress(back),
        .gfx_context = @ptrCast(lease),
        .gfx_on_error_job = handleMiGfxPresentFailure,
        .gfx_on_complete_ctx = releaseMiGfxFramePlan,
        .gfx_on_complete_job = releaseMiGfxFramePlanJob,
        .gfx_on_fence_job = if (capture_screenshot) capturePendingMiGfxFrame else null,
        .gfx_callback_page = back,
        .gfx_callback_capture_screenshot = capture_screenshot,
    });
}

test "copyRawCoreFrame packs active rows without source padding" {
    const source = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0xee, 0xef,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0xfe, 0xff,
    };
    var destination = [_]u8{0xa5} ** 20;
    const expected = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18,
        0xa5, 0xa5, 0xa5, 0xa5,
    };

    copyRawCoreFrame(destination[0..], source[0..], 10, 2, 2, 4);

    try std.testing.expectEqualSlices(u8, &expected, &destination);
}

test "copyRawCoreFrame leaves the destination unchanged for empty dimensions" {
    const source = [_]u8{ 0x01, 0x02, 0x03, 0x04 };
    const expected = [_]u8{0xa5} ** 8;
    var destination = expected;

    copyRawCoreFrame(destination[0..], source[0..], 4, 0, 1, 4);
    copyRawCoreFrame(destination[0..], source[0..], 4, 1, 0, 4);

    try std.testing.expectEqualSlices(u8, &expected, &destination);
}

test "ordinary software frames do not populate the raw snapshot" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source = [_]u32{ 0x00112233, 0x00445566 };

    videoRefreshCallback(&source, 2, 1, 8);

    try std.testing.expectEqual(video_state.RawSnapshotState.empty, osd_state.raw_snapshot_state);
    try std.testing.expectEqual(@as(u32, 0), osd_state.raw_core_w);
    try std.testing.expectEqual(@as(u64, 0), rawCaptureStats().count);
}

test "save-state frame tracking keeps the latest RGB565 callback" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const first = [_]u8{ 0x34, 0x12 };
    const latest = [_]u8{ 0x78, 0x56 };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(&first, 1, 1, first.len);
    videoRefreshCallback(&latest, 1, 1, latest.len);
    videoRefreshCallback(null, 1, 1, latest.len);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqual(core_frame.PixelFormat.rgb565, retained.format);
    try std.testing.expectEqual(@as(u32, 1), retained.width);
    try std.testing.expectEqual(@as(u32, 1), retained.height);
    try std.testing.expectEqualSlices(u8, &latest, retained.pixels);
}

test "save-state frame tracking packs unmodified XRGB rows" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const padded_source = [_]u8{
        0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00, 0xee, 0xee, 0xee, 0xee,
        0x99, 0x88, 0x77, 0x00, 0xcc, 0xbb, 0xaa, 0x00, 0xff, 0xff, 0xff, 0xff,
    };
    const expected = [_]u8{
        0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00,
        0x99, 0x88, 0x77, 0x00, 0xcc, 0xbb, 0xaa, 0x00,
    };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(&padded_source, 2, 2, 12);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqual(core_frame.PixelFormat.xrgb8888, retained.format);
    try std.testing.expectEqual(@as(u32, 2), retained.width);
    try std.testing.expectEqual(@as(u32, 2), retained.height);
    try std.testing.expectEqualSlices(u8, &expected, retained.pixels);
}

test "save-state frame request preserves a cached frame on a duplicate callback" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const latest = [_]u8{ 0x78, 0x56 };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(&latest, 1, 1, latest.len);
    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(null, 1, 1, latest.len);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqualSlices(u8, &latest, retained.pixels);
}

test "save-state frame request survives a duplicate callback before first capture" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const first = [_]u8{ 0x34, 0x12 };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(null, 1, 1, first.len);
    videoRefreshCallback(&first, 1, 1, first.len);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqualSlices(u8, &first, retained.pixels);
}

test "launcher preview composes a native frame with temporary settings" {
    const old_scale = scale_state.*;
    const old_effect = video_state.effect.active;
    const old_overlay_spans = framebuffer.overlay_spans;
    const old_overlay_pixels = framebuffer.overlay_pixels;
    defer {
        scale_state.* = old_scale;
        video_state.effect.active = old_effect;
        framebuffer.overlay_spans = old_overlay_spans;
        framebuffer.overlay_pixels = old_overlay_pixels;
    }

    scale_state.* = .{};
    @memset(scale_state.col_lut[0..], 17);
    @memset(scale_state.row_lut[0..], 19);
    @memset(scale_state.col_lut_rev[0..], 23);
    scale_state.base_w = 7;
    scale_state.base_h = 9;
    scale_state.scale_draw_w = 11;
    scale_state.scale_draw_h = 13;
    scale_state.last_src_w = 15;
    scale_state.last_src_h = 17;
    const expected_scale = scale_state.*;

    var spans = [_]OverlaySpan{.{
        .dst_offset = device.config.screen_width * device.config.screen_height - 1,
        .len = 1,
        .pixels_offset = 0,
    }};
    var overlay_pixels = [_]u32{0xffff0000};
    framebuffer.overlay_spans = spans[0..];
    framebuffer.overlay_pixels = overlay_pixels[0..];
    video_state.effect.active = .lcd;

    const frame_pixels = [_]u8{ 0x56, 0x34, 0x12, 0, 0x56, 0x34, 0x12, 0 };
    const frame = core_frame.FrameView{
        .width = 1,
        .height = 2,
        .format = .xrgb8888,
        .pixels = &frame_pixels,
    };
    const pixel_count = device.config.screen_width * device.config.screen_height;
    const destination = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(destination);
    @memset(destination, 0);

    try std.testing.expect(renderCorePreviewWithSettings(
        std.testing.allocator,
        destination,
        .{ .x = 0, .y = 0, .width = device.config.screen_width, .height = device.config.screen_height },
        frame,
        .{ .scale_mode = .stretch, .display_effect = .scanlines },
    ));

    try std.testing.expectEqual(@as(u32, 0xff123456), destination[0]);
    try std.testing.expectEqual(@as(u32, 0xff0d2740), destination[@as(usize, device.config.screen_width) * (device.config.screen_height / 2)]);
    try std.testing.expectEqual(@as(u32, 0xff0d2740), destination[pixel_count - 1]);
    try std.testing.expectEqual(expected_scale, scale_state.*);
    try std.testing.expectEqual(display_effect.DisplayEffect.lcd, video_state.effect.active);
    try std.testing.expectEqual(spans[0..].ptr, framebuffer.overlay_spans.?.ptr);
    try std.testing.expectEqual(overlay_pixels[0..].ptr, framebuffer.overlay_pixels.?.ptr);
}

test "development screenshot requests force one software composition" {
    resetState();
    defer resetState();
    defer dev_screenshot.complete();
    framebuffer.g_io = std.testing.io;
    framebuffer.fb_fd = -1;
    skip_frame = true;
    ff_suppress_present = true;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    dev_screenshot.request();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expect(dev_screenshot.pending());
}

test "MI_GFX hardware screenshot completes when the mapped page is unavailable" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    defer framebuffer.mmap_ptr = old_mmap_ptr;
    defer dev_screenshot.complete();

    framebuffer.mmap_ptr = null;
    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());

    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = buf_size,
        .gfx_callback_page = 0,
        .gfx_callback_capture_screenshot = true,
    };
    capturePendingMiGfxFrame(@ptrCast(&job));

    try std.testing.expect(!dev_screenshot.pending());
}

test "hardware screenshot uses the mapped framebuffer page" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    defer {
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
    }

    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = row_bytes + 8;
    const page_stride = line_length * device.config.screen_height;
    const mapped = try std.testing.allocator.alloc(u8, page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    @memset(mapped, 0xee);
    const page_offset = page_stride;
    const last_row_offset = page_offset + (device.config.screen_height - 1) * line_length;
    mapped[page_offset + 0] = 0x01;
    mapped[page_offset + 1] = 0x02;
    mapped[page_offset + 2] = 0x03;
    mapped[page_offset + 3] = 0xff;
    @memset(mapped[page_offset + row_bytes .. page_offset + line_length], 0xdd);
    mapped[last_row_offset + 0] = 0x04;
    mapped[last_row_offset + 1] = 0x05;
    mapped[last_row_offset + 2] = 0x06;
    mapped[last_row_offset + 3] = 0xff;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;
    framebuffer.fb_line_length = @intCast(line_length);

    const surface = hardwareCaptureSurface(1) orelse return error.SkipZigTest;
    switch (surface) {
        .image_surface_argb => |image| {
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_width)), image.width);
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_height)), image.height);
            try std.testing.expectEqual(@as(u8, 0x01), image.buf[0].b);
            try std.testing.expectEqual(@as(u8, 0x02), image.buf[0].g);
            try std.testing.expectEqual(@as(u8, 0x03), image.buf[0].r);
            try std.testing.expectEqual(@as(u8, 0xff), image.buf[0].a);
            const last_row_pixel = (device.config.screen_height - 1) * device.config.screen_width;
            try std.testing.expectEqual(@as(u8, 0x04), image.buf[last_row_pixel].b);
            try std.testing.expectEqual(@as(u8, 0x05), image.buf[last_row_pixel].g);
            try std.testing.expectEqual(@as(u8, 0x06), image.buf[last_row_pixel].r);
            try std.testing.expectEqual(@as(u8, 0xff), image.buf[last_row_pixel].a);
            try std.testing.expectEqual(@as(u8, 0x04), framebuffer.anim_source[(device.config.screen_height - 1) * row_bytes]);
        },
        else => return error.SkipZigTest,
    }
}

test "hardware screenshot rejects a mapped page shorter than one framebuffer page" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    defer {
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
    }

    const page_stride = buf_size - 1;
    const mapped = try std.testing.allocator.alloc(u8, page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;

    try std.testing.expect(hardwareCaptureSurface(0) == null);
}

test "one request captures one packed XRGB frame" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const first = [_]u8{
        1, 2, 3, 0, 4,  5,  6,  0, 99, 99, 99, 99,
        7, 8, 9, 0, 10, 11, 12, 0, 88, 88, 88, 88,
    };
    const later = [_]u8{0xaa} ** first.len;

    requestRawSnapshot();
    videoRefreshCallback(&first, 2, 2, 12);
    videoRefreshCallback(&later, 2, 2, 12);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expectEqual(@as(usize, 8), osd_state.raw_core_pitch);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 0, 4, 5, 6, 0, 7, 8, 9, 0, 10, 11, 12, 0 }, osd_state.raw_core_buf[0..16]);
    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
}

test "benchmark hash mixes XRGB dimensions and active rows without padding" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source = [_]u8{
        1, 2, 3, 0, 4,  5,  6,  0, 0xee, 0xee, 0xee, 0xee,
        7, 8, 9, 0, 10, 11, 12, 0, 0xdd, 0xdd, 0xdd, 0xdd,
    };

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 2, 2, 12);

    try std.testing.expectEqual(@as(?u64, 0x731eea4cda782e4b), benchmarkFrameHashes()[0]);
}

test "benchmark hash mixes RGB565 dimensions and active rows without padding" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const source = [_]u8{
        1, 2, 3, 4, 0xee, 0xee,
        5, 6, 7, 8, 0xdd, 0xdd,
    };

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 2, 2, 6);

    try std.testing.expectEqual(@as(?u64, 0x1387a3010464ba39), benchmarkFrameHashes()[0]);
}

test "benchmark hash request is one-shot and ignores invalid slots and frames" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00010203;

    videoRefreshCallback(&source, 1, 1, 4);
    try std.testing.expectEqual(@as([3]?u64, .{ null, null, null }), benchmarkFrameHashes());
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());

    requestBenchmarkFrameHash(3);
    videoRefreshCallback(&source, 1, 1, 4);
    try std.testing.expectEqual(@as([3]?u64, .{ null, null, null }), benchmarkFrameHashes());
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(null, 1, 1, 4);
    try std.testing.expectEqual(@as(?u64, null), benchmarkFrameHashes()[0]);
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());
}

test "benchmark hash and raw snapshot share one callback" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source = [_]u8{ 1, 2, 3, 0 };

    requestRawSnapshot();
    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expect(benchmarkFrameHashes()[0] != null);
}

test "benchmark hash cost is consumed once" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00010203;

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 1, 1, 4);
    _ = takeBenchmarkHashCostNs();
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());
}

test "resetBenchmarkFrameHashes clears values and pending work" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00010203;

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 1, 1, 4);
    resetBenchmarkFrameHashes();

    try std.testing.expectEqual(@as([3]?u64, .{ null, null, null }), benchmarkFrameHashes());
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());
}

test "one request captures packed RGB565 rows" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const source = [_]u8{ 1, 2, 3, 4, 99, 99, 5, 6, 7, 8, 88, 88 };

    requestRawSnapshot();
    videoRefreshCallback(&source, 2, 2, 6);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expectEqual(video_state.RawCoreFormat.rgb565, osd_state.raw_core_format);
    try std.testing.expectEqual(@as(usize, 4), osd_state.raw_core_pitch);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6, 7, 8 }, osd_state.raw_core_buf[0..8]);
}

test "raw snapshot validation rejects malformed callback frames" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    const pixel: u32 = 0;
    const cases = .{
        .{ "null data", @as(?*const anyopaque, null), @as(c_uint, 1), @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "hardware sentinel", @as(?*const anyopaque, @ptrFromInt(std.math.maxInt(usize))), @as(c_uint, 1), @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "zero width", @as(?*const anyopaque, &pixel), @as(c_uint, 0), @as(c_uint, 1), @as(usize, 0), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "zero height", @as(?*const anyopaque, &pixel), @as(c_uint, 1), @as(c_uint, 0), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "unsupported format", @as(?*const anyopaque, &pixel), @as(c_uint, 1), @as(c_uint, 1), @as(usize, 4), @as(u32, 0xdead) },
        .{ "short pitch", @as(?*const anyopaque, &pixel), @as(c_uint, 2), @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "checked multiplication overflow", @as(?*const anyopaque, &pixel), @as(c_uint, 1), @as(c_uint, 2), std.math.maxInt(usize), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "oversized dimensions", @as(?*const anyopaque, &pixel), device.config.screen_width * 4 + 1, @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
    };
    inline for (cases) |case| {
        libretro.env_state.pixel_format = case[5];
        requestRawSnapshot();
        videoRefreshCallback(case[1], case[2], case[3], case[4]);
        try std.testing.expectEqual(video_state.RawSnapshotState.empty, osd_state.raw_snapshot_state);
        try std.testing.expectEqual(@as(u64, 0), rawCaptureStats().count);
    }
}

test "software frame validation rejects an overflowing presentation span" {
    const pixel: u32 = 0;
    const oversized_pitch = std.math.maxInt(usize) / 2 + 1;

    try std.testing.expect(validateSoftwareFrame(
        &pixel,
        1,
        2,
        oversized_pitch,
        libretro.RETRO_PIXEL_FORMAT_XRGB8888,
    ) == null);
}

test "RGB565 presentation skips a stride that cannot fit the scaler ABI" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const pixel: u16 = 0;
    const oversized_stride = @as(usize, std.math.maxInt(u32)) + 1;

    videoRefreshCallback(&pixel, 1, 1, oversized_stride * 2);
}

test "raw snapshot capture still runs when presentation is suppressed" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    framebuffer.fb_fd = -1;
    skip_frame = true;
    ff_suppress_present = true;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    requestRawSnapshot();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
}

test "two requests before a callback produce one raw copy" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    requestRawSnapshot();
    requestRawSnapshot();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
}

test "clearing a raw snapshot allows a later request to capture new bytes" {
    resetState();
    defer resetState();
    test_now_ns = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const first: u32 = 0x00112233;
    const second: u32 = 0x00445566;

    requestRawSnapshot();
    videoRefreshCallback(&first, 1, 1, 4);
    clearRawSnapshot();
    requestRawSnapshot();
    videoRefreshCallback(&second, 1, 1, 4);

    try std.testing.expectEqual(@as(u64, 2), rawCaptureStats().count);
    try std.testing.expectEqualSlices(u8, &.{ 0x66, 0x55, 0x44, 0x00 }, osd_state.raw_core_buf[0..4]);
}

test "raw snapshot stats subtract saturates after counter reset" {
    try std.testing.expectEqual(RawCaptureStats{ .count = 3, .total_ns = 7 }, RawCaptureStats.subtract(.{ .count = 8, .total_ns = 20 }, .{ .count = 5, .total_ns = 13 }));
    try std.testing.expectEqual(RawCaptureStats{ .count = 0, .total_ns = 0 }, RawCaptureStats.subtract(.{ .count = 1, .total_ns = 2 }, .{ .count = 5, .total_ns = 9 }));
}

test "raw snapshot rejects a packed result larger than its destination" {
    resetState();
    defer resetState();
    const pixel: u8 = 0;
    requestRawSnapshot();
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&pixel),
        .width = 1,
        .height = 1,
        .pitch = 1,
        .bytes_per_pixel = video_state.BUF_SIZE + 1,
        .format = .xrgb8888,
    };

    try std.testing.expect(!captureRawCoreFrame(frame));
    try std.testing.expectEqual(video_state.RawSnapshotState.empty, osd_state.raw_snapshot_state);
}

test "raw capture window reset preserves lifetime statistics" {
    const old_raw_capture_count = raw_capture_count;
    const old_raw_capture_ns_total = raw_capture_ns_total;
    const old_raw_capture_lifetime = raw_capture_lifetime;
    defer {
        raw_capture_count = old_raw_capture_count;
        raw_capture_ns_total = old_raw_capture_ns_total;
        raw_capture_lifetime = old_raw_capture_lifetime;
    }

    raw_capture_count = 4;
    raw_capture_ns_total = 19;
    raw_capture_lifetime = .{ .count = 9, .total_ns = 31 };
    resetRawCaptureWindow();

    try std.testing.expectEqual(@as(u64, 0), raw_capture_count);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_ns_total);
    try std.testing.expectEqual(RawCaptureStats{ .count = 9, .total_ns = 31 }, rawCaptureStats());
}

test "requested capture timing records one positive copy interval" {
    resetState();
    defer resetState();
    const old_test_now_ns = test_now_ns;
    const old_test_now_ns_sequence = test_now_ns_sequence;
    const old_test_now_ns_sequence_index = test_now_ns_sequence_index;
    defer {
        test_now_ns = old_test_now_ns;
        test_now_ns_sequence = old_test_now_ns_sequence;
        test_now_ns_sequence_index = old_test_now_ns_sequence_index;
    }

    const timestamps = [_]u64{ 10, 25 };
    test_now_ns = null;
    test_now_ns_sequence = &timestamps;
    test_now_ns_sequence_index = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    requestRawSnapshot();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
    try std.testing.expectEqual(@as(u64, 15), rawCaptureStats().total_ns);
}

test "MI_GFX eligibility excludes frames needing software composition" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 640,
        .draw_h = 480,
        .safe_w = 640,
        .safe_h = 480,
        .clear_source_available = true,
        .overlay_layer_available = true,
        .osd_layer_available = true,
        .badge_layer_available = true,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(eligible));

    var overlay = eligible;
    overlay.overlay_active = true;
    try std.testing.expect(miGfxFrameEligible(overlay));
    overlay.overlay_layer_available = false;
    try std.testing.expect(!miGfxFrameEligible(overlay));

    var osd_active = eligible;
    osd_active.osd_active = true;
    try std.testing.expect(miGfxFrameEligible(osd_active));
    osd_active.osd_layer_available = false;
    try std.testing.expect(!miGfxFrameEligible(osd_active));

    var fast_forward = eligible;
    fast_forward.fast_forward_active = true;
    try std.testing.expect(miGfxFrameEligible(fast_forward));
    fast_forward.badge_layer_available = false;
    try std.testing.expect(!miGfxFrameEligible(fast_forward));

    var clear_missing = eligible;
    clear_missing.clear_source_available = false;
    try std.testing.expect(!miGfxFrameEligible(clear_missing));

    var scanline_mask_missing = eligible;
    scanline_mask_missing.effect_active = true;
    scanline_mask_missing.scanline_mask_available = false;
    try std.testing.expect(!miGfxFrameEligible(scanline_mask_missing));

    var scanlines_ready = scanline_mask_missing;
    scanlines_ready.scanline_mask_available = true;
    try std.testing.expect(miGfxFrameEligible(scanlines_ready));

    var lcd_mask_missing = eligible;
    lcd_mask_missing.effect_active = true;
    lcd_mask_missing.lcd_effect_active = true;
    lcd_mask_missing.lcd_mask_available = false;
    try std.testing.expect(!miGfxFrameEligible(lcd_mask_missing));

    var lcd_ready = lcd_mask_missing;
    lcd_ready.lcd_mask_available = true;
    try std.testing.expect(miGfxFrameEligible(lcd_ready));

    var invalid_viewport = eligible;
    invalid_viewport.safe_w = invalid_viewport.draw_w + 1;
    try std.testing.expect(!miGfxFrameEligible(invalid_viewport));
}

test "MI_GFX scanline rows follow reversed RGB565 staging" {
    var rows = [_]u32{0} ** 4;
    const row_lut = [_]u32{ 0, 1, 2, 3 };

    fillMiGfxScanlineRows(rows[0..], 4, 0, 4, &row_lut);

    try std.testing.expectEqualSlices(u32, &[_]u32{ 3, 2, 1, 0 }, &rows);
}

test "MI_GFX source dimensions must fit the shared staging surface" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 640,
        .draw_h = 480,
        .safe_w = 640,
        .safe_h = 480,
        .source_width = device.config.screen_width,
        .source_height = device.config.screen_height,
        .clear_source_available = true,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(eligible));

    var tall = eligible;
    tall.source_height = device.config.screen_height + 1;
    try std.testing.expect(!miGfxFrameEligible(tall));

    var wide = eligible;
    wide.source_width = device.config.screen_width + 1;
    try std.testing.expect(!miGfxFrameEligible(wide));
}

test "NEON XRGB staging scales into the reversed MI_GFX viewport" {
    const source = [_]u32{
        0x00112233, 0x00445566,
        0x00778899, 0x00aabbcc,
    };
    const col_lut_rev = [_]u32{ 1, 1, 0 };
    const row_lut = [_]u32{ 0, 1 };
    var destination = [_]u32{0xdeadbeef} ** (5 * 3);

    c_neon.scale_neon_xrgb8888_to_bgra32(
        source[0..].ptr,
        2,
        destination[0..].ptr,
        5,
        3,
        3,
        2,
        col_lut_rev[0..].ptr,
        row_lut[0..].ptr,
        1,
        0,
    );

    try std.testing.expectEqualSlices(u32, &[_]u32{
        0xFF000000, 0xFF000000, 0xFF000000, 0xFF000000, 0xFF000000,
        0xFF000000, 0xFFAABBCC, 0xFFAABBCC, 0xFF778899, 0xFF000000,
        0xFF000000, 0xFF445566, 0xFF445566, 0xFF112233, 0xFF000000,
    }, &destination);
}

test "NEON core staging converts RGB565 with nearest-neighbour geometry" {
    var source: [16]u8 align(@alignOf(u16)) = .{
        0x00, 0xf8, 0x1f, 0x00, 0xe0, 0x07, 0xaa, 0xaa,
        0x1f, 0x00, 0x1f, 0x00, 0xff, 0xff, 0xbb, 0xbb,
    };
    const frame = SoftwareFrame{
        .bytes = &source,
        .width = 3,
        .height = 2,
        .pitch = 8,
        .bytes_per_pixel = 2,
        .format = .rgb565,
    };
    const col_lut_rev = [_]u32{ 99, 2, 99 };
    const row_lut = [_]u32{ 99, 0 };
    const destination_stride = device.config.screen_width + 2;
    var destination = [_]u32{0xff000000} ** (destination_stride * device.config.screen_height);
    const destination_col = destination_stride - 1 - 3;

    try std.testing.expect(stageNeonCoreFrame(destination[0..], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));

    const physical_row0 = device.config.screen_height - 2;
    const physical_row1 = device.config.screen_height - 3;
    try std.testing.expectEqual(@as(u32, 0xffffffff), destination[physical_row0 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xffffffff), destination[physical_row0 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xffffffff), destination[physical_row0 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), destination[physical_row1 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), destination[physical_row1 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), destination[physical_row1 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff000000), destination[0]);
    try std.testing.expectEqual(@as(u32, 0xff000000), destination[5 * destination_stride + destination_stride - 1]);

    var oversized_pitch = frame;
    oversized_pitch.pitch = @as(usize, std.math.maxInt(u32)) + 1;
    try std.testing.expect(!stageNeonCoreFrame(destination[0..], .{
        .frame = oversized_pitch,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
    try std.testing.expect(!stageNeonCoreFrame(destination[0 .. destination.len - 1], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
}

test "NEON core staging converts XRGB8888 with nearest-neighbour geometry" {
    var source: [24]u8 align(@alignOf(u32)) = .{
        0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00, 0xaa, 0xaa, 0xaa, 0xaa,
        0x99, 0x88, 0x77, 0x00, 0xcc, 0xbb, 0xaa, 0x00, 0xbb, 0xbb, 0xbb, 0xbb,
    };
    const frame = SoftwareFrame{
        .bytes = &source,
        .width = 2,
        .height = 2,
        .pitch = 12,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    const col_lut_rev = [_]u32{ 99, 99, 0 };
    const row_lut = [_]u32{ 99, 0 };
    const destination_stride = device.config.screen_width + 2;
    var destination = [_]u32{0xff000000} ** (destination_stride * device.config.screen_height);
    const destination_col = destination_stride - 1 - 3;

    try std.testing.expect(stageNeonCoreFrame(destination[0..], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));

    const physical_row0 = device.config.screen_height - 2;
    const physical_row1 = device.config.screen_height - 3;
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), destination[physical_row0 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), destination[physical_row0 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xff778899), destination[physical_row0 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff445566), destination[physical_row1 * destination_stride + destination_col]);
    try std.testing.expectEqual(@as(u32, 0xff445566), destination[physical_row1 * destination_stride + destination_col + 1]);
    try std.testing.expectEqual(@as(u32, 0xff112233), destination[physical_row1 * destination_stride + destination_col + 2]);
    try std.testing.expectEqual(@as(u32, 0xff000000), destination[0]);

    var oversized_pitch = frame;
    oversized_pitch.pitch = @as(usize, std.math.maxInt(u32)) + 1;
    try std.testing.expect(!stageNeonCoreFrame(destination[0..], .{
        .frame = oversized_pitch,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .destination_stride = destination_stride,
        .draw_w = 3,
        .draw_h = 2,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
}

test "staged ARGB fallback copy respects source and tight page strides" {
    const source_stride = 5 * @sizeOf(u32);
    const destination_stride = 3 * @sizeOf(u32);
    const source = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0xaa, 0xaa, 0xaa, 0xaa, 0xbb, 0xbb, 0xbb, 0xbb, 0xcc, 0xcc, 0xcc, 0xcc,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0xdd, 0xdd, 0xdd, 0xdd, 0xee, 0xee, 0xee, 0xee, 0xff, 0xff, 0xff, 0xff,
    };
    var destination = [_]u8{0xa5} ** (destination_stride * 2);

    try std.testing.expect(copyStagedArgbFrameToTightPage(
        destination[0..],
        destination_stride,
        source[0..],
        source_stride,
        3,
        2,
    ));

    try std.testing.expectEqualSlices(u8, source[0..12], destination[0..12]);
    try std.testing.expectEqualSlices(u8, source[20..32], destination[12..24]);
}

test "NEON core staging rejects draw widths beyond the framebuffer" {
    var source: [4]u8 align(@alignOf(u32)) = .{ 0x33, 0x22, 0x11, 0x00 };
    const frame = SoftwareFrame{
        .bytes = &source,
        .width = 1,
        .height = 1,
        .pitch = 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    var col_lut_rev: [device.config.screen_width + 1]u32 = undefined;
    @memset(&col_lut_rev, 0);
    const row_lut = [_]u32{0};
    const destination_stride = device.config.screen_width + 1;
    var destination = [_]u32{0xff000000} ** (destination_stride * device.config.screen_height);

    try std.testing.expect(!stageNeonCoreFrame(destination[0..], .{
        .frame = frame,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .destination_stride = destination_stride,
        .draw_w = device.config.screen_width + 1,
        .draw_h = 1,
        .x_offset = 0,
        .y_offset = 0,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
}

test "normal fallback renders only the neon core image" {
    const old_active = mi_gfx_active.load(.acquire);
    const old_overlay_spans = framebuffer.overlay_spans;
    const old_overlay_pixels = framebuffer.overlay_pixels;
    const old_active_osd = osd.active_osd;
    const old_effect = video_state.effect.active;
    const old_ff_active = ff.ff_active;
    defer {
        mi_gfx_active.store(old_active, .release);
        framebuffer.overlay_spans = old_overlay_spans;
        framebuffer.overlay_pixels = old_overlay_pixels;
        osd.active_osd = old_active_osd;
        video_state.effect.active = old_effect;
        ff.ff_active = old_ff_active;
    }

    mi_gfx_active.store(false, .release);
    const overlay_spans = [_]OverlaySpan{.{ .dst_offset = 0, .len = 1 }};
    const overlay_pixels = [_]u32{0xffaabbcc};
    framebuffer.overlay_spans = @constCast(&overlay_spans);
    framebuffer.overlay_pixels = @constCast(&overlay_pixels);
    osd.active_osd = .settings;
    video_state.effect.active = .scanlines;
    ff.ff_active = true;

    const source = [_]u32{
        0x00112233,
        0x00445566,
        0x00778899,
        0x00aabbcc,
    };
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source),
        .width = 2,
        .height = 2,
        .pitch = 2 * @sizeOf(u32),
        .bytes_per_pixel = @sizeOf(u32),
        .format = .xrgb8888,
    };
    const col_lut_rev = [_]u32{ 1, 0 };
    const row_lut = [_]u32{ 0, 1 };

    try std.testing.expect(renderNeonBaseFrame(0, frame, .{
        .x_offset = 1,
        .y_offset = 1,
        .draw_w = 2,
        .draw_h = 2,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));

    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    const top_left = (@as(usize, device.config.screen_height) - 2) * device.config.screen_width + (device.config.screen_width - 3);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xff445566), pixels[top_left]);
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[top_left + 1]);
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), pixels[top_left - device.config.screen_width]);
    try std.testing.expectEqual(@as(u32, 0xff778899), pixels[top_left - device.config.screen_width + 1]);
}

test "settings fallback renders the retained core without card layers" {
    const old_active = mi_gfx_active.load(.acquire);
    const old_scale = scale_state.*;
    const old_snapshot_state = osd_state.raw_snapshot_state;
    const old_raw_core_w = osd_state.raw_core_w;
    const old_raw_core_h = osd_state.raw_core_h;
    const old_raw_core_format = osd_state.raw_core_format;
    const old_raw_core_pitch = osd_state.raw_core_pitch;
    const old_active_osd = osd.active_osd;
    const old_anim_state = osd.anim_state;
    const old_anim_t = osd.anim_t;
    const old_settings_tile_ready = osd.settings_card_tile_ready;
    const old_settings_tile = osd.settings_card_tile;
    const old_ff_active = ff.ff_active;
    const old_ff_tile_ready = osd.ff_badge_tile_ready;
    const old_ff_tile = osd.ff_badge_tile;
    const old_ff_last_glyph = osd.ff_badge_last_glyph;
    const old_db_enabled = framebuffer.db_enabled;
    defer {
        mi_gfx_active.store(old_active, .release);
        scale_state.* = old_scale;
        osd_state.raw_snapshot_state = old_snapshot_state;
        osd_state.raw_core_w = old_raw_core_w;
        osd_state.raw_core_h = old_raw_core_h;
        osd_state.raw_core_format = old_raw_core_format;
        osd_state.raw_core_pitch = old_raw_core_pitch;
        osd.active_osd = old_active_osd;
        osd.anim_state = old_anim_state;
        osd.anim_t = old_anim_t;
        osd.settings_card_tile_ready = old_settings_tile_ready;
        osd.settings_card_tile = old_settings_tile;
        ff.ff_active = old_ff_active;
        osd.ff_badge_tile_ready = old_ff_tile_ready;
        osd.ff_badge_tile = old_ff_tile;
        osd.ff_badge_last_glyph = old_ff_last_glyph;
        framebuffer.db_enabled = old_db_enabled;
    }

    mi_gfx_active.store(false, .release);
    framebuffer.db_enabled = false;
    scale_state.scale_ready = true;
    scale_state.scale_draw_w = 1;
    scale_state.scale_draw_h = 1;
    scale_state.scale_x_off = 1;
    scale_state.scale_y_off = 1;
    scale_state.col_lut_rev[0] = 0;
    scale_state.row_lut[0] = 0;
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_w = 1;
    osd_state.raw_core_h = 1;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = @sizeOf(u32);
    const source_pixel: u32 = 0x00112233;
    @memcpy(osd_state.raw_core_buf[0..@sizeOf(u32)], std.mem.asBytes(&source_pixel));
    osd.active_osd = .settings;
    osd.anim_state = .held_visible;
    osd.anim_t = 1.0;
    @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0xff });
    osd.settings_card_tile_ready = true;
    ff.ff_active = true;
    @memset(&osd.ff_badge_tile, z2d.pixel.ARGB{ .b = 0x44, .g = 0x55, .r = 0x66, .a = 0xff });
    osd.ff_badge_tile_ready = true;
    osd.ff_badge_last_glyph = ff.ffBadgeGlyph(ff.ff_mode);

    compositeAndSubmitSettingsFrame();

    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    const core_index = (@as(usize, device.config.screen_height) - 2) * device.config.screen_width + (device.config.screen_width - 2);
    const card_index = (@as(usize, device.config.screen_height) - 1 - osd.SETTINGS_CARD_Y_FINAL) * device.config.screen_width + (device.config.screen_width - 1 - SETTINGS_CARD_X_LOGICAL);
    const badge_index = (@as(usize, device.config.screen_height) - 1 - FF_BADGE_Y) * device.config.screen_width + (device.config.screen_width - 1 - FF_BADGE_X);
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[core_index]);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[card_index]);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[badge_index]);
}

test "MI_GFX eligibility no longer depends on source format flags" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 746,
        .draw_h = 560,
        .safe_w = 746,
        .safe_h = 560,
        .clear_source_available = true,
        .overlay_layer_available = true,
        .osd_layer_available = true,
        .badge_layer_available = true,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(eligible));
}

test "MI_GFX tile-layer copy preserves alpha and padded rows" {
    const tile = [_]z2d.pixel.ARGB{
        .{ .b = 0x11, .g = 0x22, .r = 0x33, .a = 0x7f },
        .{ .b = 0x44, .g = 0x55, .r = 0x66, .a = 0xee },
        .{ .b = 0x77, .g = 0x88, .r = 0x99, .a = 0x01 },
        .{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0xff },
    };
    var layer = [_]u8{0xaa} ** (16 * 2);

    try std.testing.expect(copyMiGfxTileLayer(layer[0..], 16, tile[0..], 2, 2));
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[0]), layer[0..4]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[1]), layer[4..8]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[2]), layer[16..20]);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&tile[3]), layer[20..24]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 8), layer[8..16]);
}

test "MI_GFX overlay-layer copy clears and packs every span" {
    const spans = [_]OverlaySpan{
        .{ .dst_offset = 1, .len = 2 },
        .{ .dst_offset = 5, .len = 1 },
    };
    const pixels = [_]u32{ 0x7f112233, 0xee445566, 0x0199aabb };
    var layer = [_]u8{0xaa} ** 32;

    try std.testing.expect(copyMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..]));
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 4), layer[0..4]);
    try std.testing.expectEqual(@as(u32, 0x7f112233), std.mem.readInt(u32, layer[4..8], .little));
    try std.testing.expectEqual(@as(u32, 0xee445566), std.mem.readInt(u32, layer[8..12], .little));
    try std.testing.expectEqualSlices(u8, &([_]u8{0} ** 4), layer[12..16]);
    try std.testing.expectEqual(@as(u32, 0x0199aabb), std.mem.readInt(u32, layer[20..24], .little));
}

test "MI_GFX overlay layer is copied only after invalidation" {
    const spans = [_]OverlaySpan{.{ .dst_offset = 0, .len = 1 }};
    const pixels = [_]u32{0xff112233};
    var layer = [_]u8{0} ** 8;
    var ready = false;

    try std.testing.expect(prepareCachedMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expect(ready);
    layer[0] = 0xaa;
    try std.testing.expect(prepareCachedMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expectEqual(@as(u8, 0xaa), layer[0]);

    ready = false;
    try std.testing.expect(prepareCachedMiGfxOverlayLayer(layer[0..], spans[0..], pixels[0..], &ready));
    try std.testing.expectEqual(@as(u32, 0xff112233), std.mem.readInt(u32, layer[0..4], .little));
}

test "MI_GFX frame plan orders clear effects overlay OSD and badge" {
    const source_pixel: u32 = 0;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source_pixel),
        .width = 320,
        .height = 240,
        .pitch = 320 * 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    const logical_x: u32 = 100;
    const logical_y: u32 = 200;
    const tile_w: u32 = 80;
    const tile_h: u32 = 40;
    const tile_pixels = [_]z2d.pixel.ARGB{.{ .b = 1, .g = 2, .r = 3, .a = 0x7f }};
    const tile = MiGfxTile{
        .pixels = tile_pixels[0..],
        .width = tile_w,
        .height = tile_h,
        .logical_x = logical_x,
        .logical_y = logical_y,
    };
    var lease: mi_gfx.FrameLease = .{};

    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = frame,
            .back = 1,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 12,
            .y_offset = 20,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
            .effect_source = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 240, .stride_bytes = 16, .used_bytes = 3840 },
            .overlay_source = .{ .kind = .overlay, .padd = 0, .width = 752, .height = 560, .stride_bytes = 3008, .used_bytes = 1684480 },
            .osd_source = .{ .kind = .osd, .padd = 0, .width = tile_w, .height = tile_h, .stride_bytes = 3008, .used_bytes = 120320 },
            .badge_source = .{ .kind = .badge, .padd = 0, .width = osd.FF_BADGE_W, .height = osd.BADGE_H, .stride_bytes = 320, .used_bytes = 10240 },
            .effect = .scanlines,
            .overlay_active = true,
            .osd_tile = tile,
            .badge_active = true,
        },
    ));

    const plan = &lease.plan;
    try std.testing.expectEqual(mi_gfx.SourceKind.clear, plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(mi_gfx.SourceKind.overlay, plan.ops[3].blend.source.kind);
    try std.testing.expectEqual(@as(u32, 752 - logical_x - tile_w), plan.ops[4].blend.dst_x);
    try std.testing.expectEqual(@as(u32, 560 - logical_y - tile_h), plan.ops[4].blend.dst_y);
    try std.testing.expectEqual(mi_gfx.SourceKind.badge, plan.ops[5].blend.source.kind);
    try std.testing.expectEqual(@as(u8, 6), plan.op_count);
}

var test_mi_gfx_stage_calls: usize = 0;

fn countMiGfxStageCall(destination: []u32, input: NeonCoreInput) bool {
    _ = destination;
    _ = input;
    test_mi_gfx_stage_calls += 1;
    return true;
}

test "MI_GFX plan validates before staging its NEON core" {
    const source_pixel: u32 = 0x00112233;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source_pixel),
        .width = 1,
        .height = 1,
        .pitch = 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    const columns = [_]u32{0};
    const rows = [_]u32{0};
    const input = MiGfxFrameInput{
        .frame = frame,
        .back = 0,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 1,
        .draw_h = 1,
        .safe_w = 1,
        .safe_h = 1,
        .col_lut_rev = &columns,
        .row_lut = &rows,
    };
    const clear_source = mi_gfx.PlanSource{
        .kind = .clear,
        .padd = 0,
        .width = 1,
        .height = 1,
        .stride_bytes = 16,
        .used_bytes = 16,
    };
    const core_source = mi_gfx.PlanSource{
        .kind = .staging,
        .padd = 0,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
        .stride_bytes = device.config.screen_width * 4,
        .used_bytes = device.config.screen_width * device.config.screen_height * 4,
    };
    const resources = MiGfxPlanResources{
        .clear_source = clear_source,
        .core_source = core_source,
    };
    const staging = try std.testing.allocator.alloc(u32, @as(usize, device.config.screen_width) * device.config.screen_height);
    defer std.testing.allocator.free(staging);
    var lease: mi_gfx.FrameLease = .{};
    const old_calls = test_mi_gfx_stage_calls;
    defer test_mi_gfx_stage_calls = old_calls;
    test_mi_gfx_stage_calls = 0;

    try std.testing.expect(buildMiGfxPlanThenStageCore(&lease, input, resources, staging, countMiGfxStageCall));
    try std.testing.expectEqual(@as(usize, 1), test_mi_gfx_stage_calls);

    var rejected_input = input;
    rejected_input.safe_w = 0;
    try std.testing.expect(!buildMiGfxPlanThenStageCore(&lease, rejected_input, resources, staging, countMiGfxStageCall));
    try std.testing.expectEqual(@as(usize, 1), test_mi_gfx_stage_calls);
}

test "rejected MI_GFX plan selects the NEON software fallback" {
    const saved_page = try std.testing.allocator.dupe(u8, framebuffer.pixel_bufs[0][0..]);
    defer {
        @memcpy(framebuffer.pixel_bufs[0][0..], saved_page);
        std.testing.allocator.free(saved_page);
    }

    const source_pixel: u32 = 0x00112233;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source_pixel),
        .width = 1,
        .height = 1,
        .pitch = @sizeOf(u32),
        .bytes_per_pixel = @sizeOf(u32),
        .format = .xrgb8888,
    };
    const columns = [_]u32{0};
    const rows = [_]u32{0};

    const selection = selectMiGfxPlanOrRenderNeonFallback(null, 0, frame, .{
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 1,
        .draw_h = 1,
        .col_lut_rev = &columns,
        .row_lut = &rows,
    });
    switch (selection) {
        .software => {},
        else => return error.ExpectedNeonSoftwareFallback,
    }

    const output = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    try std.testing.expectEqual(@as(u32, 0xff112233), output[(device.config.screen_height - 1) * device.config.screen_width + device.config.screen_width - 1]);
    try std.testing.expectEqual(@as(u32, 0xff000000), output[0]);
}

test "MI_GFX XRGB primary submits a pre-scaled staging frame 1:1" {
    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 12,
            .y_offset = 20,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = device.config.screen_width, .height = device.config.screen_height, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * device.config.screen_height * 4 },
        },
    ));

    const primary = lease.plan.ops[1].primary;
    try std.testing.expectEqual(device.config.screen_width, primary.source.width);
    try std.testing.expectEqual(device.config.screen_height, primary.source.height);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_y);
    try std.testing.expectEqual(device.config.screen_width, primary.dst_w);
    try std.testing.expectEqual(device.config.screen_height, primary.dst_h);
    try std.testing.expect(primary.rotation == .none);
}

test "MI_GFX core plans use the staged ARGB source for RGB565 input" {
    const source_pixel: u16 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 2,
                .bytes_per_pixel = 2,
                .format = .rgb565,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
            .x_offset = 12,
            .y_offset = 20,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = device.config.screen_width, .height = device.config.screen_height, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * device.config.screen_height * 4 },
        },
    ));

    const primary = lease.plan.ops[1].primary;
    try std.testing.expectEqual(mi_gfx.PlanFormat.argb8888, primary.format);
    try std.testing.expectEqual(device.config.screen_width * 4, primary.source.stride_bytes);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_y);
    try std.testing.expectEqual(device.config.screen_width, primary.dst_w);
    try std.testing.expectEqual(device.config.screen_height, primary.dst_h);
    try std.testing.expect(primary.rotation == .none);
}

test "settings and live plans share staged core preparation" {
    const live_pixels = [_]u16{ 0xf800, 0x07e0, 0x001f, 0xffff };
    const retained_pixels = [_]u16{
        0xf800, 0x07e0, 0xdead,
        0x001f, 0xffff, 0xbeef,
    };
    const live_input = MiGfxFrameInput{
        .frame = .{
            .bytes = @ptrCast(&live_pixels),
            .width = 2,
            .height = 2,
            .pitch = 2 * @sizeOf(u16),
            .bytes_per_pixel = 2,
            .format = .rgb565,
        },
        .back = 0,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 2,
        .draw_h = 2,
        .safe_w = 2,
        .safe_h = 2,
    };
    const retained_input = MiGfxFrameInput{
        .frame = .{
            .bytes = @ptrCast(&retained_pixels),
            .width = 2,
            .height = 2,
            .pitch = 3 * @sizeOf(u16),
            .bytes_per_pixel = 2,
            .format = .rgb565,
        },
        .back = 1,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 2,
        .draw_h = 2,
        .safe_w = 2,
        .safe_h = 2,
    };
    const resources = MiGfxPlanResources{
        .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
        .core_source = .{ .kind = .staging, .padd = 0, .width = device.config.screen_width, .height = device.config.screen_height, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * device.config.screen_height * 4 },
    };
    const staging_len = @as(usize, device.config.screen_width) * device.config.screen_height;
    const live_staging = try std.testing.allocator.alloc(u32, staging_len);
    defer std.testing.allocator.free(live_staging);
    const settings_staging = try std.testing.allocator.alloc(u32, staging_len);
    defer std.testing.allocator.free(settings_staging);
    @memset(live_staging, 0xdeadbeef);
    @memset(settings_staging, 0xdeadbeef);
    const col_lut_rev = [_]u32{ 0, 1 };
    const row_lut = [_]u32{ 0, 1 };
    try std.testing.expect(stageNeonCoreFrame(live_staging, .{
        .frame = live_input.frame,
        .format = live_input.format,
        .destination_stride = device.config.screen_width,
        .draw_w = live_input.draw_w,
        .draw_h = live_input.draw_h,
        .x_offset = live_input.x_offset,
        .y_offset = live_input.y_offset,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
    try std.testing.expect(stageNeonCoreFrame(settings_staging, .{
        .frame = retained_input.frame,
        .format = retained_input.format,
        .destination_stride = device.config.screen_width,
        .draw_w = retained_input.draw_w,
        .draw_h = retained_input.draw_h,
        .x_offset = retained_input.x_offset,
        .y_offset = retained_input.y_offset,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
    try std.testing.expectEqual(@as(u32, 0xff000000), live_staging[0]);
    try std.testing.expectEqual(@as(u32, 0xff000000), settings_staging[0]);
    try std.testing.expectEqualSlices(u32, live_staging, settings_staging);
    var live_lease: mi_gfx.FrameLease = .{};
    var settings_lease: mi_gfx.FrameLease = .{};

    try std.testing.expect(buildMiGfxFramePlan(&live_lease, live_input, resources));
    try std.testing.expect(buildMiGfxFramePlan(&settings_lease, retained_input, resources));

    try std.testing.expectEqual(@as(u8, 2), live_lease.plan.op_count);
    try std.testing.expectEqual(live_lease.plan.op_count, settings_lease.plan.op_count);
    try std.testing.expectEqual(mi_gfx.PlanFormat.argb8888, live_lease.plan.ops[1].primary.format);
    try std.testing.expectEqual(live_lease.plan.ops[1].primary.format, settings_lease.plan.ops[1].primary.format);
    try std.testing.expectEqual(live_lease.plan.ops[0].primary.source.kind, settings_lease.plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(live_lease.plan.ops[1].primary.source.kind, settings_lease.plan.ops[1].primary.source.kind);
}

test "MI_GFX off-screen active OSD keeps a clear-and-core plan" {
    resetState();
    defer resetState();

    osd.active_osd = .volume;
    osd.anim_state = .appearing;
    osd.anim_t = 0.0;
    osd.strip_tile_ready = true;
    @memset(&osd.strip_tile, z2d.pixel.ARGB{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const tile = activeMiGfxOsdTile() orelse return error.ExpectedOffscreenOsdTile;
    try std.testing.expect(tile.logical_y >= device.config.screen_height);

    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 0,
            .y_offset = 0,
            .draw_w = device.config.screen_width,
            .draw_h = device.config.screen_height,
            .safe_w = device.config.screen_width,
            .safe_h = device.config.screen_height,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
            .osd_tile = tile,
        },
    ));
    try std.testing.expectEqual(@as(u8, 2), lease.plan.op_count);
}

test "MI_GFX partially visible OSD clips its tile at the screen bottom" {
    resetState();
    defer resetState();

    osd.active_osd = .volume;
    osd.anim_state = .appearing;
    osd.anim_t = 0.5;
    osd.strip_tile_ready = true;
    @memset(&osd.strip_tile, z2d.pixel.ARGB{ .b = 0, .g = 0, .r = 0, .a = 0 });

    const state = activeMiGfxOsdState();
    const tile = switch (state) {
        .visible => |value| value,
        else => return error.ExpectedVisibleOsdTile,
    };
    try std.testing.expectEqual(@as(u32, 513), tile.logical_y);
    try std.testing.expectEqual(@as(u32, 560 - 513), tile.height);

    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    const tile_stride_bytes: u32 = 3008;
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 0,
            .y_offset = 0,
            .draw_w = device.config.screen_width,
            .draw_h = device.config.screen_height,
            .safe_w = device.config.screen_width,
            .safe_h = device.config.screen_height,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
            .osd_source = .{ .kind = .osd, .padd = 0, .width = tile.width, .height = tile.height, .stride_bytes = tile_stride_bytes, .used_bytes = tile.height * tile_stride_bytes },
            .osd_tile = tile,
        },
    ));

    try std.testing.expectEqual(@as(u8, 3), lease.plan.op_count);
    try std.testing.expectEqual(mi_gfx.SourceKind.osd, lease.plan.ops[2].blend.source.kind);
    try std.testing.expectEqual(tile.height, lease.plan.ops[2].blend.source.height);
    try std.testing.expectEqual(tile.height * tile_stride_bytes, lease.plan.ops[2].blend.source.used_bytes);
    try std.testing.expectEqual(tile.width, lease.plan.ops[2].blend.dst_w);
    try std.testing.expectEqual(tile.height, lease.plan.ops[2].blend.dst_h);
    try std.testing.expectEqual(@as(u32, 0), lease.plan.ops[2].blend.dst_y);
}

test "MI_GFX dismissed OSD keeps the clear and omits a tile" {
    const old_active_osd = osd.active_osd;
    const old_clear_frames = osd_state.osd_clear_frames;
    defer {
        osd.active_osd = old_active_osd;
        osd_state.osd_clear_frames = old_clear_frames;
    }

    osd.active_osd = .none;
    osd_state.osd_clear_frames = 2;
    try std.testing.expect(activeMiGfxOsdTile() == null);

    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 0,
            .y_offset = 0,
            .draw_w = 752,
            .draw_h = 560,
            .safe_w = 752,
            .safe_h = 560,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
        },
    ));
    try std.testing.expectEqual(mi_gfx.SourceKind.clear, lease.plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(@as(u8, 2), lease.plan.op_count);
}

test "MI_GFX destination rect uses the rotated physical viewport" {
    const full = miGfxDestinationRect(3, 0, 746, 560);
    try std.testing.expectEqual(@as(u32, 3), full.x);
    try std.testing.expectEqual(@as(u32, 0), full.y);

    const centered = miGfxDestinationRect(10, 20, 100, 200);
    try std.testing.expectEqual(@as(u32, 642), centered.x);
    try std.testing.expectEqual(@as(u32, 340), centered.y);
}

test "MI_GFX RGB565 LCD mask uses fitted viewport dimensions" {
    const request = miGfxRgb565LcdMaskRequest(10, 20, 640, 480);

    try std.testing.expectEqual(@as(u32, 102), request.dst_x);
    try std.testing.expectEqual(@as(u32, 60), request.dst_y);
    try std.testing.expectEqual(@as(u32, 640), request.dst_w);
    try std.testing.expectEqual(@as(u32, 480), request.dst_h);
}

test "MI_GFX screenshot ownership is claimed once at the plan boundary" {
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();

    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());
    try std.testing.expect(!claimMiGfxScreenshotAtPlanBoundary());
    dev_screenshot.restoreClaim();
    try std.testing.expect(dev_screenshot.pending());
}

test "MI_GFX job replacement restores its screenshot claim" {
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());

    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = buf_size,
        .gfx_callback_capture_screenshot = true,
    };
    restoreMiGfxScreenshotClaim(&job);

    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!job.gfx_callback_capture_screenshot);
}

test "MI_GFX lease boundary rejects a presenter disabled while waiting" {
    const old_active = mi_gfx_active.load(.acquire);
    defer mi_gfx_active.store(old_active, .release);

    mi_gfx_active.store(true, .release);
    try std.testing.expect(miGfxLeaseStillActive());
    mi_gfx_active.store(false, .release);
    try std.testing.expect(!miGfxLeaseStillActive());
}

test "failed MI_GFX submission copies the staged NEON frame before presentation" {
    const old_active = mi_gfx_active.load(.acquire);
    const old_fb_fd = framebuffer.fb_fd;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    const old_yres = framebuffer.db_var_info.yres;
    const old_yres_virtual = framebuffer.db_var_info.yres_virtual;
    const old_db_page = framebuffer.db_page;
    defer {
        mi_gfx_active.store(old_active, .release);
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info.yres = old_yres;
        framebuffer.db_var_info.yres_virtual = old_yres_virtual;
        framebuffer.db_page = old_db_page;
    }

    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    const staged = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(staged);
    @memset(mapped, 0x5a);
    @memset(staged, 0x3c);
    staged[0] = 0x33;
    staged[1] = 0x22;
    staged[2] = 0x11;
    staged[3] = 0xff;
    framebuffer.fb_fd = 0;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = mapped.len;
    framebuffer.fb_line_length = device.config.screen_width * device.config.bytes_per_pixel;
    framebuffer.db_var_info.yres = device.config.screen_height;
    framebuffer.db_var_info.yres_virtual = device.config.screen_height;
    framebuffer.db_page = 1;
    mi_gfx_active.store(true, .release);
    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .gfx_callback_page = 1,
    };

    try std.testing.expect(presentMiGfxFailureFallback(&failed_job, staged, device.config.screen_width * @sizeOf(u32)));

    try std.testing.expect(!mi_gfx_active.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), framebuffer.db_page);
    try std.testing.expectEqualSlices(u8, staged, framebuffer.pixel_bufs[1][0..]);
    try std.testing.expectEqualSlices(u8, staged, mapped);
}

test "failed staged-frame copy restores its claimed screenshot request" {
    const old_active = mi_gfx_active.load(.acquire);
    defer mi_gfx_active.store(old_active, .release);
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());

    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .gfx_callback_page = 1,
        .gfx_callback_capture_screenshot = true,
    };
    const undersized_source = [_]u8{0};
    try std.testing.expect(!presentMiGfxFailureFallback(&failed_job, &undersized_source, @sizeOf(u32)));

    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!failed_job.gfx_callback_capture_screenshot);
}

test "settings fallback rejects a retained span larger than its buffer" {
    const old_scale = scale_state.*;
    const old_snapshot_state = osd_state.raw_snapshot_state;
    const old_raw_core_w = osd_state.raw_core_w;
    const old_raw_core_h = osd_state.raw_core_h;
    const old_raw_core_format = osd_state.raw_core_format;
    const old_raw_core_pitch = osd_state.raw_core_pitch;
    defer {
        scale_state.* = old_scale;
        osd_state.raw_snapshot_state = old_snapshot_state;
        osd_state.raw_core_w = old_raw_core_w;
        osd_state.raw_core_h = old_raw_core_h;
        osd_state.raw_core_format = old_raw_core_format;
        osd_state.raw_core_pitch = old_raw_core_pitch;
    }

    @memset(&framebuffer.pixel_bufs[0], 0xa5);
    scale_state.scale_ready = true;
    scale_state.scale_draw_w = 1;
    scale_state.scale_draw_h = 1;
    scale_state.scale_x_off = 0;
    scale_state.scale_y_off = 0;
    scale_state.col_lut_rev[0] = 0;
    scale_state.row_lut[0] = 0;
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_w = 1;
    osd_state.raw_core_h = 2;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = osd_state.raw_core_buf.len;

    compositeAndSubmitSettingsFrame();

    try std.testing.expectEqual(@as(u8, 0xa5), framebuffer.pixel_bufs[0][0]);
}

test "direct software presentation preserves padded framebuffer rows and accepts descriptor zero" {
    const old_fb_fd = framebuffer.fb_fd;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    const old_yres = framebuffer.db_var_info.yres;
    const old_yres_virtual = framebuffer.db_var_info.yres_virtual;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info.yres = old_yres;
        framebuffer.db_var_info.yres_virtual = old_yres_virtual;
    }

    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = row_bytes + 8;
    const mapped = try std.testing.allocator.alloc(u8, line_length * device.config.screen_height);
    defer std.testing.allocator.free(mapped);
    @memset(mapped, 0xa5);
    @memset(&framebuffer.pixel_bufs[0], 0);
    framebuffer.pixel_bufs[0][0] = 0x01;
    framebuffer.pixel_bufs[0][1] = 0x02;
    framebuffer.pixel_bufs[0][2] = 0x03;
    framebuffer.pixel_bufs[0][3] = 0xff;
    const last_source = (device.config.screen_height - 1) * row_bytes;
    framebuffer.pixel_bufs[0][last_source + 0] = 0x04;
    framebuffer.pixel_bufs[0][last_source + 1] = 0x05;
    framebuffer.pixel_bufs[0][last_source + 2] = 0x06;
    framebuffer.pixel_bufs[0][last_source + 3] = 0xff;
    framebuffer.fb_fd = 0;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = mapped.len;
    framebuffer.fb_line_length = @intCast(line_length);
    framebuffer.db_var_info.yres = device.config.screen_height;
    framebuffer.db_var_info.yres_virtual = device.config.screen_height;

    presentSoftwareBuffer(0);

    const last_mapped = (device.config.screen_height - 1) * line_length;
    try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][0..row_bytes], mapped[0..row_bytes]);
    try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][last_source..][0..row_bytes], mapped[last_mapped..][0..row_bytes]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xa5} ** 8), mapped[row_bytes..][0..8]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xa5} ** 8), mapped[last_mapped + row_bytes ..][0..8]);

    if (comptime builtin.os.tag == .linux) {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var file = try tmp.dir.createFile(std.testing.io, "fb", .{});
        defer file.close(std.testing.io);
        framebuffer.fb_fd = @intCast(file.handle);
        framebuffer.mmap_ptr = null;
        presentSoftwareBuffer(0);

        var written = try std.testing.allocator.alloc(u8, line_length * device.config.screen_height);
        defer std.testing.allocator.free(written);
        const read_result = linux.pread(framebuffer.fb_fd, written.ptr, written.len, 0);
        try std.testing.expectEqual(@as(isize, @intCast(written.len)), @as(isize, @bitCast(read_result)));
        try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][0..row_bytes], written[0..row_bytes]);
        try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][last_source..][0..row_bytes], written[last_mapped..][0..row_bytes]);
    }
}

test "preprocessOverlay preserves nonzero source alpha in reversed staging order" {
    const rgba = [_]u8{
        0xff, 0x00, 0x00, 0xff,
        0x00, 0xff, 0x00, 0x00,
        0x00, 0x00, 0xff, 0x7f,
    };
    const overlay = try preprocessOverlay(std.testing.allocator, &rgba, 3, 1);
    defer {
        std.testing.allocator.free(overlay.spans);
        std.testing.allocator.free(overlay.pixels);
    }

    try std.testing.expectEqual(@as(usize, 2), overlay.spans.len);
    try std.testing.expectEqual(OverlaySpan{ .dst_offset = 0, .len = 1, .pixels_offset = 0 }, overlay.spans[0]);
    try std.testing.expectEqual(OverlaySpan{ .dst_offset = 2, .len = 1, .pixels_offset = 1 }, overlay.spans[1]);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 0x7f0000ff, 0xffff0000 }, overlay.pixels);
}

test "MI_GFX shutdown destination rejects padded stride and incompatible yres" {
    const old_line_length = framebuffer.fb_line_length;
    const old_yres = framebuffer.db_var_info.yres;
    defer {
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info.yres = old_yres;
    }

    const packed_line_length = device.config.screen_width * device.config.bytes_per_pixel;
    framebuffer.fb_line_length = packed_line_length;
    framebuffer.db_var_info.yres = device.config.screen_height;
    try std.testing.expect(miGfxShutdownDestinationReady());

    framebuffer.fb_line_length = packed_line_length + device.config.bytes_per_pixel;
    try std.testing.expect(!miGfxShutdownDestinationReady());

    framebuffer.fb_line_length = packed_line_length;
    framebuffer.db_var_info.yres = device.config.screen_height - 1;
    try std.testing.expect(!miGfxShutdownDestinationReady());
}

var idle_warning_active: bool = false;
var test_now_ns: ?u64 = null;
var test_now_ns_calls: u32 = 0;
var test_now_ns_sequence: ?[]const u64 = null;
var test_now_ns_sequence_index: usize = 0;

const CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.CARD_W) / 2;
const HINTS_CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.HINTS_CARD_TILE_W) / 2;
const SETTINGS_CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.SETTINGS_CARD_W) / 2;
const CARD_Y_LOGICAL: u32 = device.config.screen_height - osd.CARD_MARGIN_BOTTOM - osd.CARD_H;

const FF_BADGE_X: u32 = 664;
const FF_BADGE_Y: u32 = 8;

fn nowNs() u64 {
    if (test_now_ns_sequence) |sequence| {
        std.debug.assert(test_now_ns_sequence_index < sequence.len);
        const value = sequence[test_now_ns_sequence_index];
        test_now_ns_sequence_index += 1;
        test_now_ns_calls += 1;
        return value;
    }
    if (test_now_ns) |value| {
        test_now_ns_calls += 1;
        return value;
    }
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

/// Carries a 600-frame performance log window.
pub const FramePerformanceLog = struct {
    avg_us: u64,
    max_us: u64,
    budget_us: u64,
    over_budget: u32,
    skip_frames: u32,
    blit_avg_us: u64,
    scale_avg_us: u64,
    pan_avg_us: u64,
    pan_frames: u32,
    period_avg_us: u64,
    profile_enabled: bool,
    /// Counts successful raw snapshots in this performance-log window.
    raw_captures: u64 = 0,
    raw_capture_avg_us: u64 = 0,
    submission_avg_us: u64 = 0,
};

/// Formats one 600-frame performance log line.
pub fn formatFramePerformanceLog(buffer: []u8, stats: FramePerformanceLog) []const u8 {
    if (stats.profile_enabled) {
        return std.fmt.bufPrint(buffer, "frame: avg_us={d} max_us={d} budget_us={d} over_budget={d}/600 skip_frames={d}/600 blit_avg_us={d} scale_avg_us={d} pan_avg_us={d} pan_frames={d} period_avg_us={d} raw_captures={d} raw_capture_avg_us={d} submission_avg_us={d}", .{ stats.avg_us, stats.max_us, stats.budget_us, stats.over_budget, stats.skip_frames, stats.blit_avg_us, stats.scale_avg_us, stats.pan_avg_us, stats.pan_frames, stats.period_avg_us, stats.raw_captures, stats.raw_capture_avg_us, stats.submission_avg_us }) catch "frame: stats";
    }
    return std.fmt.bufPrint(buffer, "frame: avg_us={d} max_us={d} budget_us={d} over_budget={d}/600 skip_frames={d}/600 blit_avg_us={d} scale_avg_us={d} pan_avg_us={d} pan_frames={d} period_avg_us={d} raw_captures={d} raw_capture_avg_us={d}", .{ stats.avg_us, stats.max_us, stats.budget_us, stats.over_budget, stats.skip_frames, stats.blit_avg_us, stats.scale_avg_us, stats.pan_avg_us, stats.pan_frames, stats.period_avg_us, stats.raw_captures, stats.raw_capture_avg_us }) catch "frame: stats";
}

inline fn easeOutCubic(t: f32) f32 {
    return transition.easeOutCubic(t);
}

inline fn easeInCubic(t: f32) f32 {
    return transition.easeInCubic(t);
}

fn tryPresentTransitionFrame() bool {
    if (!mi_gfx_active.load(.acquire)) return false;
    if (!mi_gfx.isInitialized()) {
        disableMiGfx();
        return false;
    }
    if (framebuffer.fb_phys_addr == 0 or
        (framebuffer.mmap_ptr == null and framebuffer.fb_fd < 0))
    {
        disableMiGfx();
        return false;
    }
    if (!miGfxShutdownDestinationReady()) {
        disableMiGfx();
        return false;
    }

    const dst_padd = miGfxPageAddress(0);
    if (dst_padd == 0) {
        disableMiGfx();
        return false;
    }

    const lease = mi_gfx.acquireFrameLease() orelse {
        disableMiGfx();
        return false;
    };
    var lease_held = true;
    defer if (lease_held) mi_gfx.releaseFrameLease(@ptrCast(lease));

    if (!mi_gfx.stageFullArgb8888Frame(framebuffer.pixel_bufs[0][0..])) {
        disableMiGfx();
        return false;
    }

    const stride_bytes = mi_gfx.stagingArgb8888StrideBytes(device.config.screen_width) orelse {
        disableMiGfx();
        return false;
    };
    const used_bytes = std.math.mul(u32, device.config.screen_height, stride_bytes) catch {
        disableMiGfx();
        return false;
    };
    const source = mi_gfx.stagingSource(
        .argb8888,
        device.config.screen_width,
        device.config.screen_height,
        stride_bytes,
        used_bytes,
    ) orelse {
        disableMiGfx();
        return false;
    };

    lease.plan.clear_required = false;
    if (!lease.plan.append(.{ .primary = .{
        .source = source,
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = device.config.screen_width,
        .dst_h = device.config.screen_height,
        .rotation = .none,
    } }) or !lease.plan.validate()) {
        disableMiGfx();
        return false;
    }

    const submit_rc = mi_gfx.submitFramePlan(@ptrCast(lease), dst_padd);
    mi_gfx.releaseFrameLease(@ptrCast(lease));
    lease_held = false;
    if (submit_rc != 0) {
        disableMiGfx();
        return false;
    }

    if (!fb_mod.panToPageChecked(framebuffer.fb_fd, &framebuffer.db_var_info, 0)) {
        disableMiGfx();
        return false;
    }
    return true;
}

fn presentSoftwareBuffer(back: u32) void {
    if (framebuffer.fb_fd < 0 or back >= NUM_PAGES) return;
    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = if (framebuffer.fb_line_length >= row_bytes)
        @as(usize, framebuffer.fb_line_length)
    else
        row_bytes;
    const mapped_bytes = std.math.mul(usize, line_length, @as(usize, device.config.screen_height)) catch return;
    if (framebuffer.mmap_ptr) |ptr| {
        if (framebuffer.mmap_size != 0 and mapped_bytes > framebuffer.mmap_size) return;
        var row: usize = 0;
        while (row < device.config.screen_height) : (row += 1) {
            const source_offset = row * row_bytes;
            const destination_offset = row * line_length;
            @memcpy(
                ptr[destination_offset..][0..row_bytes],
                framebuffer.pixel_bufs[back][source_offset..][0..row_bytes],
            );
        }
        if (comptime builtin.cpu.arch == .arm or builtin.cpu.arch == .aarch64) {
            asm volatile ("dsb sy" ::: .{ .memory = true });
        }
    } else {
        var row: usize = 0;
        while (row < device.config.screen_height) : (row += 1) {
            const source_offset = row * row_bytes;
            const destination_offset = row * line_length;
            _ = linux.pwrite(
                framebuffer.fb_fd,
                framebuffer.pixel_bufs[back][source_offset..][0..row_bytes].ptr,
                row_bytes,
                @intCast(destination_offset),
            );
        }
    }
    if (framebuffer.db_var_info.yres_virtual > framebuffer.db_var_info.yres) {
        _ = fb_mod.panToPageChecked(framebuffer.fb_fd, &framebuffer.db_var_info, 0);
    }
    framebuffer.db_page = 0;
}

fn submitVideoBuffer(back: u32, capture_screenshot: bool) void {
    if (capture_screenshot) capturePendingSoftwareFrame(back);
    if (framebuffer.db_enabled and framebuffer.mmap_ptr != null) {
        asm volatile ("dsb sy" ::: .{ .memory = true });
        const drain_word = @as(*volatile u32, @ptrCast(@alignCast(&framebuffer.pixel_bufs[back])));
        _ = drain_word.*;
        framebuffer.blit_thread.submit(back, .{
            .ptr = &framebuffer.pixel_bufs[back],
            .len = buf_size,
            .copy_row_bytes = device.config.screen_width * device.config.bytes_per_pixel,
            .copy_row_count = device.config.screen_height,
            .copy_dst_stride = framebuffer.fb_line_length,
        });
        framebuffer.db_page = back;
        return;
    }
    presentSoftwareBuffer(back);
}

fn presentFrame() void {
    if (framebuffer.fb_fd < 0) return;
    if (tryPresentTransitionFrame()) return;
    presentSoftwareBuffer(0);
}

fn refreshFbLineLength() void {
    var finfo: fb_mod.FbFixScreenInfo = undefined;
    const r_fix = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&finfo));
    if (@as(isize, @bitCast(r_fix)) >= 0) {
        framebuffer.fb_line_length = finfo.line_length;
        framebuffer.fb_phys_addr = @intCast(finfo.smem_start);
    } else {
        framebuffer.fb_line_length = device.config.screen_width * device.config.bytes_per_pixel;
        framebuffer.fb_phys_addr = 0;
    }
}

fn initMiGfx() void {
    mi_gfx_overlay_ready = false;
    mi_gfx.setLogger(argonrun_log.info);
    if (std.c.getenv("ARGON_MI_GFX")) |value| {
        if (std.mem.eql(u8, std.mem.span(value), "0")) {
            argonrun_log.info("video: MI_GFX disabled by ARGON_MI_GFX=0");
            return;
        }
    }
    if (!framebuffer.db_enabled or framebuffer.mmap_ptr == null) return;
    if (framebuffer.active_pages < 2 or framebuffer.fb_phys_addr == 0) return;
    if (framebuffer.db_var_info.yres != device.config.screen_height) return;
    if (framebuffer.fb_line_length != device.config.screen_width * device.config.bytes_per_pixel) {
        argonrun_log.info("video: framebuffer stride mismatch; MI_GFX disabled");
        return;
    }
    if (framebuffer.db_var_info.yres_virtual < framebuffer.db_var_info.yres * framebuffer.active_pages) return;
    if (!mi_gfx.loadLibs() or !mi_gfx.initMma()) return;

    mi_gfx_active.store(true, .release);
    argonrun_log.info("video: MI_GFX present active");
}

/// Opens framebuffer resources and loads overlays.
pub fn init(io: std.Io, allocator: std.mem.Allocator, overlay_path: ?[:0]const u8) !void {
    framebuffer.g_io = io;
    framebuffer.g_allocator = allocator;
    framebuffer.fb_phys_addr = 0;
    mi_gfx_active.store(false, .release);
    blit_stage_timing_enabled = if (std.c.getenv("ARGON_BLIT_PROFILE")) |value| std.mem.len(value) > 0 else false;

    if (std.c.getenv("ARGON_PAGES")) |pages_env_z| {
        const pages_env = std.mem.span(pages_env_z);
        const parsed = std.fmt.parseInt(u32, pages_env, 10) catch NUM_PAGES;
        framebuffer.active_pages = @min(3, parsed);
    }
    {
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "video: pages={d}", .{framebuffer.active_pages}) catch "video: pages=?";
        argonrun_log.info(msg);
    }

    const fd_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return error.FramebufferOpenFailed;
    framebuffer.fb_fd = @intCast(fd_i);

    for (&framebuffer.pixel_bufs) |*buf| {
        var i: usize = 0;
        while (i < buf_size) : (i += 4) {
            buf[i + 0] = 0x00;
            buf[i + 1] = 0x00;
            buf[i + 2] = 0x00;
            buf[i + 3] = 0xFF;
        }
    }

    const fb_multi_ok = fb_mod.setupMultiBuffer(framebuffer.fb_fd, &framebuffer.db_var_info, framebuffer.active_pages);

    refreshFbLineLength();

    {
        const mmap_total: usize = @as(usize, framebuffer.db_var_info.yres_virtual) * @as(usize, framebuffer.fb_line_length);
        const mmap_raw = linux.mmap(null, mmap_total, linux.PROT{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, framebuffer.fb_fd, 0);
        const mmap_failed = mmap_raw >= (@as(usize, 0) -% 4095);
        if (mmap_failed) {
            const mmap_errno: isize = @as(isize, @bitCast(mmap_raw));
            var errbuf: [64]u8 = undefined;
            const errmsg = std.fmt.bufPrint(&errbuf, "video: mmap failed errno={d}", .{-mmap_errno}) catch "video: mmap failed";
            argonrun_log.info(errmsg);
        } else {
            framebuffer.mmap_ptr = @ptrCast(@alignCast(@as(*anyopaque, @ptrFromInt(mmap_raw))));
            framebuffer.mmap_size = mmap_total;
            framebuffer.mmap_page_stride = @as(usize, framebuffer.db_var_info.yres) * @as(usize, framebuffer.fb_line_length);
            argonrun_log.info("video: mmap path active — mmap+NEON enabled");
        }
        framebuffer.blit_thread.mmap_ptr = framebuffer.mmap_ptr;
        framebuffer.blit_thread.mmap_size = framebuffer.mmap_size;
        framebuffer.blit_thread.mmap_page_stride = framebuffer.mmap_page_stride;
    }

    if (fb_multi_ok) {
        if (framebuffer.blit_thread.start(framebuffer.fb_fd, framebuffer.db_var_info, framebuffer.g_io)) {
            framebuffer.db_enabled = true;
        }
    }

    if (!framebuffer.db_enabled) {
        var vinfo: fb_mod.FbVarScreenInfo = undefined;
        if (@as(isize, @bitCast(linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo)))) >= 0) {
            if (vinfo.yoffset != 0) {
                vinfo.yoffset = 0;
                vinfo.activate = 0;
                _ = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
            }
        }
    }
    framebuffer.db_page = 0;
    initMiGfx();

    const path = overlay_path orelse return;
    var w: c_int = 0;
    var h: c_int = 0;
    var ch: c_int = 0;
    const data = c_stbi.stbi_load(path.ptr, &w, &h, &ch, 4);
    if (data == null) {
        argonrun_log.info("video: overlay decode failed (stbi_load null)");
        return;
    }

    if (w != @as(c_int, @intCast(device.config.screen_width)) or h != @as(c_int, @intCast(device.config.screen_height))) {
        var size_buf: [80]u8 = undefined;
        const size_msg = std.fmt.bufPrint(&size_buf, "video: overlay rejected, expected 752x560 got {d}x{d}", .{ w, h }) catch "video: overlay rejected (wrong size)";
        argonrun_log.info(size_msg);
        c_stbi.stbi_image_free(data);
        return;
    }

    const overlay = preprocessOverlay(
        framebuffer.g_allocator,
        data[0 .. device.config.screen_width * device.config.screen_height * 4],
        device.config.screen_width,
        device.config.screen_height,
    ) catch {
        argonrun_log.info("video: overlay alloc failed");
        c_stbi.stbi_image_free(data);
        return;
    };
    c_stbi.stbi_image_free(data);
    framebuffer.overlay_spans = overlay.spans;
    framebuffer.overlay_pixels = overlay.pixels;
    argonrun_log.info("video: overlay loaded 752x560");
}

/// Replaces decoded overlay pixels from path.
pub fn reloadOverlay(allocator: std.mem.Allocator, path: []const u8) void {
    releaseOverlay(allocator);

    if (path.len == 0) return;

    var w: c_int = 0;
    var h: c_int = 0;
    var ch: c_int = 0;
    const data = c_stbi.stbi_load(path.ptr, &w, &h, &ch, 4);
    if (data == null) {
        argonrun_log.warn("reloadOverlay: stbi_load returned null for overlay");
        return;
    }

    if (w != @as(c_int, @intCast(device.config.screen_width)) or h != @as(c_int, @intCast(device.config.screen_height))) {
        var sz_buf: [80]u8 = undefined;
        const sz_msg = std.fmt.bufPrint(&sz_buf, "reloadOverlay: overlay rejected, expected 752x560 got {d}x{d}", .{ w, h }) catch "reloadOverlay: overlay rejected (wrong size)";
        argonrun_log.warn(sz_msg);
        c_stbi.stbi_image_free(data);
        return;
    }

    const overlay = preprocessOverlay(
        allocator,
        data[0 .. device.config.screen_width * device.config.screen_height * 4],
        device.config.screen_width,
        device.config.screen_height,
    ) catch {
        argonrun_log.warn("reloadOverlay: overlay alloc failed");
        c_stbi.stbi_image_free(data);
        return;
    };
    c_stbi.stbi_image_free(data);
    framebuffer.overlay_spans = overlay.spans;
    framebuffer.overlay_pixels = overlay.pixels;
}

/// Returns core dimensions in pixels.
pub fn getBaseDimensions() struct { w: u32, h: u32 } {
    return .{ .w = scale_state.base_w, .h = scale_state.base_h };
}

/// Stops the framebuffer worker without releasing MI_GFX resources.
pub fn stopMmaWorker() void {
    framebuffer.blit_thread.drainAndStop();
    framebuffer.db_enabled = false;
}

/// Stops blitting and releases mapped pages.
pub fn releaseMmaBuffers() void {
    mi_gfx_overlay_ready = false;
    stopMmaWorker();
    mi_gfx_active.store(false, .release);
    mi_gfx.deinitMma();
    mi_gfx.closeDev();
    if (framebuffer.mmap_ptr) |p| {
        _ = linux.munmap(p, framebuffer.mmap_size);
        framebuffer.mmap_ptr = null;
        framebuffer.mmap_size = 0;
        framebuffer.mmap_page_stride = 0;
    }
    framebuffer.fb_phys_addr = 0;
}

/// Releases framebuffer, overlay, and mapping resources.
pub fn deinit() void {
    clearSaveStateFrame();
    releaseMmaBuffers();

    releaseOverlay(framebuffer.g_allocator);
    if (framebuffer.fb_fd >= 0) {
        _ = linux.close(framebuffer.fb_fd);
        framebuffer.fb_fd = -1;
    }
}

/// Resets scale, OSD, and frame state.
pub fn resetState() void {
    requested_ui_scale = null;
    video_state.resetState();
    scale_state.scale_ready = false;
    scale_state.last_src_w = 0;
    scale_state.last_src_h = 0;
    osd_state.osd_clear_frames = 0;
    osd_state.osd_clear_type = .none;
    osd_state.osd_level = 0;
    osd_state.brt_osd_level = 0;
    osd_state.disc_osd_disc_num = 0;
    framebuffer.db_page = 0;
    idle_warning_active = false;
    skip_frame = false;
    ff_suppress_present = false;
    blit_ns_total = 0;
    blit_frames = 0;
    scale_ns_total = 0;
    scale_frames = 0;
    resetRawCaptureWindow();
    raw_capture_lifetime = .{ .count = 0, .total_ns = 0 };
    resetBenchmarkFrameHashes();
    submission_ns_total = 0;
    scale_state.base_w = 0;
    scale_state.base_h = 0;

    osd.ff_badge_tile_ready = false;
    osd.ff_badge_last_glyph = "";
    osd.resetAnimState();
}

test "reset clears scaler timing counters" {
    const old_scale_ns_total = scale_ns_total;
    const old_scale_frames = scale_frames;
    defer {
        scale_ns_total = old_scale_ns_total;
        scale_frames = old_scale_frames;
    }

    scale_ns_total = 123;
    scale_frames = 7;
    resetState();

    try std.testing.expectEqual(@as(u64, 0), scale_ns_total);
    try std.testing.expectEqual(@as(u32, 0), scale_frames);
}

test "reset clears raw capture and submission timing counters" {
    const old_raw_capture_ns_total = raw_capture_ns_total;
    const old_submission_ns_total = submission_ns_total;
    defer {
        raw_capture_ns_total = old_raw_capture_ns_total;
        submission_ns_total = old_submission_ns_total;
    }

    raw_capture_ns_total = 1;
    submission_ns_total = 2;
    resetState();

    try std.testing.expectEqual(@as(u64, 0), raw_capture_ns_total);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_count);
    try std.testing.expectEqual(@as(u64, 0), submission_ns_total);
}

test "reset clears raw snapshot counters" {
    const old_raw_capture_count = raw_capture_count;
    const old_raw_capture_ns_total = raw_capture_ns_total;
    const old_raw_capture_lifetime = raw_capture_lifetime;
    defer {
        raw_capture_count = old_raw_capture_count;
        raw_capture_ns_total = old_raw_capture_ns_total;
        raw_capture_lifetime = old_raw_capture_lifetime;
    }

    raw_capture_count = 3;
    raw_capture_ns_total = 7;
    raw_capture_lifetime = .{ .count = 8, .total_ns = 20 };
    resetState();

    try std.testing.expectEqual(@as(u64, 0), raw_capture_count);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_ns_total);
    try std.testing.expectEqual(RawCaptureStats{ .count = 0, .total_ns = 0 }, rawCaptureStats());
}

test "stage timing is disabled by default without extra callback clocks" {
    const old_blit_stage_timing_enabled = blit_stage_timing_enabled;
    const old_test_now_ns = test_now_ns;
    const old_test_now_ns_calls = test_now_ns_calls;
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_pixel_format = libretro.env_state.pixel_format;
    const old_skip_frame = skip_frame;
    const old_ff_suppress_present = ff_suppress_present;
    const old_ff_active = ff.ff_active;
    const old_active_osd = osd.active_osd;
    defer {
        blit_stage_timing_enabled = old_blit_stage_timing_enabled;
        test_now_ns = old_test_now_ns;
        test_now_ns_calls = old_test_now_ns_calls;
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.mmap_ptr = old_mmap_ptr;
        libretro.env_state.pixel_format = old_pixel_format;
        skip_frame = old_skip_frame;
        ff_suppress_present = old_ff_suppress_present;
        ff.ff_active = old_ff_active;
        osd.active_osd = old_active_osd;
    }

    try std.testing.expect(!blit_stage_timing_enabled);
    test_now_ns = 0;
    test_now_ns_calls = 0;
    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.mmap_ptr = mapped.ptr;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    skip_frame = false;
    ff_suppress_present = false;
    ff.ff_active = false;
    osd.active_osd = .none;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u32, 2), test_now_ns_calls);
}

test "enabled stage timing accumulates every callback stage" {
    const timestamps = [_]u64{ 0, 10, 20, 30, 50, 60, 90, 100, 140, 150, 200, 210, 270, 280 };
    const old_blit_stage_timing_enabled = blit_stage_timing_enabled;
    const old_test_now_ns = test_now_ns;
    const old_test_now_ns_calls = test_now_ns_calls;
    const old_test_now_ns_sequence = test_now_ns_sequence;
    const old_test_now_ns_sequence_index = test_now_ns_sequence_index;
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_pixel_format = libretro.env_state.pixel_format;
    const old_skip_frame = skip_frame;
    const old_ff_suppress_present = ff_suppress_present;
    const old_ff_active = ff.ff_active;
    const old_active_osd = osd.active_osd;
    const old_blit_ns_total = blit_ns_total;
    const old_blit_frames = blit_frames;
    const old_scale_ns_total = scale_ns_total;
    const old_scale_frames = scale_frames;
    const old_raw_capture_ns_total = raw_capture_ns_total;
    const old_submission_ns_total = submission_ns_total;
    defer {
        blit_stage_timing_enabled = old_blit_stage_timing_enabled;
        test_now_ns = old_test_now_ns;
        test_now_ns_calls = old_test_now_ns_calls;
        test_now_ns_sequence = old_test_now_ns_sequence;
        test_now_ns_sequence_index = old_test_now_ns_sequence_index;
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.mmap_ptr = old_mmap_ptr;
        libretro.env_state.pixel_format = old_pixel_format;
        skip_frame = old_skip_frame;
        ff_suppress_present = old_ff_suppress_present;
        ff.ff_active = old_ff_active;
        osd.active_osd = old_active_osd;
        blit_ns_total = old_blit_ns_total;
        blit_frames = old_blit_frames;
        scale_ns_total = old_scale_ns_total;
        scale_frames = old_scale_frames;
        raw_capture_ns_total = old_raw_capture_ns_total;
        submission_ns_total = old_submission_ns_total;
    }

    blit_stage_timing_enabled = true;
    test_now_ns = null;
    test_now_ns_calls = 0;
    test_now_ns_sequence = &timestamps;
    test_now_ns_sequence_index = 0;
    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.mmap_ptr = mapped.ptr;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    skip_frame = false;
    ff_suppress_present = false;
    ff.ff_active = false;
    osd.active_osd = .none;
    blit_ns_total = 0;
    blit_frames = 0;
    scale_ns_total = 0;
    scale_frames = 0;
    raw_capture_ns_total = 0;
    submission_ns_total = 0;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u64, 10), blit_ns_total);
    try std.testing.expectEqual(@as(u64, 0), scale_ns_total);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_ns_total);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_count);
    try std.testing.expectEqual(@as(u64, 0), submission_ns_total);
    try std.testing.expectEqual(@as(u32, 1), blit_frames);
    try std.testing.expectEqual(@as(u32, 0), scale_frames);
    try std.testing.expectEqual(@as(u32, 2), test_now_ns_calls);
}

test "profiled frame log appends retained timing averages" {
    var buffer: [512]u8 = undefined;
    const line = formatFramePerformanceLog(&buffer, .{
        .avg_us = 1,
        .max_us = 2,
        .budget_us = 3,
        .over_budget = 4,
        .skip_frames = 5,
        .blit_avg_us = 6,
        .scale_avg_us = 7,
        .pan_avg_us = 8,
        .pan_frames = 9,
        .period_avg_us = 10,
        .profile_enabled = true,
        .raw_captures = 17,
        .raw_capture_avg_us = 11,
        .submission_avg_us = 12,
    });

    try std.testing.expectEqualStrings("frame: avg_us=1 max_us=2 budget_us=3 over_budget=4/600 skip_frames=5/600 blit_avg_us=6 scale_avg_us=7 pan_avg_us=8 pan_frames=9 period_avg_us=10 raw_captures=17 raw_capture_avg_us=11 submission_avg_us=12", line);
}

test "unprofiled frame log reports raw capture counters" {
    var buffer: [512]u8 = undefined;
    const line = formatFramePerformanceLog(&buffer, .{
        .avg_us = 1,
        .max_us = 2,
        .budget_us = 3,
        .over_budget = 4,
        .skip_frames = 5,
        .blit_avg_us = 6,
        .scale_avg_us = 7,
        .pan_avg_us = 8,
        .pan_frames = 9,
        .period_avg_us = 10,
        .profile_enabled = false,
        .raw_captures = 0,
        .raw_capture_avg_us = 0,
    });

    try std.testing.expect(std.mem.endsWith(u8, line, "raw_captures=0 raw_capture_avg_us=0"));
}

/// Samples and resets page-pan timing counters.
pub fn samplePanStats() void {
    if (!framebuffer.db_enabled) {
        pan_ns_total = 0;
        pan_frames = 0;
        return;
    }
    pan_ns_total = framebuffer.blit_thread.pan_ns_total;
    pan_frames = framebuffer.blit_thread.pan_count;
    framebuffer.blit_thread.resetStats();
}

/// Returns fit geometry for aspect.
pub fn computeFitRect(ar: f32) struct { draw_w: u32, draw_h: u32, x_off: u32, y_off: u32 } {
    return scale_mod.computeFitRect(ar);
}

/// Returns integer-scale source geometry.
pub fn computeIntegerRect(src_w: u32, src_h: u32) struct { draw_w: u32, draw_h: u32, x_off: u32, y_off: u32 } {
    return scale_mod.computeIntegerRect(src_w, src_h);
}

/// Updates scaling geometry and lookup tables.
pub fn setScaleParams(scale_mode: osd.ScaleMode, aspect_override: ?[]const u8, geo: libretro.c.retro_game_geometry) void {
    scale_mod.setScaleParams(scale_mode, aspect_override, geo);
}

/// Selects the display effect used by subsequent video frames.
pub fn setDisplayEffect(effect: display_effect.DisplayEffect) void {
    if (video_state.effect.active == effect) return;
    video_state.effect.active = effect;
}

/// Copies core frames into owned buffers.
pub fn videoRefreshCallback(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
) callconv(.c) void {
    // This snapshot only controls frame validation and the early skip rules. Hardware
    // screenshot ownership is rechecked after the MI_GFX lease is acquired.
    const screenshot_requested = dev_screenshot.pending();
    const raw_snapshot_pending = osd_state.raw_snapshot_state == .requested;
    const save_state_capture_pending = video_state.save_state_frame.tracking;
    const benchmark_hash_slot = benchmark_hash_request;
    const preflight_pending = screenshot_requested or raw_snapshot_pending or save_state_capture_pending or benchmark_hash_slot != null;
    const preflight_frame = if (preflight_pending)
        validateSoftwareFrame(data, width, height, pitch, libretro.env_state.pixel_format)
    else
        null;

    if (raw_snapshot_pending) {
        if (preflight_frame) |software_frame| {
            if (!captureRawCoreFrame(software_frame)) cancelRawSnapshot();
        } else {
            cancelRawSnapshot();
        }
    }

    if (save_state_capture_pending) {
        if (preflight_frame) |software_frame| {
            _ = captureSaveStateFrame(software_frame);
        }
    }

    if (benchmark_hash_slot) |slot| {
        benchmark_hash_request = null;
        benchmark_hash_cost_ns = 0;
        if (preflight_frame) |software_frame| {
            const hash_start_ns = nowNs();
            benchmark_frame_hashes[slot] = benchmarkFrameHash(software_frame);
            benchmark_hash_cost_ns = nowNs() -| hash_start_ns;
        }
    }

    if (framebuffer.fb_fd < 0 and !screenshot_requested) return;

    if (skip_frame and !screenshot_requested) return;

    if (ff_suppress_present and !screenshot_requested) return;

    const t0 = nowNs();
    defer {
        blit_ns_total += nowNs() - t0;
        blit_frames += 1;
    }

    const frame = if (preflight_pending)
        (preflight_frame orelse return)
    else
        (validateSoftwareFrame(data, width, height, pitch, libretro.env_state.pixel_format) orelse return);

    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;

    const w = frame.width;
    const h = frame.height;

    _ = scale_mod.refreshLutsForSourceDimensions(w, h);

    const x_offset: u32 = if (scale_state.scale_ready) scale_state.scale_x_off else (if (w < device.config.screen_width) (device.config.screen_width - w) / 2 else 0);
    const y_offset: u32 = if (scale_state.scale_ready) scale_state.scale_y_off else (if (h < device.config.screen_height) (device.config.screen_height - h) / 2 else 0);
    const draw_w: u32 = if (scale_state.scale_ready) scale_state.scale_draw_w else @min(w, device.config.screen_width);
    const draw_h: u32 = if (scale_state.scale_ready) scale_state.scale_draw_h else @min(h, device.config.screen_height);

    const safe_h: u32 = @min(draw_h, @as(u32, device.config.screen_height) -| y_offset);
    const safe_w: u32 = @min(draw_w, @as(u32, device.config.screen_width) -| x_offset);

    var fallback_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var fallback_row_lut: [device.config.screen_height]u32 = undefined;
    var col_lut_rev: []const u32 = undefined;
    var row_lut: []const u32 = undefined;
    if (scale_state.scale_ready) {
        col_lut_rev = scale_state.col_lut_rev[0..];
        row_lut = scale_state.row_lut[0..];
    } else {
        if (!fillNeonFallbackLuts(&fallback_col_lut_rev, &fallback_row_lut, w, h, safe_w, safe_h)) return;
        col_lut_rev = fallback_col_lut_rev[0..];
        row_lut = fallback_row_lut[0..];
    }

    framebuffer.blit_thread.waitUntilPageAvailable(back);
    switch (selectMiGfxPlanOrRenderNeonFallback(tryBuildMiGfxFramePlan(.{
        .frame = frame,
        .back = back,
        .format = libretro.env_state.pixel_format,
        .x_offset = x_offset,
        .y_offset = y_offset,
        .draw_w = draw_w,
        .draw_h = draw_h,
        .safe_w = safe_w,
        .safe_h = safe_h,
        .col_lut_rev = col_lut_rev,
        .row_lut = row_lut,
    }), back, frame, .{
        .x_offset = x_offset,
        .y_offset = y_offset,
        .draw_w = safe_w,
        .draw_h = safe_h,
        .col_lut_rev = col_lut_rev,
        .row_lut = row_lut,
    })) {
        .hardware => |lease| {
            queueMiGfxFramePlan(lease, back, screenshot_requested);
            framebuffer.db_page = back;
            return;
        },
        .software => submitVideoBuffer(back, screenshot_requested),
        .failed => return,
    }
}

/// Shows volume level for one second.
pub fn notifyVolumeChange(level: u8) void {
    osd_state.osd_level = level;
    osd.triggerOsd(.volume, level, 0, 1_000_000_000, @as(i64, @intCast(nowNs())));
}

/// Shows active disc for one second.
pub fn notifyDiscSwap(disc_num: u8) void {
    osd_state.disc_osd_disc_num = disc_num;
    osd.triggerOsd(.disc, 0, disc_num, 1_000_000_000, @as(i64, @intCast(nowNs())));
}

/// Shows brightness level for one second.
pub fn notifyBrightnessChange(level: u8) void {
    osd_state.brt_osd_level = level;
    osd.triggerOsd(.brightness, level, 0, 1_000_000_000, @as(i64, @intCast(nowNs())));
}

/// Shows the hints OSD without timeout.
pub fn notifyHintOsd() void {
    osd.triggerOsd(.hints, 0, 0, 0, @as(i64, @intCast(nowNs())));
}

/// Shows idle warning for ten seconds.
pub fn notifyIdleWarning() void {
    osd.triggerOsd(.warning, 10, 0, 10_000_000_000, @as(i64, @intCast(nowNs())));
}

/// Dismisses the visible idle warning.
pub fn dismissIdleWarning() void {
    if (osd.active_osd == .warning and osd.anim_state == .visible) {
        osd.startDismissal(@as(i64, @intCast(nowNs())));
    }
}

/// Updates OSD colors using packed values.
pub fn setOsdThemeColours(bg: u32, fg: u32, accent: u32) void {
    const changed = framebuffer.g_osd_bg != bg or framebuffer.g_osd_fg != fg or framebuffer.g_osd_accent != accent;
    framebuffer.g_osd_bg = bg;
    framebuffer.g_osd_fg = fg;
    framebuffer.g_osd_accent = accent;
    if (changed) osd.invalidateThemeTiles();
}

test "OSD theme update stores accent and invalidates changed tile colours" {
    const old_bg = framebuffer.g_osd_bg;
    const old_fg = framebuffer.g_osd_fg;
    const old_accent = framebuffer.g_osd_accent;
    const old_card_ready = osd.card_tile_ready;
    const old_ff_ready = osd.ff_badge_tile_ready;
    const old_hints_ready = osd.hints_card_tile_ready;
    const old_settings_ready = osd.settings_card_tile_ready;
    const old_strip_ready = osd.strip_tile_ready;
    defer {
        framebuffer.g_osd_bg = old_bg;
        framebuffer.g_osd_fg = old_fg;
        framebuffer.g_osd_accent = old_accent;
        osd.card_tile_ready = old_card_ready;
        osd.ff_badge_tile_ready = old_ff_ready;
        osd.hints_card_tile_ready = old_hints_ready;
        osd.settings_card_tile_ready = old_settings_ready;
        osd.strip_tile_ready = old_strip_ready;
    }

    osd.card_tile_ready = true;
    osd.ff_badge_tile_ready = true;
    osd.hints_card_tile_ready = true;
    osd.settings_card_tile_ready = true;
    osd.strip_tile_ready = true;
    setOsdThemeColours(0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expectEqual(@as(u32, 0xffe94560), framebuffer.g_osd_accent);
    try std.testing.expect(!osd.card_tile_ready);
    try std.testing.expect(!osd.ff_badge_tile_ready);
    try std.testing.expect(!osd.hints_card_tile_ready);
    try std.testing.expect(!osd.settings_card_tile_ready);
    try std.testing.expect(!osd.strip_tile_ready);
}

test "settings card compositor centers and clears its independent bounds" {
    try std.testing.expectEqual(@as(u32, 400), osd.SETTINGS_CARD_TILE_W);
    try std.testing.expectEqual(@as(u32, 224), osd.SETTINGS_CARD_TILE_H);
    try std.testing.expectEqual(
        (device.config.screen_width - osd.SETTINGS_CARD_TILE_W) / 2,
        SETTINGS_CARD_X_LOGICAL,
    );
    try std.testing.expect(SETTINGS_CARD_X_LOGICAL != CARD_X_LOGICAL);
}

/// Advances active OSD animation state.
pub fn renderBrightnessOsdIfActive() void {
    renderOsdAnimState();
}

/// Advances OSD animation once per frame.
pub fn renderOsdAnimState() void {
    const now_ns = nowNs();

    const now_frame = now_ns / 16_666_667;
    if (now_frame == osd_state.osd_anim_last_frame) return;
    osd_state.osd_anim_last_frame = now_frame;

    const prev_anim_state = osd.anim_state;
    const dismissed_type = osd.active_osd;
    osd.updateAnimState(@as(i64, @intCast(now_ns)));

    if (prev_anim_state == .dismissing and osd.anim_state == .idle) {
        osd_state.osd_clear_frames = 3;
        osd_state.osd_clear_type = dismissed_type;
    }

    if (osd_state.osd_clear_frames > 0) osd_state.osd_clear_frames -= 1;
}

/// Advances the active OSD animation.
pub fn renderOsdIfActive() void {
    renderOsdAnimState();
}

/// Advances the disc OSD animation.
pub fn renderDiscOsdIfActive() void {
    renderOsdAnimState();
}

/// Composites and submits the settings frame.
pub fn compositeAndSubmitSettingsFrame() void {
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    const screenshot_pending = dev_screenshot.pending();
    if (osd_state.raw_snapshot_state != .ready or osd_state.raw_core_w == 0 or osd_state.raw_core_h == 0 or
        osd_state.raw_core_pitch == 0) return;

    const frame = SoftwareFrame{
        .bytes = @ptrCast(@alignCast(&osd_state.raw_core_buf)),
        .width = osd_state.raw_core_w,
        .height = osd_state.raw_core_h,
        .pitch = osd_state.raw_core_pitch,
        .bytes_per_pixel = if (osd_state.raw_core_format == .rgb565) 2 else 4,
        .format = osd_state.raw_core_format,
    };
    if (!validateSoftwareFrameSpan(frame, osd_state.raw_core_buf.len)) return;
    const draw_w: u32 = if (scale_state.scale_ready) scale_state.scale_draw_w else @min(frame.width, @as(u32, device.config.screen_width));
    const draw_h: u32 = if (scale_state.scale_ready) scale_state.scale_draw_h else @min(frame.height, @as(u32, device.config.screen_height));
    const x_offset: u32 = if (scale_state.scale_ready) scale_state.scale_x_off else (device.config.screen_width - draw_w) / 2;
    const y_offset: u32 = if (scale_state.scale_ready) scale_state.scale_y_off else (device.config.screen_height - draw_h) / 2;
    const safe_w = @min(draw_w, @as(u32, device.config.screen_width) -| x_offset);
    const safe_h = @min(draw_h, @as(u32, device.config.screen_height) -| y_offset);

    var fallback_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var fallback_row_lut: [device.config.screen_height]u32 = undefined;
    var col_lut_rev: []const u32 = undefined;
    var row_lut: []const u32 = undefined;
    if (scale_state.scale_ready) {
        col_lut_rev = scale_state.col_lut_rev[0..];
        row_lut = scale_state.row_lut[0..];
    } else {
        if (!fillNeonFallbackLuts(&fallback_col_lut_rev, &fallback_row_lut, frame.width, frame.height, safe_w, safe_h)) return;
        col_lut_rev = fallback_col_lut_rev[0..];
        row_lut = fallback_row_lut[0..];
    }

    framebuffer.blit_thread.waitUntilPageAvailable(back);
    switch (selectMiGfxPlanOrRenderNeonFallback(
        tryBuildSettingsMiGfxFramePlan(back, col_lut_rev, row_lut),
        back,
        frame,
        .{
            .x_offset = x_offset,
            .y_offset = y_offset,
            .draw_w = safe_w,
            .draw_h = safe_h,
            .col_lut_rev = col_lut_rev,
            .row_lut = row_lut,
        },
    )) {
        .hardware => |lease| {
            queueMiGfxFramePlan(lease, back, screenshot_pending);
            framebuffer.db_page = back;
        },
        .software => submitVideoBuffer(back, screenshot_pending),
        .failed => {},
    }
}

test "settings software fallback consumes pending development screenshots" {
    const old_active_osd = osd.active_osd;
    const old_anim_state = osd.anim_state;
    const old_anim_t = osd.anim_t;
    const old_settings_tile_ready = osd.settings_card_tile_ready;
    const old_io = framebuffer.g_io;
    const old_allocator = framebuffer.g_allocator;
    defer {
        osd.active_osd = old_active_osd;
        osd.anim_state = old_anim_state;
        osd.anim_t = old_anim_t;
        osd.settings_card_tile_ready = old_settings_tile_ready;
        framebuffer.g_io = old_io;
        framebuffer.g_allocator = old_allocator;
    }

    resetState();
    ff.resetState();
    defer {
        resetState();
        ff.resetState();
        dev_screenshot.complete();
    }

    framebuffer.g_io = std.testing.io;
    framebuffer.g_allocator = std.testing.allocator;
    osd.active_osd = .settings;
    osd.anim_state = .held_visible;
    osd.anim_t = 1.0;
    if (!osd.settings_card_tile_ready) {
        @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0x10, .g = 0x20, .r = 0x30, .a = 0xff });
        osd.settings_card_tile_ready = true;
    }

    dev_screenshot.request();
    compositeAndSubmitSettingsFrame();

    try std.testing.expect(dev_screenshot.pending());
}

test "settings XRGB retained snapshots build a centered animated card plan" {
    const old_active_osd = osd.active_osd;
    const old_anim_state = osd.anim_state;
    const old_anim_t = osd.anim_t;
    const old_settings_tile_ready = osd.settings_card_tile_ready;
    defer {
        osd.active_osd = old_active_osd;
        osd.anim_state = old_anim_state;
        osd.anim_t = old_anim_t;
        osd.settings_card_tile_ready = old_settings_tile_ready;
    }

    osd.active_osd = .settings;
    osd.anim_state = .held_visible;
    osd.anim_t = 0.5;
    osd.settings_card_tile_ready = true;
    const tile = activeMiGfxOsdTile() orelse return error.ExpectedSettingsTile;
    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};

    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 56,
            .y_offset = 40,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = 1280, .used_bytes = 307200 },
            .osd_source = .{ .kind = .osd, .padd = 0, .width = osd.SETTINGS_CARD_TILE_W, .height = osd.SETTINGS_CARD_TILE_H, .stride_bytes = 3008, .used_bytes = osd.SETTINGS_CARD_TILE_H * 3008 },
            .osd_tile = tile,
        },
    ));

    try std.testing.expectEqual(@as(u8, 3), lease.plan.op_count);
    try std.testing.expectEqual(@as(u32, osd.SETTINGS_CARD_TILE_W), lease.plan.ops[2].blend.dst_w);
    try std.testing.expectEqual(@as(u32, osd.SETTINGS_CARD_TILE_H), lease.plan.ops[2].blend.dst_h);
    try std.testing.expectEqual(@as(u32, device.config.screen_width - tile.logical_x - tile.width), lease.plan.ops[2].blend.dst_x);
    try std.testing.expectEqual(@as(u32, device.config.screen_height - tile.logical_y - tile.height), lease.plan.ops[2].blend.dst_y);
}

test "invalid retained settings snapshots select the software preview" {
    resetState();
    defer resetState();

    scale_state.scale_ready = true;
    scale_state.scale_draw_w = 2;
    scale_state.scale_draw_h = 2;
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_w = 2;
    osd_state.raw_core_h = 2;
    osd_state.raw_core_pitch = 1;

    try std.testing.expect(tryBuildSettingsMiGfxFramePlan(0, &.{}, &.{}) == null);
}

fn renderSqueezeFrame(t: f32) void {
    const center_y = device.config.screen_height / 2;
    const eased = easeOutCubic(t);
    const scale = @max(1.0 - eased, 0.01);
    const dest = &framebuffer.pixel_bufs[0];
    const row_stride = device.config.screen_width * 4;
    const amp: f32 = 1.0 + (1.0 - scale) * 3.0;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(i32, @intCast(y)) - @as(i32, @intCast(center_y));

        const source_y_f = @as(f32, @floatFromInt(center_y)) + @as(f32, @floatFromInt(dy)) / scale;
        const dest_row = @as(u32, y) * row_stride;

        if (source_y_f < 0.0 or source_y_f >= @as(f32, @floatFromInt(device.config.screen_height))) {
            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }

        const row_floor = @as(u32, @intFromFloat(@floor(source_y_f)));
        const frac = source_y_f - @floor(source_y_f);
        const row_ceil = @min(row_floor + 1, device.config.screen_height - 1);
        const src_floor_row = row_floor * row_stride;
        const src_ceil_row = row_ceil * row_stride;

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {
            const b_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 0]);
            const g_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 1]);
            const r_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 2]);
            const b_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 0]);
            const g_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 1]);
            const r_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 2]);
            const a = framebuffer.anim_source[src_floor_row + x + 3];

            const b_lerp = @as(f32, @floatFromInt(b_f)) * (1.0 - frac) + @as(f32, @floatFromInt(b_c)) * frac;
            const g_lerp = @as(f32, @floatFromInt(g_f)) * (1.0 - frac) + @as(f32, @floatFromInt(g_c)) * frac;
            const r_lerp = @as(f32, @floatFromInt(r_f)) * (1.0 - frac) + @as(f32, @floatFromInt(r_c)) * frac;

            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(b_lerp * amp)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(g_lerp * amp)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(r_lerp * amp)), 255)));
            dest[dest_row + x + 3] = a;
        }
    }
}

fn renderFadeFrame(t: f32) void {
    const center_y = device.config.screen_height / 2;
    const eased = easeInCubic(t);
    const brightness: f32 = 1.0 - eased;
    const spread: f32 = 2.0 + eased * 2.0;
    const dest = &framebuffer.pixel_bufs[0];
    const row_stride = device.config.screen_width * 4;

    const center_row = @as(u32, center_y) * row_stride;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(f32, @floatFromInt(@as(i32, @intCast(y)) - @as(i32, @intCast(center_y))));
        const weight = std.math.exp(-((dy * dy) / (2.0 * spread * spread)));
        const effective_brightness = brightness * weight;
        const dest_row = @as(u32, y) * row_stride;

        if (effective_brightness < 0.01) {
            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {
            const b = @as(u32, framebuffer.anim_source[center_row + x + 0]);
            const g = @as(u32, framebuffer.anim_source[center_row + x + 1]);
            const r = @as(u32, framebuffer.anim_source[center_row + x + 2]);
            const v = effective_brightness;
            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(b)) * v)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(g)) * v)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(r)) * v)), 255)));
            dest[dest_row + x + 3] = 0xFF;
        }
    }
}

/// Runs the timed CRT shutdown transition.
pub fn renderCrtShutdown() void {
    if (framebuffer.fb_fd < 0) return;

    if (framebuffer.db_enabled) {
        framebuffer.blit_thread.drainAndStop();
        framebuffer.db_enabled = false;
    }

    if (!copyDisplayedMappedPageToAnimSource()) {
        @memcpy(&framebuffer.anim_source, &framebuffer.pixel_bufs[framebuffer.db_page]);
    }

    const t0 = nowNs();
    const SQUEEZE_NS: u64 = 300_000_000;
    while (true) {
        const elapsed = nowNs() - t0;
        if (elapsed >= SQUEEZE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(SQUEEZE_NS));
        renderSqueezeFrame(t);
        presentFrame();
    }

    const fade_t0 = nowNs();
    const FADE_NS: u64 = 200_000_000;
    while (true) {
        const elapsed = nowNs() - fade_t0;
        if (elapsed >= FADE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(FADE_NS));
        renderFadeFrame(t);
        presentFrame();
    }

    @memset(&framebuffer.pixel_bufs[0], 0);
    presentFrame();
}

test "signal shutdown records video lifecycle and preserves the CRT direct path" {
    const Event = enum { stop_worker, core_teardown, save_core_frame, render_crt_shutdown, release_buffers };
    const Spy = struct {
        var events: [8]Event = undefined;
        var event_count: usize = 0;
        var video_refresh_calls: usize = 0;
        var mi_gfx_plan_calls: usize = 0;

        pub fn reset() void {
            event_count = 0;
            video_refresh_calls = 0;
            mi_gfx_plan_calls = 0;
        }

        pub fn record(event: Event) void {
            events[event_count] = event;
            event_count += 1;
        }

        pub fn stopMmaWorker() void {
            record(.stop_worker);
        }

        pub fn saveSaveStateFrame(_: [:0]const u8) void {
            record(.save_core_frame);
        }

        pub fn removeScreenshot(_: [:0]const u8) void {}

        pub fn renderCrtShutdown() void {
            record(.render_crt_shutdown);
        }

        pub fn releaseMmaBuffers() void {
            record(.release_buffers);
        }

        pub fn videoRefreshCallback() void {
            video_refresh_calls += 1;
        }

        pub fn tryBuildMiGfxFramePlan() void {
            mi_gfx_plan_calls += 1;
        }
    };
    const Middle = struct {
        pub fn run(_: *@This()) void {
            Spy.record(.core_teardown);
        }

        pub fn stateSaved(_: *const @This()) bool {
            return true;
        }
    };

    Spy.reset();
    var middle = Middle{};
    shutdown_lifecycle.runShutdownVideoLifecycle(Spy, false, true, "shutdown.screenshot", &middle);

    try std.testing.expectEqual(@as(usize, 5), Spy.event_count);
    try std.testing.expectEqualSlices(Event, &[_]Event{
        .stop_worker,
        .core_teardown,
        .save_core_frame,
        .render_crt_shutdown,
        .release_buffers,
    }, Spy.events[0..Spy.event_count]);
    try std.testing.expectEqual(@as(usize, 0), Spy.video_refresh_calls);
    try std.testing.expectEqual(@as(usize, 0), Spy.mi_gfx_plan_calls);
}

test "shutdown screenshot boundary observes drained worker output" {
    const Worker = struct {
        var blit: fb_mod.BlitThread = .{};
        var first_started = std.atomic.Value(bool).init(false);
        var first_release = std.atomic.Value(bool).init(false);
        var queued_submits: u32 = 0;
        var frame_save_saw_queued_frame: bool = false;

        fn firstPlan(_: *anyopaque, _: u64) callconv(.c) i32 {
            first_started.store(true, .release);
            while (!first_release.load(.acquire)) std.atomic.spinLoopHint();
            return 0;
        }

        fn queuedPlan(_: *anyopaque, _: u64) callconv(.c) i32 {
            queued_submits += 1;
            return 0;
        }

        pub fn stopMmaWorker() void {
            first_release.store(true, .release);
            blit.stop();
        }

        pub fn saveSaveStateFrame(_: [:0]const u8) void {
            frame_save_saw_queued_frame = queued_submits == 1;
        }
        pub fn removeScreenshot(_: [:0]const u8) void {}

        pub fn renderCrtShutdown() void {}
        pub fn releaseMmaBuffers() void {}
    };
    const Middle = struct {
        pub fn run(_: *@This()) void {}

        pub fn stateSaved(_: *const @This()) bool {
            return true;
        }
    };

    Worker.first_started.store(false, .release);
    Worker.first_release.store(false, .release);
    Worker.queued_submits = 0;
    Worker.frame_save_saw_queued_frame = false;
    defer {
        Worker.first_release.store(true, .release);
        Worker.blit.stop();
    }

    var info: fb_mod.FbVarScreenInfo = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = 1;
    try std.testing.expect(Worker.blit.start(-1, info, std.testing.io));
    Worker.blit.submit(0, .{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = 1,
        .gfx_submit_plan = Worker.firstPlan,
        .gfx_context = @ptrCast(&Worker.first_started),
    });
    while (!Worker.first_started.load(.acquire)) std.atomic.spinLoopHint();
    Worker.blit.submit(1, .{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = 1,
        .gfx_submit_plan = Worker.queuedPlan,
        .gfx_context = @ptrCast(&Worker.queued_submits),
    });

    var middle = Middle{};
    shutdown_lifecycle.runShutdownVideoLifecycle(Worker, true, false, "shutdown.screenshot", &middle);

    try std.testing.expect(Worker.frame_save_saw_queued_frame);
}

test "CRT shutdown source prefers the displayed mapped page" {
    const old_active = mi_gfx_active.load(.acquire);
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_db_page = framebuffer.db_page;
    const old_active_pages = framebuffer.active_pages;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    const old_var_info = framebuffer.db_var_info;
    const old_now_ns = test_now_ns;
    const old_now_ns_sequence = test_now_ns_sequence;
    const old_now_ns_sequence_index = test_now_ns_sequence_index;
    defer {
        mi_gfx_active.store(old_active, .release);
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.db_page = old_db_page;
        framebuffer.active_pages = old_active_pages;
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info = old_var_info;
        test_now_ns = old_now_ns;
        test_now_ns_sequence = old_now_ns_sequence;
        test_now_ns_sequence_index = old_now_ns_sequence_index;
    }

    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = row_bytes + 8;
    const page_stride = line_length * device.config.screen_height + 32;
    const mapped = try std.testing.allocator.alloc(u8, page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    @memset(mapped, 0xa5);
    @memset(&framebuffer.pixel_bufs[1], 0x11);

    const displayed_page_offset = page_stride;
    const displayed_first = displayed_page_offset;
    const displayed_last = displayed_page_offset + (device.config.screen_height - 1) * line_length;
    mapped[displayed_first + 0] = 0x10;
    mapped[displayed_first + 1] = 0x20;
    mapped[displayed_first + 2] = 0x30;
    mapped[displayed_first + 3] = 0xff;
    mapped[displayed_last + 0] = 0x40;
    mapped[displayed_last + 1] = 0x50;
    mapped[displayed_last + 2] = 0x60;
    mapped[displayed_last + 3] = 0xff;

    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.db_page = 1;
    framebuffer.active_pages = NUM_PAGES;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;
    framebuffer.fb_line_length = @intCast(line_length);
    framebuffer.db_var_info.yres = device.config.screen_height;
    framebuffer.db_var_info.yres_virtual = device.config.screen_height;
    mi_gfx_active.store(false, .release);
    test_now_ns_sequence = &[_]u64{ 0, 300_000_000, 300_000_000, 500_000_000 };
    test_now_ns_sequence_index = 0;

    renderCrtShutdown();

    try std.testing.expectEqualSlices(u8, mapped[displayed_first..][0..row_bytes], framebuffer.anim_source[0..row_bytes]);
    try std.testing.expectEqualSlices(
        u8,
        mapped[displayed_last..][0..row_bytes],
        framebuffer.anim_source[(device.config.screen_height - 1) * row_bytes ..][0..row_bytes],
    );
}

test "CRT shutdown keeps direct presentation outside the normal video path" {
    const source = @embedFile("video.zig");
    const render_start = std.mem.indexOf(u8, source, "pub fn renderCrtShutdown() void {") orelse return error.TestUnexpectedResult;
    const render_end = std.mem.indexOfPos(u8, source, render_start, "test \"signal shutdown records video lifecycle") orelse return error.TestUnexpectedResult;
    const render_body = source[render_start..render_end];

    try std.testing.expect(std.mem.indexOf(u8, render_body, "presentFrame();") != null);
    try std.testing.expect(std.mem.indexOf(u8, render_body, "videoRefreshCallback") == null);
    try std.testing.expect(std.mem.indexOf(u8, render_body, "tryBuildMiGfxFramePlan") == null);
    try std.testing.expect(std.mem.indexOf(u8, render_body, "buildMiGfxFramePlan") == null);
}
