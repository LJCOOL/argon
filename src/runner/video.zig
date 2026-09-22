//! Streams core frames and composes video.

const std = @import("std");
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
const blur = @import("blur");
const atlas = @import("atlas");
const ff = @import("ff.zig");
const mi_gfx = @import("mi_gfx.zig");
const video_state = @import("video_state.zig");
const display_effect = @import("display_effect");
const scale_mod = @import("scale.zig");
const scale_xrgb = @import("scale_xrgb");
const video_osd = @import("video_osd.zig");
const transition = @import("transition.zig");

const framebuffer = &video_state.framebuffer;
const scale_state = &video_state.scale;
const osd_state = &video_state.osd_state;
const OverlaySpan = video_state.OverlaySpan;

var mi_gfx_active = std.atomic.Value(bool).init(false);
var mi_gfx_ds_enabled = false;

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
/// Accumulates mapped-page clean-frame work in nanoseconds.
pub var clean_frame_ns_total: u64 = 0;
/// Accumulates viewport clear time in nanoseconds.
pub var viewport_clear_ns_total: u64 = 0;
/// Accumulates overlay composition time in nanoseconds.
pub var overlay_ns_total: u64 = 0;
/// Accumulates OSD composition time in nanoseconds.
pub var osd_ns_total: u64 = 0;
/// Accumulates framebuffer submission time in nanoseconds.
pub var submission_ns_total: u64 = 0;

const NUM_PAGES: u32 = 3;

const buf_size: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
const buf_size_pixels: usize = buf_size / @sizeOf(z2d.pixel.ARGB);

const screenshot_buf_size: usize = device.config.screen_width * device.config.screen_height * 2;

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

inline fn rgb565ToBgra(px16: u16) u32 {
    const r5: u32 = (px16 >> 11) & 0x1F;
    const g6: u32 = (px16 >> 5) & 0x3F;
    const b5: u32 = px16 & 0x1F;

    const r: u32 = (r5 << 3) | (r5 >> 2);
    const g: u32 = (g6 << 2) | (g6 >> 4);
    const b: u32 = (b5 << 3) | (b5 >> 2);
    return b | (g << 8) | (r << 16) | (@as(u32, 0xFF) << 24);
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
            };
            span_index += 1;
        }
    }

    return .{ .spans = spans, .pixels = pixels };
}

fn releaseOverlay(allocator: std.mem.Allocator) void {
    if (framebuffer.overlay_spans) |spans| {
        allocator.free(spans);
        framebuffer.overlay_spans = null;
    }
    if (framebuffer.overlay_pixels) |pixels| {
        allocator.free(pixels);
        framebuffer.overlay_pixels = null;
    }
}

fn compositeOverlaySpans(destination: []align(1) u32, overlay: OverlayData) void {
    var source_offset: usize = 0;
    for (overlay.spans) |span| {
        const destination_offset: usize = span.dst_offset;
        const len: usize = span.len;
        @memcpy(destination[destination_offset..][0..len], overlay.pixels[source_offset..][0..len]);
        source_offset += len;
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

fn stageNeonCoreFrame(destination: []u32, input: NeonCoreInput) bool {
    const bytes_per_pixel: usize = switch (input.format) {
        libretro.RETRO_PIXEL_FORMAT_RGB565 => 2,
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => 4,
        else => return false,
    };
    if (input.frame.bytes_per_pixel != bytes_per_pixel or
        (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565 and input.frame.format != .rgb565) or
        (input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888 and input.frame.format != .xrgb8888)) return false;
    if (input.frame.width == 0 or input.frame.height == 0 or input.draw_w == 0 or input.draw_h == 0 or
        input.destination_stride < device.config.screen_width or
        input.draw_w > device.config.screen_width or input.draw_h > device.config.screen_height or
        input.x_offset > input.destination_stride or input.draw_w > input.destination_stride - input.x_offset or
        input.y_offset > device.config.screen_height or input.draw_h > device.config.screen_height - input.y_offset or
        input.col_lut_rev.len < @as(usize, input.draw_w) or input.row_lut.len < @as(usize, input.draw_h)) return false;

    const source_row_bytes = std.math.mul(usize, @as(usize, input.frame.width), bytes_per_pixel) catch return false;
    if (input.frame.pitch < source_row_bytes or input.frame.pitch % bytes_per_pixel != 0) return false;
    if (input.frame.pitch > std.math.maxInt(u32)) return false;
    _ = std.math.mul(usize, input.frame.pitch, @as(usize, input.frame.height)) catch return false;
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
    const bytes_per_pixel: usize = if (format == .xrgb8888) 4 else 2;
    const row_bytes = std.math.mul(usize, @as(usize, w), bytes_per_pixel) catch return null;
    if (pitch < row_bytes) return null;
    _ = std.math.mul(usize, pitch, @as(usize, h)) catch return null;

    return .{
        .bytes = @ptrCast(ptr),
        .width = w,
        .height = h,
        .pitch = pitch,
        .bytes_per_pixel = bytes_per_pixel,
        .format = format,
    };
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

/// Requests that the next valid software frame be retained for settings preview.
pub fn requestRawSnapshot() void {
    if (osd_state.raw_snapshot_state == .requested) return;
    clearRawSnapshot();
    osd_state.raw_snapshot_state = .requested;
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

fn fillMiGfxStaging(
    destination: [*]u16,
    destination_stride_u16: u32,
    source: [*]const u16,
    source_stride_u16: usize,
    draw_w: u32,
    safe_w: u32,
    safe_h: u32,
    col_lut: []const u32,
    row_lut: []const u32,
) void {
    if (safe_w == 0 or safe_h == 0 or safe_w > draw_w) return;
    std.debug.assert(draw_w <= col_lut.len);
    std.debug.assert(safe_h <= row_lut.len);

    var destination_row: u32 = 0;
    while (destination_row < safe_h) : (destination_row += 1) {
        const source_row = row_lut[safe_h - 1 - destination_row];
        var destination_col: u32 = 0;
        while (destination_col < safe_w) : (destination_col += 1) {
            const source_col = col_lut[draw_w - 1 - destination_col];
            destination[@as(usize, destination_row) * destination_stride_u16 + destination_col] = source[@as(usize, source_row) * source_stride_u16 + source_col];
        }
    }
}

fn fillMiGfxFrame(
    destination: [*]u16,
    destination_stride_u16: u32,
    frame_width: u32,
    frame_height: u32,
    source: [*]const u16,
    source_stride_u16: usize,
    draw_w: u32,
    x_offset: u32,
    y_offset: u32,
    safe_w: u32,
    safe_h: u32,
    col_lut: []const u32,
    row_lut: []const u32,
) void {
    if (frame_width == 0 or frame_height == 0 or destination_stride_u16 < frame_width) return;
    if (safe_w == 0 or safe_h == 0 or safe_w > draw_w) return;
    if (x_offset > frame_width or safe_w > frame_width - x_offset) return;
    if (y_offset > frame_height or safe_h > frame_height - y_offset) return;
    std.debug.assert(draw_w <= col_lut.len);
    std.debug.assert(safe_h <= row_lut.len);

    const dst_x = frame_width - x_offset - safe_w;
    const dst_y = frame_height - y_offset - safe_h;
    var destination_row: u32 = 0;
    while (destination_row < frame_height) : (destination_row += 1) {
        const destination_row_base = @as(usize, destination_row) * destination_stride_u16;
        @memset(destination[destination_row_base..][0..destination_stride_u16], 0);

        if (destination_row < dst_y or destination_row >= dst_y + safe_h) continue;

        const game_row = destination_row - dst_y;
        const source_row = row_lut[safe_h - 1 - game_row];
        var destination_col: u32 = 0;
        while (destination_col < safe_w) : (destination_col += 1) {
            const source_col = col_lut[draw_w - 1 - destination_col];
            destination[destination_row_base + dst_x + destination_col] = source[@as(usize, source_row) * source_stride_u16 + source_col];
        }
    }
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

fn fillMiGfxArgb8888Frame(
    destination: [*]u32,
    destination_stride_u32: u32,
    source: [*]const u32,
    source_stride_u32: usize,
    width: u32,
    height: u32,
) void {
    if (width == 0 or height == 0 or destination_stride_u32 < width or source_stride_u32 < width) return;

    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const destination_row_base = @as(usize, row) * @as(usize, destination_stride_u32);
        const source_row_base = @as(usize, row) * source_stride_u32;
        var col: u32 = 0;
        while (col < width) : (col += 1) {
            destination[destination_row_base + col] = source[source_row_base + col] | 0xff000000;
        }
    }
}

fn stageMiGfxXrgb8888Frame(
    destination: [*]u32,
    destination_stride_u32: u32,
    source: [*]const u32,
    source_stride_u32: usize,
    source_width: u32,
    source_height: u32,
    draw_w: u32,
    x_offset: u32,
    y_offset: u32,
    safe_w: u32,
    safe_h: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
) bool {
    if (source_width == 0 or source_height == 0 or source_width > device.config.screen_width or
        source_height > device.config.screen_height or destination_stride_u32 < device.config.screen_width or
        source_stride_u32 < source_width or draw_w == 0 or draw_w > device.config.screen_width or
        safe_w == 0 or safe_w > draw_w or safe_h == 0 or safe_h > device.config.screen_height or
        col_lut_rev.len < @as(usize, draw_w) or row_lut.len < @as(usize, safe_h) or
        x_offset > device.config.screen_width or safe_w > device.config.screen_width - x_offset or
        y_offset > device.config.screen_height or safe_h > device.config.screen_height - y_offset)
    {
        return false;
    }

    var bounded_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var bounded_row_lut: [device.config.screen_height]u32 = undefined;
    var col: u32 = 0;
    while (col < draw_w) : (col += 1) {
        bounded_col_lut_rev[col] = @min(col_lut_rev[col], source_width - 1);
    }
    var row: u32 = 0;
    while (row < safe_h) : (row += 1) {
        bounded_row_lut[row] = @min(row_lut[row], source_height - 1);
    }

    c_neon.scale_neon_xrgb8888_to_bgra32(
        source,
        @intCast(source_stride_u32),
        destination,
        device.config.screen_width,
        device.config.screen_height,
        safe_w,
        safe_h,
        bounded_col_lut_rev[0..safe_w].ptr,
        bounded_row_lut[0..safe_h].ptr,
        device.config.screen_width - x_offset - safe_w,
        y_offset,
    );
    return true;
}

const MiGfxFrameInfo = struct {
    hardware_available: bool,
    present_ready: bool,
    pixel_format: u32,
    scale_ready: bool,
    draw_w: u32,
    draw_h: u32,
    safe_w: u32,
    safe_h: u32,
    xrgb_source_enabled: bool = false,
    clear_source_available: bool = false,
    overlay_layer_available: bool = false,
    osd_layer_available: bool = false,
    badge_layer_available: bool = false,
    source_width: ?u32 = null,
    source_height: ?u32 = null,
    screenshot_pending: bool = false,
    overlay_active: bool,
    effect_active: bool,
    lcd_effect_active: bool = false,
    scanline_mask_available: bool = true,
    lcd_mask_available: bool = true,
    osd_active: bool,
    osd_cleanup_pending: bool,
    fast_forward_active: bool,
};

fn miGfxDsPathEnabled(value: ?[]const u8) bool {
    return if (value) |text| !std.mem.eql(u8, text, "0") else true;
}

fn miGfxXrgbSourceFitsStaging(width: u32, height: u32) bool {
    return width > 0 and height > 0 and
        width <= device.config.screen_width and height <= device.config.screen_height;
}

fn miGfxFrameEligible(info: MiGfxFrameInfo) bool {
    const format_supported = info.pixel_format == libretro.RETRO_PIXEL_FORMAT_RGB565 or
        (info.pixel_format == libretro.RETRO_PIXEL_FORMAT_XRGB8888 and info.xrgb_source_enabled);
    const effect_ready = if (!info.effect_active)
        true
    else if (info.lcd_effect_active)
        info.lcd_mask_available
    else
        info.scanline_mask_available;
    const source_fits_staging = if (info.pixel_format == libretro.RETRO_PIXEL_FORMAT_XRGB8888 and
        info.source_width != null and info.source_height != null)
        miGfxXrgbSourceFitsStaging(info.source_width.?, info.source_height.?)
    else
        true;
    return info.hardware_available and info.present_ready and
        format_supported and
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
    if (width == 0 or height == 0 or width > device.config.screen_width or height > 272) return false;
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

fn prepareMiGfxOverlayLayer() bool {
    const destination = mi_gfx.layerBytes(.overlay) orelse return false;
    const spans = framebuffer.overlay_spans;
    if (spans == null or spans.?.len == 0) {
        @memset(destination, 0);
        return true;
    }
    const pixels = framebuffer.overlay_pixels orelse return false;
    return copyMiGfxOverlayLayer(destination, spans.?, pixels);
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

fn stageSettingsMiGfxArgb8888Frame(
    destination: [*]u32,
    destination_stride_u32: u32,
    source: [*]const u32,
    source_stride_u32: usize,
    width: u32,
    height: u32,
) bool {
    if (width == 0 or height == 0 or width > device.config.screen_width or height > device.config.screen_height or
        destination_stride_u32 < width or source_stride_u32 < width)
    {
        return false;
    }
    fillMiGfxArgb8888Frame(destination, destination_stride_u32, source, source_stride_u32, width, height);
    return true;
}

fn stageSettingsMiGfxRgb565Frame(
    destination: [*]u16,
    destination_stride_u16: u32,
    source: [*]const u16,
    source_stride_u16: usize,
    source_width: u32,
    source_height: u32,
    draw_w: u32,
    x_offset: u32,
    y_offset: u32,
    safe_w: u32,
    safe_h: u32,
    col_lut_rev: []const u32,
    row_lut: []const u32,
) bool {
    if (source_width == 0 or source_height == 0 or source_width > device.config.screen_width or
        source_height > device.config.screen_height or destination_stride_u16 < device.config.screen_width or
        source_stride_u16 < source_width or draw_w == 0 or draw_w > device.config.screen_width or safe_w == 0 or
        safe_w > draw_w or safe_h == 0 or safe_h > device.config.screen_height or
        col_lut_rev.len < @as(usize, draw_w) or row_lut.len < @as(usize, safe_h) or
        x_offset > device.config.screen_width or safe_w > device.config.screen_width - x_offset or
        y_offset > device.config.screen_height or safe_h > device.config.screen_height - y_offset)
    {
        return false;
    }

    var bounded_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var bounded_row_lut: [device.config.screen_height]u32 = undefined;
    var col: u32 = 0;
    while (col < draw_w) : (col += 1) {
        bounded_col_lut_rev[col] = @min(col_lut_rev[col], source_width - 1);
    }
    var row: u32 = 0;
    while (row < safe_h) : (row += 1) {
        bounded_row_lut[row] = @min(row_lut[row], source_height - 1);
    }

    fillMiGfxFrame(
        destination,
        destination_stride_u16,
        device.config.screen_width,
        device.config.screen_height,
        source,
        source_stride_u16,
        draw_w,
        x_offset,
        y_offset,
        safe_w,
        safe_h,
        bounded_col_lut_rev[0..draw_w],
        bounded_row_lut[0..safe_h],
    );
    return true;
}

fn buildSettingsMiGfxFramePlan(
    lease: *mi_gfx.FrameLease,
    input: MiGfxFrameInput,
    resources: MiGfxPlanResources,
) bool {
    return buildMiGfxFramePlan(lease, input, resources);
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

    const is_xrgb = input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const destination = miGfxDestinationRect(input.x_offset, input.y_offset, input.safe_w, input.safe_h);
    if (is_xrgb) {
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
    } else if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565) {
        if (!mi_gfx.isValidBlit(core_source.width, core_source.height, core_source.stride_bytes, 0, 0, device.config.screen_width, device.config.screen_height)) return false;
        if (!lease.plan.append(.{ .primary = .{
            .source = core_source,
            .format = .rgb565,
            .dst_x = 0,
            .dst_y = 0,
            .dst_w = device.config.screen_width,
            .dst_h = device.config.screen_height,
            .rotation = .none,
        } })) return false;
    } else return false;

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

const MiGfxFenceContext = struct {
    page: u32 = 0,
    capture_screenshot: bool = false,
};

var mi_gfx_fence_context: MiGfxFenceContext = .{};

fn hardwareCaptureSurface(page: u32) ?z2d.Surface {
    const mapped = framebuffer.mmap_ptr orelse return null;
    if (page >= video_state.NUM_PAGES) return null;
    if (framebuffer.mmap_page_stride < buf_size) return null;
    const page_offset = std.math.mul(usize, @as(usize, page), framebuffer.mmap_page_stride) catch return null;
    const page_end = std.math.add(usize, page_offset, buf_size) catch return null;
    if (page_end > framebuffer.mmap_size) return null;
    const mapped_bytes: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(mapped[page_offset..page_end]);
    const pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, mapped_bytes);
    return .{ .image_surface_argb = .{
        .buf = pixels,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    } };
}

fn capturePendingMiGfxFrame(context: *anyopaque) callconv(.c) void {
    const fence_context: *MiGfxFenceContext = @ptrCast(@alignCast(context));
    if (!fence_context.capture_screenshot) return;

    if (hardwareCaptureSurface(fence_context.page)) |surface| {
        dev_screenshot.capture(framebuffer.g_io, surface, .framebuffer_rotated_180) catch {
            argonrun_log.err("video: development screenshot capture failed");
            restoreMiGfxScreenshotClaim(fence_context);
            return;
        };
    } else {
        argonrun_log.err("video: development screenshot capture failed; mapped page unavailable");
        dev_screenshot.completeClaim();
        fence_context.capture_screenshot = false;
        return;
    }
    dev_screenshot.completeClaim();
    fence_context.capture_screenshot = false;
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

fn miGfxLeaseStillActive() bool {
    return mi_gfx_active.load(.acquire);
}

fn claimMiGfxScreenshotAtPlanBoundary() bool {
    return dev_screenshot.claim();
}

fn restoreMiGfxScreenshotClaim(context: *MiGfxFenceContext) void {
    if (!context.capture_screenshot) return;
    dev_screenshot.restoreClaim();
    context.capture_screenshot = false;
}

fn releaseMiGfxFramePlan(context: *anyopaque) callconv(.c) void {
    restoreMiGfxScreenshotClaim(&mi_gfx_fence_context);
    mi_gfx_fence_context = .{};
    mi_gfx.releaseFrameLease(context);
}

fn tryBuildMiGfxFramePlan(input: MiGfxFrameInput) ?*mi_gfx.FrameLease {
    if (input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888 and
        !miGfxXrgbSourceFitsStaging(input.frame.width, input.frame.height)) return null;

    const overlay_active = miGfxOverlayHasSpans();
    const osd_plan_state = activeMiGfxOsdState();
    const osd_tile = miGfxVisibleOsdTile(osd_plan_state);
    const badge_active = ff.ff_active;
    const clear_source = mi_gfx.clearSource();
    if (osd_plan_state == .unavailable) return null;

    if (!miGfxFrameEligible(.{
        .hardware_available = mi_gfx_active.load(.acquire),
        .present_ready = miGfxPresentReady(),
        .pixel_format = input.format,
        .scale_ready = scale_state.scale_ready,
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .safe_w = input.safe_w,
        .safe_h = input.safe_h,
        .xrgb_source_enabled = mi_gfx_ds_enabled,
        .clear_source_available = if (clear_source) |source| mi_gfx.isValidPlanSource(source) else false,
        .overlay_layer_available = mi_gfx.layerBytes(.overlay) != null,
        .osd_layer_available = mi_gfx.layerBytes(.osd) != null,
        .badge_layer_available = mi_gfx.layerBytes(.badge) != null,
        .source_width = input.frame.width,
        .source_height = input.frame.height,
        .screenshot_pending = dev_screenshot.pending(),
        .overlay_active = overlay_active,
        .effect_active = video_state.effect.active != .off,
        .lcd_effect_active = video_state.effect.active == .lcd,
        .scanline_mask_available = mi_gfx.scanlineMaskAvailable(),
        .lcd_mask_available = mi_gfx.lcdMaskAvailable(),
        .osd_active = miGfxOsdLayerRequired(osd_plan_state),
        .osd_cleanup_pending = osd_state.osd_clear_frames != 0,
        .fast_forward_active = badge_active,
    })) return null;

    const lease = mi_gfx.acquireFrameLease() orelse return null;
    var keep_lease = true;
    defer if (keep_lease) mi_gfx.releaseFrameLease(@ptrCast(lease));
    if (!miGfxLeaseStillActive()) return null;

    var core_source: ?mi_gfx.PlanSource = null;
    var effect_source: ?mi_gfx.PlanSource = null;

    if (input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888) {
        if (input.frame.pitch % 4 != 0 or input.frame.pitch / 4 < @as(usize, input.frame.width) or
            @intFromPtr(input.frame.bytes) % @alignOf(u32) != 0)
        {
            return null;
        }
        const stride_bytes = mi_gfx.stagingArgb8888StrideBytes(device.config.screen_width) orelse return null;
        const staging = mi_gfx.stagingPtr() orelse return null;
        const source = @as([*]const u32, @ptrCast(@alignCast(input.frame.bytes)));
        const staging_destination = @as([*]u32, @ptrCast(@alignCast(staging)));
        if (!stageMiGfxXrgb8888Frame(
            staging_destination,
            stride_bytes / 4,
            source,
            input.frame.pitch / 4,
            input.frame.width,
            input.frame.height,
            input.draw_w,
            input.x_offset,
            input.y_offset,
            input.safe_w,
            input.safe_h,
            scale_state.col_lut_rev[0..],
            scale_state.row_lut[0..],
        )) return null;
        const used_bytes = std.math.mul(u32, device.config.screen_height, stride_bytes) catch return null;
        core_source = mi_gfx.stagingSource(.argb8888, device.config.screen_width, device.config.screen_height, stride_bytes, used_bytes) orelse return null;

        switch (video_state.effect.active) {
            .off => {},
            .scanlines => {
                var mask_rows: [device.config.screen_height]u32 = undefined;
                var source_row: u32 = 0;
                while (source_row < input.frame.height) : (source_row += 1) mask_rows[source_row] = source_row;
                if (!mi_gfx.prepareScanlineMask(mask_rows[0..@as(usize, input.frame.height)])) return null;
                const mask_bytes = std.math.mul(u32, input.frame.height, mi_gfx.scanlineMaskStrideBytes() orelse return null) catch return null;
                effect_source = mi_gfx.scanlineMaskSource(input.frame.height, mask_bytes) orelse return null;
            },
            .lcd => {
                const destination = miGfxDestinationRect(input.x_offset, input.y_offset, input.safe_w, input.safe_h);
                if (!mi_gfx.prepareLcdMask(
                    destination.x,
                    destination.y,
                    input.safe_w,
                    input.safe_h,
                    scale_state.col_lut_rev[0..@as(usize, input.safe_w)],
                    scale_state.row_lut[0..@as(usize, input.safe_h)],
                    input.frame.width,
                    input.frame.height,
                    input.draw_w,
                    input.draw_h,
                    .rotate_180,
                )) return null;
                const mask_stride_bytes = mi_gfx.lcdMaskStrideBytes() orelse return null;
                const mask_bytes = std.math.mul(u32, input.safe_h, mask_stride_bytes) catch return null;
                effect_source = mi_gfx.lcdMaskSource(input.safe_w, input.safe_h, mask_bytes) orelse return null;
            },
        }
    } else if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565) {
        if (input.frame.pitch % 2 != 0 or input.frame.pitch / 2 < @as(usize, input.frame.width)) return null;
        const stride_bytes = mi_gfx.stagingStrideBytes(device.config.screen_width) orelse return null;
        const staging = mi_gfx.stagingPtr() orelse return null;
        const source = @as([*]const u16, @ptrCast(@alignCast(input.frame.bytes)));
        const destination = @as([*]u16, @ptrCast(@alignCast(staging)));
        fillMiGfxFrame(
            destination,
            stride_bytes / 2,
            device.config.screen_width,
            device.config.screen_height,
            source,
            input.frame.pitch / 2,
            input.draw_w,
            input.x_offset,
            input.y_offset,
            input.safe_w,
            input.safe_h,
            scale_state.col_lut[0..],
            scale_state.row_lut[0..],
        );
        const used_bytes = std.math.mul(u32, device.config.screen_height, stride_bytes) catch return null;
        core_source = mi_gfx.stagingSource(.rgb565, device.config.screen_width, device.config.screen_height, stride_bytes, used_bytes) orelse return null;

        switch (video_state.effect.active) {
            .off => {},
            .scanlines => {
                var mask_rows: [device.config.screen_height]u32 = undefined;
                fillMiGfxScanlineRows(mask_rows[0..], device.config.screen_height, input.y_offset, input.safe_h, scale_state.row_lut[0..]);
                if (!mi_gfx.prepareScanlineMask(mask_rows[0..device.config.screen_height])) return null;
                const mask_bytes = std.math.mul(u32, device.config.screen_height, mi_gfx.scanlineMaskStrideBytes() orelse return null) catch return null;
                effect_source = mi_gfx.scanlineMaskSource(device.config.screen_height, mask_bytes) orelse return null;
            },
            .lcd => {
                const request = miGfxRgb565LcdMaskRequest(input.x_offset, input.y_offset, input.safe_w, input.safe_h);
                if (!mi_gfx.prepareLcdMask(
                    request.dst_x,
                    request.dst_y,
                    request.dst_w,
                    request.dst_h,
                    scale_state.col_lut_rev[0..@as(usize, request.dst_w)],
                    scale_state.row_lut[0..@as(usize, request.dst_h)],
                    input.frame.width,
                    input.frame.height,
                    input.draw_w,
                    input.draw_h,
                    .none,
                )) return null;
                const mask_stride_bytes = mi_gfx.lcdMaskStrideBytes() orelse return null;
                const mask_bytes = std.math.mul(u32, device.config.screen_height, mask_stride_bytes) catch return null;
                effect_source = mi_gfx.lcdMaskSource(device.config.screen_width, device.config.screen_height, mask_bytes) orelse return null;
            },
        }
    } else return null;

    if (overlay_active and !prepareMiGfxOverlayLayer()) return null;
    if (osd_tile) |tile| if (!prepareMiGfxTileLayer(tile.pixels, tile.width, tile.height)) return null;
    if (badge_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        if (!osd.ff_badge_tile_ready or !prepareMiGfxBadgeLayer()) return null;
    }

    if (!buildMiGfxFramePlan(lease, input, .{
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
    })) return null;

    if (!miGfxLeaseStillActive()) return null;
    keep_lease = false;
    return lease;
}

fn tryBuildSettingsMiGfxFramePlan(back: u32) ?*mi_gfx.FrameLease {
    if (back >= NUM_PAGES or osd_state.raw_snapshot_state != .ready or
        osd_state.raw_core_w == 0 or osd_state.raw_core_h == 0 or osd_state.raw_core_pitch == 0 or
        !scale_state.scale_ready)
    {
        return null;
    }

    const raw_width = osd_state.raw_core_w;
    const raw_height = osd_state.raw_core_h;
    if (osd_state.raw_core_format == .xrgb8888 and !miGfxXrgbSourceFitsStaging(raw_width, raw_height)) return null;
    const bytes_per_pixel: usize = switch (osd_state.raw_core_format) {
        .xrgb8888 => 4,
        .rgb565 => 2,
    };
    if (osd_state.raw_core_pitch % bytes_per_pixel != 0 or
        osd_state.raw_core_pitch / bytes_per_pixel < raw_width)
    {
        return null;
    }
    const raw_bytes = std.math.mul(usize, osd_state.raw_core_pitch, @as(usize, raw_height)) catch return null;
    if (raw_bytes > osd_state.raw_core_buf.len) return null;

    const draw_w = scale_state.scale_draw_w;
    const draw_h = scale_state.scale_draw_h;
    const x_offset = scale_state.scale_x_off;
    const y_offset = scale_state.scale_y_off;
    const safe_w = @min(draw_w, @as(u32, device.config.screen_width) -| x_offset);
    const safe_h = @min(draw_h, @as(u32, device.config.screen_height) -| y_offset);
    const pixel_format = switch (osd_state.raw_core_format) {
        .xrgb8888 => libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .rgb565 => libretro.RETRO_PIXEL_FORMAT_RGB565,
    };
    const osd_plan_state = if (osd.active_osd == .settings) activeMiGfxOsdState() else MiGfxOsdState.inactive;
    const osd_tile = miGfxVisibleOsdTile(osd_plan_state);
    if (osd_plan_state == .unavailable) return null;
    const overlay_active = miGfxOverlayHasSpans();
    const badge_active = ff.ff_active;
    const clear_source = mi_gfx.clearSource();

    if (!miGfxFrameEligible(.{
        .hardware_available = mi_gfx_active.load(.acquire),
        .present_ready = miGfxPresentReady(),
        .pixel_format = pixel_format,
        .scale_ready = scale_state.scale_ready,
        .draw_w = draw_w,
        .draw_h = draw_h,
        .safe_w = safe_w,
        .safe_h = safe_h,
        .xrgb_source_enabled = mi_gfx_ds_enabled,
        .clear_source_available = if (clear_source) |source| mi_gfx.isValidPlanSource(source) else false,
        .overlay_layer_available = mi_gfx.layerBytes(.overlay) != null,
        .osd_layer_available = mi_gfx.layerBytes(.osd) != null,
        .badge_layer_available = mi_gfx.layerBytes(.badge) != null,
        .source_width = raw_width,
        .source_height = raw_height,
        .screenshot_pending = dev_screenshot.pending(),
        .overlay_active = overlay_active,
        .effect_active = video_state.effect.active != .off,
        .lcd_effect_active = video_state.effect.active == .lcd,
        .scanline_mask_available = mi_gfx.scanlineMaskAvailable(),
        .lcd_mask_available = mi_gfx.lcdMaskAvailable(),
        .osd_active = miGfxOsdLayerRequired(osd_plan_state),
        .osd_cleanup_pending = osd_state.osd_clear_frames != 0,
        .fast_forward_active = badge_active,
    })) return null;

    const lease = mi_gfx.acquireFrameLease() orelse return null;
    var keep_lease = true;
    defer if (keep_lease) mi_gfx.releaseFrameLease(@ptrCast(lease));
    if (!miGfxLeaseStillActive()) return null;

    const input = MiGfxFrameInput{
        .frame = .{
            .bytes = @ptrCast(@alignCast(&osd_state.raw_core_buf)),
            .width = raw_width,
            .height = raw_height,
            .pitch = osd_state.raw_core_pitch,
            .bytes_per_pixel = bytes_per_pixel,
            .format = osd_state.raw_core_format,
        },
        .back = back,
        .format = pixel_format,
        .x_offset = x_offset,
        .y_offset = y_offset,
        .draw_w = draw_w,
        .draw_h = draw_h,
        .safe_w = safe_w,
        .safe_h = safe_h,
    };

    var core_source: ?mi_gfx.PlanSource = null;
    var effect_source: ?mi_gfx.PlanSource = null;
    var bounded_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var bounded_row_lut: [device.config.screen_height]u32 = undefined;

    switch (osd_state.raw_core_format) {
        .xrgb8888 => {
            if (osd_state.raw_core_pitch % 4 != 0) return null;
            const stride_bytes = mi_gfx.stagingArgb8888StrideBytes(device.config.screen_width) orelse return null;
            const staging = mi_gfx.stagingPtr() orelse return null;
            const source = @as([*]const u32, @ptrCast(@alignCast(&osd_state.raw_core_buf)));
            const staging_destination = @as([*]u32, @ptrCast(@alignCast(staging)));
            if (!stageMiGfxXrgb8888Frame(
                staging_destination,
                stride_bytes / @sizeOf(u32),
                source,
                osd_state.raw_core_pitch / @sizeOf(u32),
                raw_width,
                raw_height,
                draw_w,
                x_offset,
                y_offset,
                safe_w,
                safe_h,
                scale_state.col_lut_rev[0..],
                scale_state.row_lut[0..],
            )) return null;
            const used_bytes = std.math.mul(u32, device.config.screen_height, stride_bytes) catch return null;
            core_source = mi_gfx.stagingSource(.argb8888, device.config.screen_width, device.config.screen_height, stride_bytes, used_bytes) orelse return null;

            switch (video_state.effect.active) {
                .off => {},
                .scanlines => {
                    var mask_rows: [device.config.screen_height]u32 = undefined;
                    var source_row: u32 = 0;
                    while (source_row < raw_height) : (source_row += 1) mask_rows[source_row] = source_row;
                    if (!mi_gfx.prepareScanlineMask(mask_rows[0..raw_height])) return null;
                    const mask_bytes = std.math.mul(u32, raw_height, mi_gfx.scanlineMaskStrideBytes() orelse return null) catch return null;
                    effect_source = mi_gfx.scanlineMaskSource(raw_height, mask_bytes) orelse return null;
                },
                .lcd => {
                    var col: u32 = 0;
                    while (col < safe_w) : (col += 1) bounded_col_lut_rev[col] = @min(scale_state.col_lut_rev[col], raw_width - 1);
                    var row: u32 = 0;
                    while (row < safe_h) : (row += 1) bounded_row_lut[row] = @min(scale_state.row_lut[row], raw_height - 1);
                    const destination = miGfxDestinationRect(x_offset, y_offset, safe_w, safe_h);
                    if (!mi_gfx.prepareLcdMask(
                        destination.x,
                        destination.y,
                        safe_w,
                        safe_h,
                        bounded_col_lut_rev[0..safe_w],
                        bounded_row_lut[0..safe_h],
                        raw_width,
                        raw_height,
                        draw_w,
                        draw_h,
                        .rotate_180,
                    )) return null;
                    const mask_stride_bytes = mi_gfx.lcdMaskStrideBytes() orelse return null;
                    const mask_bytes = std.math.mul(u32, safe_h, mask_stride_bytes) catch return null;
                    effect_source = mi_gfx.lcdMaskSource(safe_w, safe_h, mask_bytes) orelse return null;
                },
            }
        },
        .rgb565 => {
            var col: u32 = 0;
            while (col < draw_w) : (col += 1) bounded_col_lut_rev[col] = @min(scale_state.col_lut_rev[col], raw_width - 1);
            var row: u32 = 0;
            while (row < safe_h) : (row += 1) bounded_row_lut[row] = @min(scale_state.row_lut[row], raw_height - 1);

            const stride_bytes = mi_gfx.stagingStrideBytes(device.config.screen_width) orelse return null;
            const staging = mi_gfx.stagingPtr() orelse return null;
            const source = @as([*]const u16, @ptrCast(@alignCast(&osd_state.raw_core_buf)));
            const destination = @as([*]u16, @ptrCast(@alignCast(staging)));
            if (!stageSettingsMiGfxRgb565Frame(
                destination,
                stride_bytes / @sizeOf(u16),
                source,
                osd_state.raw_core_pitch / @sizeOf(u16),
                raw_width,
                raw_height,
                draw_w,
                x_offset,
                y_offset,
                safe_w,
                safe_h,
                scale_state.col_lut_rev[0..draw_w],
                scale_state.row_lut[0..safe_h],
            )) return null;
            const used_bytes = std.math.mul(u32, device.config.screen_height, stride_bytes) catch return null;
            core_source = mi_gfx.stagingSource(.rgb565, device.config.screen_width, device.config.screen_height, stride_bytes, used_bytes) orelse return null;

            switch (video_state.effect.active) {
                .off => {},
                .scanlines => {
                    var mask_rows: [device.config.screen_height]u32 = undefined;
                    fillMiGfxScanlineRows(mask_rows[0..], device.config.screen_height, y_offset, safe_h, bounded_row_lut[0..safe_h]);
                    if (!mi_gfx.prepareScanlineMask(mask_rows[0..device.config.screen_height])) return null;
                    const mask_bytes = std.math.mul(u32, device.config.screen_height, mi_gfx.scanlineMaskStrideBytes() orelse return null) catch return null;
                    effect_source = mi_gfx.scanlineMaskSource(device.config.screen_height, mask_bytes) orelse return null;
                },
                .lcd => {
                    const request = miGfxRgb565LcdMaskRequest(x_offset, y_offset, safe_w, safe_h);
                    if (!mi_gfx.prepareLcdMask(
                        request.dst_x,
                        request.dst_y,
                        request.dst_w,
                        request.dst_h,
                        bounded_col_lut_rev[0..request.dst_w],
                        bounded_row_lut[0..request.dst_h],
                        raw_width,
                        raw_height,
                        draw_w,
                        draw_h,
                        .none,
                    )) return null;
                    const mask_stride_bytes = mi_gfx.lcdMaskStrideBytes() orelse return null;
                    const mask_bytes = std.math.mul(u32, device.config.screen_height, mask_stride_bytes) catch return null;
                    effect_source = mi_gfx.lcdMaskSource(device.config.screen_width, device.config.screen_height, mask_bytes) orelse return null;
                },
            }
        },
    }

    if (overlay_active and !prepareMiGfxOverlayLayer()) return null;
    if (osd_tile) |tile| if (!prepareMiGfxTileLayer(tile.pixels, tile.width, tile.height)) return null;
    if (badge_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        if (!osd.ff_badge_tile_ready or !prepareMiGfxBadgeLayer()) return null;
    }

    if (!buildSettingsMiGfxFramePlan(lease, input, .{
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
    })) return null;

    if (!miGfxLeaseStillActive()) return null;
    keep_lease = false;
    return lease;
}

fn queueMiGfxFramePlan(lease: *mi_gfx.FrameLease, back: u32, screenshot_pending: bool) void {
    const capture_screenshot = screenshot_pending and claimMiGfxScreenshotAtPlanBoundary();
    mi_gfx_fence_context = .{
        .page = back,
        .capture_screenshot = capture_screenshot,
    };
    framebuffer.blit_thread.submit(back, .{
        .ptr = &framebuffer.pixel_bufs[back],
        .len = buf_size,
        .gfx_submit_plan = mi_gfx.submitFramePlan,
        .gfx_dst_padd = miGfxPageAddress(back),
        .gfx_context = @ptrCast(lease),
        .gfx_on_error = disableMiGfx,
        .gfx_on_complete_ctx = releaseMiGfxFramePlan,
        .gfx_on_fence_ctx = if (capture_screenshot) capturePendingMiGfxFrame else null,
        .gfx_on_fence_context = if (capture_screenshot) @ptrCast(&mi_gfx_fence_context) else null,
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
    framebuffer.fb_fd = 0;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source = [_]u32{ 0x00112233, 0x00445566 };

    videoRefreshCallback(&source, 2, 1, 8);

    try std.testing.expectEqual(video_state.RawSnapshotState.empty, osd_state.raw_snapshot_state);
    try std.testing.expectEqual(@as(u32, 0), osd_state.raw_core_w);
    try std.testing.expectEqual(@as(u64, 0), rawCaptureStats().count);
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

    var context = MiGfxFenceContext{ .page = 0, .capture_screenshot = true };
    capturePendingMiGfxFrame(@ptrCast(&context));

    try std.testing.expect(!dev_screenshot.pending());
}

test "hardware screenshot uses the mapped framebuffer page" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    defer {
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
    }

    const page_stride = buf_size + 64;
    const mapped = try std.testing.allocator.alloc(u8, page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;

    const surface = hardwareCaptureSurface(1) orelse return error.SkipZigTest;
    switch (surface) {
        .image_surface_argb => |image| {
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_width)), image.width);
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_height)), image.height);
            try std.testing.expectEqual(
                @intFromPtr(mapped.ptr) + page_stride,
                @intFromPtr(image.buf.ptr),
            );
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
    framebuffer.fb_fd = 0;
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
    framebuffer.fb_fd = 0;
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
    framebuffer.fb_fd = 0;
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

test "MI_GFX staging reverses source axes into a padded RGB565 surface" {
    const source = [_]u16{
        10, 11, 12, 13,
        20, 21, 22, 23,
    };
    var staging = [_]u16{0xffff} ** 16;
    const col_lut = [_]u32{ 0, 1, 2, 3 };
    const row_lut = [_]u32{ 0, 1 };

    fillMiGfxStaging(
        staging[0..].ptr,
        8,
        &source,
        4,
        4,
        4,
        2,
        &col_lut,
        &row_lut,
    );

    try std.testing.expectEqualSlices(u16, &[_]u16{ 23, 22, 21, 20, 0xffff, 0xffff, 0xffff, 0xffff }, staging[0..8]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 13, 12, 11, 10, 0xffff, 0xffff, 0xffff, 0xffff }, staging[8..16]);
}

test "MI_GFX eligibility excludes frames needing software composition" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565,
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
        .screenshot_pending = false,
        .osd_active = false,
        .osd_cleanup_pending = false,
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

    var cleanup = eligible;
    cleanup.osd_cleanup_pending = true;
    cleanup.osd_layer_available = false;
    try std.testing.expect(miGfxFrameEligible(cleanup));

    var fast_forward = eligible;
    fast_forward.fast_forward_active = true;
    try std.testing.expect(miGfxFrameEligible(fast_forward));
    fast_forward.badge_layer_available = false;
    try std.testing.expect(!miGfxFrameEligible(fast_forward));

    var screenshot = eligible;
    screenshot.screenshot_pending = true;
    try std.testing.expect(miGfxFrameEligible(screenshot));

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

test "MI_GFX high-resolution XRGB frames reject hardware before fixed staging" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .scale_ready = true,
        .draw_w = 640,
        .draw_h = 480,
        .safe_w = 640,
        .safe_h = 480,
        .xrgb_source_enabled = true,
        .source_width = device.config.screen_width,
        .source_height = device.config.screen_height,
        .clear_source_available = true,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = false,
        .osd_cleanup_pending = false,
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

test "MI_GFX staging reverses around the fitted width when clipped" {
    const source = [_]u16{ 10, 11, 12, 13, 14, 15 };
    var staging = [_]u16{0xffff} ** 4;
    const col_lut = [_]u32{ 0, 1, 2, 3, 4, 5 };
    const row_lut = [_]u32{0};

    fillMiGfxStaging(
        staging[0..].ptr,
        4,
        &source,
        6,
        6,
        4,
        1,
        &col_lut,
        &row_lut,
    );

    try std.testing.expectEqualSlices(u16, &[_]u16{ 15, 14, 13, 12 }, staging[0..]);
}

test "MI_GFX full-frame staging clears borders and preserves 180 degree placement" {
    const source = [_]u16{
        10, 11, 12, 13,
        20, 21, 22, 23,
    };
    var staging = [_]u16{0xffff} ** (8 * 6);
    const col_lut = [_]u32{ 0, 1, 2, 3 };
    const row_lut = [_]u32{ 0, 1 };

    fillMiGfxFrame(
        staging[0..].ptr,
        8,
        8,
        6,
        &source,
        4,
        4,
        2,
        2,
        4,
        2,
        &col_lut,
        &row_lut,
    );

    try std.testing.expectEqualSlices(u16, &[_]u16{ 0, 0, 0, 0, 0, 0, 0, 0 }, staging[0..8]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 0, 0, 0, 0, 0, 0, 0, 0 }, staging[8..16]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 0, 0, 23, 22, 21, 20, 0, 0 }, staging[16..24]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 0, 0, 13, 12, 11, 10, 0, 0 }, staging[24..32]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 0, 0, 0, 0, 0, 0, 0, 0 }, staging[32..40]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 0, 0, 0, 0, 0, 0, 0, 0 }, staging[40..48]);
}

test "MI_GFX ARGB staging forces opaque alpha without changing colors" {
    const source = [_]u32{
        0x00112233,
        0x00445566,
        0x00778899,
        0x00aabbcc,
    };
    var destination = [_]u32{0xdeadbeef} ** 6;

    fillMiGfxArgb8888Frame(destination[0..].ptr, 3, &source, 2, 2, 2);

    try std.testing.expectEqualSlices(u32, &[_]u32{
        0xff112233,
        0xff445566,
        0xdeadbeef,
        0xff778899,
        0xffaabbcc,
        0xdeadbeef,
    }, &destination);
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

test "XRGB MI_GFX eligibility honors the source flag" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .scale_ready = true,
        .draw_w = 746,
        .draw_h = 560,
        .safe_w = 746,
        .safe_h = 560,
        .xrgb_source_enabled = true,
        .clear_source_available = true,
        .overlay_layer_available = true,
        .osd_layer_available = true,
        .badge_layer_available = true,
        .overlay_active = false,
        .effect_active = false,
        .screenshot_pending = false,
        .osd_active = false,
        .osd_cleanup_pending = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(eligible));

    var disabled = eligible;
    disabled.xrgb_source_enabled = false;
    try std.testing.expect(!miGfxFrameEligible(disabled));

    var rgb565 = eligible;
    rgb565.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    rgb565.xrgb_source_enabled = false;
    try std.testing.expect(miGfxFrameEligible(rgb565));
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

test "DS MI_GFX source path defaults on with explicit zero opt-out" {
    try std.testing.expect(miGfxDsPathEnabled(null));
    try std.testing.expect(miGfxDsPathEnabled("1"));
    try std.testing.expect(!miGfxDsPathEnabled("0"));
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

    var context = MiGfxFenceContext{ .capture_screenshot = true };
    restoreMiGfxScreenshotClaim(&context);

    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!context.capture_screenshot);
}

test "MI_GFX lease boundary rejects a presenter disabled while waiting" {
    const old_active = mi_gfx_active.load(.acquire);
    defer mi_gfx_active.store(old_active, .release);

    mi_gfx_active.store(true, .release);
    try std.testing.expect(miGfxLeaseStillActive());
    mi_gfx_active.store(false, .release);
    try std.testing.expect(!miGfxLeaseStillActive());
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
    try std.testing.expectEqual(OverlaySpan{ .dst_offset = 0, .len = 1 }, overlay.spans[0]);
    try std.testing.expectEqual(OverlaySpan{ .dst_offset = 2, .len = 1 }, overlay.spans[1]);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 0x7f0000ff, 0xffff0000 }, overlay.pixels);

    var destination = [_]u32{0x44332211} ** 3;
    compositeOverlaySpans(destination[0..], overlay);

    try std.testing.expectEqualSlices(u32, &[_]u32{ 0x7f0000ff, 0x44332211, 0xffff0000 }, &destination);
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
    clean_frame_avg_us: u64 = 0,
    viewport_clear_avg_us: u64 = 0,
    overlay_avg_us: u64 = 0,
    osd_avg_us: u64 = 0,
    submission_avg_us: u64 = 0,
};

/// Formats one 600-frame performance log line.
pub fn formatFramePerformanceLog(buffer: []u8, stats: FramePerformanceLog) []const u8 {
    if (stats.profile_enabled) {
        return std.fmt.bufPrint(buffer, "frame: avg_us={d} max_us={d} budget_us={d} over_budget={d}/600 skip_frames={d}/600 blit_avg_us={d} scale_avg_us={d} pan_avg_us={d} pan_frames={d} period_avg_us={d} raw_captures={d} raw_capture_avg_us={d} clean_frame_avg_us={d} viewport_clear_avg_us={d} overlay_avg_us={d} osd_avg_us={d} submission_avg_us={d}", .{ stats.avg_us, stats.max_us, stats.budget_us, stats.over_budget, stats.skip_frames, stats.blit_avg_us, stats.scale_avg_us, stats.pan_avg_us, stats.pan_frames, stats.period_avg_us, stats.raw_captures, stats.raw_capture_avg_us, stats.clean_frame_avg_us, stats.viewport_clear_avg_us, stats.overlay_avg_us, stats.osd_avg_us, stats.submission_avg_us }) catch "frame: stats";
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

fn presentFrameSoftware() void {
    if (framebuffer.fb_fd < 0) return;
    if (framebuffer.mmap_ptr) |ptr| {
        @memcpy(ptr[0..buf_size], &framebuffer.pixel_bufs[0]);
        asm volatile ("dsb sy" ::: .{ .memory = true });
    } else {
        _ = linux.pwrite(framebuffer.fb_fd, &framebuffer.pixel_bufs[0], buf_size, 0);
    }
    if (NUM_PAGES > 1) {
        var vinfo: fb_mod.FbVarScreenInfo = undefined;
        if (@as(isize, @bitCast(linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo)))) >= 0) {
            if (vinfo.yoffset != 0) {
                vinfo.yoffset = 0;
                vinfo.activate = fb_mod.FB_ACTIVATE_VBL;
                _ = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
            }
        }
    }
}

fn presentFrame() void {
    if (framebuffer.fb_fd < 0) return;
    if (tryPresentTransitionFrame()) return;
    presentFrameSoftware();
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

    const ds_env = if (std.c.getenv("ARGON_MI_GFX_DS")) |value| std.mem.span(value) else null;
    mi_gfx_ds_enabled = miGfxDsPathEnabled(ds_env);
    mi_gfx_active.store(true, .release);
    argonrun_log.info("video: MI_GFX present active");
    if (mi_gfx_ds_enabled) {
        argonrun_log.info("video: MI_GFX DS ARGB8888 source path enabled");
    } else {
        argonrun_log.info("video: MI_GFX DS ARGB8888 source path disabled");
    }
}

/// Opens framebuffer resources and loads overlays.
pub fn init(io: std.Io, allocator: std.mem.Allocator, overlay_path: ?[:0]const u8) !void {
    framebuffer.g_io = io;
    framebuffer.g_allocator = allocator;
    framebuffer.fb_phys_addr = 0;
    framebuffer.mmap_pages_inited = .{false} ** video_state.NUM_PAGES;
    framebuffer.hardware_pages_ready = .{false} ** video_state.NUM_PAGES;
    mi_gfx_active.store(false, .release);
    mi_gfx_ds_enabled = false;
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
    framebuffer.hardware_pages_ready = .{false} ** video_state.NUM_PAGES;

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
    framebuffer.blit_thread.stop();
    framebuffer.db_enabled = false;
}

/// Stops blitting and releases mapped pages.
pub fn releaseMmaBuffers() void {
    stopMmaWorker();
    mi_gfx_active.store(false, .release);
    mi_gfx_ds_enabled = false;
    mi_gfx.deinitMma();
    mi_gfx.closeDev();
    if (framebuffer.mmap_ptr) |p| {
        _ = linux.munmap(p, framebuffer.mmap_size);
        framebuffer.mmap_ptr = null;
        framebuffer.mmap_size = 0;
        framebuffer.mmap_page_stride = 0;
    }
    framebuffer.fb_phys_addr = 0;
    framebuffer.hardware_pages_ready = .{false} ** video_state.NUM_PAGES;
}

/// Releases framebuffer, overlay, and mapping resources.
pub fn deinit() void {
    releaseMmaBuffers();
    mi_gfx_ds_enabled = false;

    releaseOverlay(framebuffer.g_allocator);
    if (framebuffer.fb_fd >= 0) {
        _ = linux.close(framebuffer.fb_fd);
        framebuffer.fb_fd = -1;
    }
}

/// Resets scale, OSD, and frame state.
pub fn resetState() void {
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
    clean_frame_ns_total = 0;
    viewport_clear_ns_total = 0;
    overlay_ns_total = 0;
    osd_ns_total = 0;
    submission_ns_total = 0;
    framebuffer.screenshot_buf_valid = false;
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

test "reset clears opt-in blit stage timing counters" {
    const old_raw_capture_ns_total = raw_capture_ns_total;
    const old_viewport_clear_ns_total = viewport_clear_ns_total;
    const old_clean_frame_ns_total = clean_frame_ns_total;
    const old_overlay_ns_total = overlay_ns_total;
    const old_osd_ns_total = osd_ns_total;
    const old_submission_ns_total = submission_ns_total;
    defer {
        raw_capture_ns_total = old_raw_capture_ns_total;
        viewport_clear_ns_total = old_viewport_clear_ns_total;
        clean_frame_ns_total = old_clean_frame_ns_total;
        overlay_ns_total = old_overlay_ns_total;
        osd_ns_total = old_osd_ns_total;
        submission_ns_total = old_submission_ns_total;
    }

    raw_capture_ns_total = 1;
    viewport_clear_ns_total = 2;
    clean_frame_ns_total = 3;
    overlay_ns_total = 4;
    osd_ns_total = 5;
    submission_ns_total = 6;
    resetState();

    try std.testing.expectEqual(@as(u64, 0), raw_capture_ns_total);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_count);
    try std.testing.expectEqual(@as(u64, 0), viewport_clear_ns_total);
    try std.testing.expectEqual(@as(u64, 0), clean_frame_ns_total);
    try std.testing.expectEqual(@as(u64, 0), overlay_ns_total);
    try std.testing.expectEqual(@as(u64, 0), osd_ns_total);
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
    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.mmap_ptr = null;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    skip_frame = false;
    ff_suppress_present = false;
    ff.ff_active = false;
    osd.active_osd = .none;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u32, 4), test_now_ns_calls);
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
    const old_clean_frame_ns_total = clean_frame_ns_total;
    const old_viewport_clear_ns_total = viewport_clear_ns_total;
    const old_overlay_ns_total = overlay_ns_total;
    const old_osd_ns_total = osd_ns_total;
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
        clean_frame_ns_total = old_clean_frame_ns_total;
        viewport_clear_ns_total = old_viewport_clear_ns_total;
        overlay_ns_total = old_overlay_ns_total;
        osd_ns_total = old_osd_ns_total;
        submission_ns_total = old_submission_ns_total;
    }

    blit_stage_timing_enabled = true;
    test_now_ns = null;
    test_now_ns_calls = 0;
    test_now_ns_sequence = &timestamps;
    test_now_ns_sequence_index = 0;
    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.mmap_ptr = null;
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
    clean_frame_ns_total = 0;
    viewport_clear_ns_total = 0;
    overlay_ns_total = 0;
    osd_ns_total = 0;
    submission_ns_total = 0;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u64, 280), blit_ns_total);
    try std.testing.expectEqual(@as(u64, 20), scale_ns_total);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_ns_total);
    try std.testing.expectEqual(@as(u64, 0), raw_capture_count);
    try std.testing.expectEqual(@as(u64, 10), clean_frame_ns_total);
    try std.testing.expectEqual(@as(u64, 30), viewport_clear_ns_total);
    try std.testing.expectEqual(@as(u64, 40), overlay_ns_total);
    try std.testing.expectEqual(@as(u64, 50), osd_ns_total);
    try std.testing.expectEqual(@as(u64, 60), submission_ns_total);
    try std.testing.expectEqual(@as(u32, 1), blit_frames);
    try std.testing.expectEqual(@as(u32, 1), scale_frames);
    try std.testing.expectEqual(@as(u32, 14), test_now_ns_calls);
}

test "profiled frame log appends every stage average" {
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
        .clean_frame_avg_us = 12,
        .viewport_clear_avg_us = 13,
        .overlay_avg_us = 14,
        .osd_avg_us = 15,
        .submission_avg_us = 16,
    });

    try std.testing.expectEqualStrings("frame: avg_us=1 max_us=2 budget_us=3 over_budget=4/600 skip_frames=5/600 blit_avg_us=6 scale_avg_us=7 pan_avg_us=8 pan_frames=9 period_avg_us=10 raw_captures=17 raw_capture_avg_us=11 clean_frame_avg_us=12 viewport_clear_avg_us=13 overlay_avg_us=14 osd_avg_us=15 submission_avg_us=16", line);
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

/// Updates scaling geometry and invalidates hardware pages.
pub fn setScaleParams(scale_mode: osd.ScaleMode, aspect_override: ?[]const u8, geo: libretro.c.retro_game_geometry) void {
    scale_mod.setScaleParams(scale_mode, aspect_override, geo);
    framebuffer.hardware_pages_ready = .{false} ** video_state.NUM_PAGES;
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
    const benchmark_hash_slot = benchmark_hash_request;
    const preflight_pending = screenshot_requested or raw_snapshot_pending or benchmark_hash_slot != null;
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

    const fmt = libretro.env_state.pixel_format;
    const use_mi_gfx = miGfxFrameEligible(.{
        .hardware_available = mi_gfx_active.load(.acquire),
        .present_ready = miGfxPresentReady(),
        .pixel_format = fmt,
        .scale_ready = scale_state.scale_ready,
        .draw_w = draw_w,
        .draw_h = draw_h,
        .safe_w = safe_w,
        .safe_h = safe_h,
        .xrgb_source_enabled = mi_gfx_ds_enabled,
        .clear_source_available = mi_gfx.clearSource() != null,
        .overlay_layer_available = mi_gfx.layerBytes(.overlay) != null,
        .osd_layer_available = mi_gfx.layerBytes(.osd) != null,
        .badge_layer_available = mi_gfx.layerBytes(.badge) != null,
        .source_width = frame.width,
        .source_height = frame.height,
        .screenshot_pending = screenshot_requested,
        .overlay_active = miGfxOverlayHasSpans(),
        .effect_active = video_state.effect.active != .off,
        .lcd_effect_active = video_state.effect.active == .lcd,
        .scanline_mask_available = mi_gfx.scanlineMaskAvailable(),
        .lcd_mask_available = mi_gfx.lcdMaskAvailable(),
        .osd_active = miGfxOsdLayerRequired(activeMiGfxOsdState()),
        .osd_cleanup_pending = osd_state.osd_clear_frames != 0,
        .fast_forward_active = ff.ff_active,
    });

    if (use_mi_gfx) {
        if (tryBuildMiGfxFramePlan(.{
            .frame = frame,
            .back = back,
            .format = fmt,
            .x_offset = x_offset,
            .y_offset = y_offset,
            .draw_w = draw_w,
            .draw_h = draw_h,
            .safe_w = safe_w,
            .safe_h = safe_h,
        })) |lease| {
            queueMiGfxFramePlan(lease, back, screenshot_requested);
            framebuffer.db_page = back;
            return;
        }
    }

    const clean_frame_start_ns: ?u64 = if (blit_stage_timing_enabled) nowNs() else null;
    if (framebuffer.mmap_ptr != null and !framebuffer.mmap_pages_inited[back]) {
        @memset((framebuffer.mmap_ptr.? + back * framebuffer.mmap_page_stride)[0..buf_size], 0x00);
        framebuffer.mmap_pages_inited[back] = true;
    }
    if (clean_frame_start_ns) |start| clean_frame_ns_total += nowNs() -| start;

    if (fmt == libretro.RETRO_PIXEL_FORMAT_XRGB8888) {
        const src_ptr: [*]const u8 = frame.bytes;
        const dst_buf: [*]u8 = &framebuffer.pixel_bufs[back];

        {
            const scale_start_ns = nowNs();
            defer {
                scale_ns_total += nowNs() -| scale_start_ns;
                scale_frames += 1;
            }
            if (scale_state.scale_ready) {
                scale_xrgb.scaleXrgb8888(
                    src_ptr[0 .. frame.pitch * @as(usize, h)],
                    frame.pitch,
                    framebuffer.pixel_bufs[back][0..],
                    .{
                        .frame_width = device.config.screen_width,
                        .frame_height = device.config.screen_height,
                        .source_width = w,
                        .source_height = h,
                        .draw_width = safe_w,
                        .draw_height = safe_h,
                        .x_offset = x_offset,
                        .y_offset = y_offset,
                        .col_lut = scale_state.col_lut[0..],
                        .col_lut_rev = scale_state.col_lut_rev[0..],
                        .row_lut = scale_state.row_lut[0..],
                        .effect = video_state.effect.active,
                    },
                );
            } else {
                var row: u32 = safe_h;
                while (row > 0) {
                    row -= 1;
                    const py: u32 = (device.config.screen_height - 1) - (y_offset + row);
                    const row_base: usize = @as(usize, py) * device.config.screen_width * 4;
                    const src_row_base: usize = @as(usize, row) * pitch;
                    var col: u32 = safe_w;
                    while (col > 0) {
                        col -= 1;
                        const src_off = src_row_base + col * 4;
                        const b = src_ptr[src_off + 0];
                        const g = src_ptr[src_off + 1];
                        const r = src_ptr[src_off + 2];
                        const px: u32 = (device.config.screen_width - 1) - (x_offset + col);
                        const dst_idx = row_base + @as(usize, px) * 4;
                        dst_buf[dst_idx + 0] = b;
                        dst_buf[dst_idx + 1] = g;
                        dst_buf[dst_idx + 2] = r;
                        dst_buf[dst_idx + 3] = 0xFF;
                    }
                }
            }
        }
    } else {
        const src_ptr16: [*]const u16 = @ptrCast(@alignCast(frame.bytes));

        const stride_u16: usize = frame.pitch / 2;
        const stride_u16_u32: u32 = std.math.cast(u32, stride_u16) orelse return;

        {
            const scale_start_ns = nowNs();
            defer {
                scale_ns_total += nowNs() -| scale_start_ns;
                scale_frames += 1;
            }
            if (scale_state.scale_ready) {
                scale_state.dst_col0_cache = device.config.screen_width - x_offset - safe_w;

                const neon_dst: [*]u32 = @ptrCast(@alignCast(&framebuffer.pixel_bufs[back]));
                c_neon.scale_neon_rgb565_to_bgra32(
                    src_ptr16,
                    stride_u16_u32,
                    neon_dst,
                    device.config.screen_width,
                    device.config.screen_height,
                    safe_w,
                    safe_h,
                    &scale_state.col_lut_rev,
                    &scale_state.row_lut,
                    scale_state.dst_col0_cache,
                    y_offset,
                    @intFromEnum(video_state.effect.active),
                );
            } else {
                const scalar_dst: [*]u8 = &framebuffer.pixel_bufs[back];
                var row: u32 = safe_h;
                while (row > 0) {
                    row -= 1;
                    const py: u32 = (device.config.screen_height - 1) - (y_offset + row);
                    const row_base: usize = @as(usize, py) * device.config.screen_width * 4;
                    const src_row_base: usize = @as(usize, row) * stride_u16;
                    var col: u32 = safe_w;
                    while (col > 0) {
                        col -= 1;
                        const px16: u16 = src_ptr16[src_row_base + col];
                        const packed_bgra: u32 = rgb565ToBgra(px16);
                        const px: u32 = (device.config.screen_width - 1) - (x_offset + col);
                        const dst_idx = row_base + @as(usize, px) * 4;

                        std.mem.writeInt(u32, scalar_dst[dst_idx..][0..4], packed_bgra, .little);
                    }
                }
            }
        }
    }

    const viewport_clear_start_ns: ?u64 = if (blit_stage_timing_enabled) nowNs() else null;
    video_osd.clearOutsideViewport(&framebuffer.pixel_bufs[back], x_offset, y_offset, safe_w, safe_h);
    if (viewport_clear_start_ns) |start| viewport_clear_ns_total += nowNs() -| start;

    const composite_buf: *[buf_size]u8 = &framebuffer.pixel_bufs[back];
    const overlay_start_ns: ?u64 = if (blit_stage_timing_enabled) nowNs() else null;
    compositeOverlayIntoBuf(composite_buf);
    if (overlay_start_ns) |start| overlay_ns_total += nowNs() -| start;

    const osd_start_ns: ?u64 = if (blit_stage_timing_enabled) nowNs() else null;
    compositeStripOsd(composite_buf);

    compositeHintsCardOsd(composite_buf, x_offset, y_offset, safe_w, safe_h);

    compositeSettingsCardOsd(composite_buf, x_offset, y_offset, safe_w, safe_h);

    if (ff.ff_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        compositeCardTileBgra(composite_buf, &osd.ff_badge_tile, osd.FF_BADGE_W, osd.BADGE_H, FF_BADGE_X, FF_BADGE_Y);
    }
    if (osd_start_ns) |start| osd_ns_total += nowNs() -| start;

    capturePendingSoftwareFrame(back);

    const submission_start_ns: ?u64 = if (blit_stage_timing_enabled) nowNs() else null;
    framebuffer.hardware_pages_ready[back] = false;
    if (framebuffer.mmap_ptr != null and framebuffer.db_enabled) {
        asm volatile ("dsb sy" ::: .{ .memory = true });
        const drain_word = @as(*volatile u32, @ptrCast(@alignCast(&framebuffer.pixel_bufs[back])));
        _ = drain_word.*;
        framebuffer.blit_thread.submit(back, .{
            .ptr = &framebuffer.pixel_bufs[back],
            .len = buf_size,
        });
        framebuffer.db_page = back;
    }
    if (submission_start_ns) |start| submission_ns_total += nowNs() -| start;
}

fn compositeOverlayIntoBuf(buf: *[buf_size]u8) void {
    const spans = framebuffer.overlay_spans orelse return;
    const pixels = framebuffer.overlay_pixels orelse return;
    const destination = std.mem.bytesAsSlice(u32, buf);
    compositeOverlaySpans(destination, .{ .spans = spans, .pixels = pixels });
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

fn compositeCardTileBgra(buf: *[buf_size]u8, tile: []const z2d.pixel.ARGB, tile_w: u32, tile_h: u32, card_x_logical: u32, card_y_logical: u32) void {
    video_osd.compositeCardTileBgra(buf, tile, tile_w, tile_h, card_x_logical, card_y_logical);
}

fn clearCardRegion(buf: *[buf_size]u8, x_offset: u32, y_offset: u32, draw_w: u32, draw_h: u32, card_x_logical: u32, card_w: u32, card_y_final: u32, card_h: u32) void {
    video_osd.clearCardRegion(buf, osd_state.osd_clear_frames, x_offset, y_offset, draw_w, draw_h, card_x_logical, card_w, card_y_final, card_h);
}

fn compositeStripOsd(buf: *[buf_size]u8) void {
    if (osd.activeOsdIsStrip()) {
        if (!osd.strip_tile_ready) {
            const ct = osd.getActiveCardType();
            const level = if (ct == .disc) osd.disc_num_cache else osd.osd_level_cache;
            osd.renderStripTile(framebuffer.g_io, framebuffer.g_allocator, ct, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        const animated_y = osd.getAnimatedStripY(osd.anim_t, osd.anim_state != .dismissing);
        if (animated_y < device.config.screen_height) {
            compositeCardTileBgra(buf, &osd.strip_tile, osd.STRIP_W, osd.STRIP_H, 0, animated_y);
        }
    }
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

fn compositeHintsCardOsd(buf: *[buf_size]u8, x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) void {
    if (osd.active_osd == .hints) {
        if (!osd.hints_card_tile_ready) {
            osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .hints, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        const animated_y = osd.getAnimatedHintsCardY(osd.anim_t, osd.anim_state != .dismissing);
        compositeCardTileBgra(buf, &osd.hints_card_tile, osd.HINTS_CARD_TILE_W, osd.HINTS_CARD_TILE_H, HINTS_CARD_X_LOGICAL, animated_y);
    } else if (osd_state.osd_clear_type == .hints) {
        clearCardRegion(buf, x_offset, y_offset, safe_w, safe_h, HINTS_CARD_X_LOGICAL, osd.HINTS_CARD_TILE_W, osd.HINTS_CARD_Y_FINAL, osd.HINTS_CARD_H);
    }
}

fn compositeSettingsCardOsd(buf: *[buf_size]u8, x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) void {
    const active = osd.active_osd == .settings;
    var animated_y: u32 = 0;
    if (active) {
        if (!osd.settings_card_tile_ready) {
            osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .settings, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        animated_y = osd.getAnimatedSettingsCardY(osd.anim_t, osd.anim_state != .dismissing);
    }
    const clear_frames = if (osd_state.osd_clear_type == .settings) osd_state.osd_clear_frames else 0;
    video_osd.compositeSettingsCard(buf, &osd.settings_card_tile, active, animated_y, clear_frames, x_offset, y_offset, safe_w, safe_h);
}

test "settings caller clears the widened right edge" {
    const old_active_osd = osd.active_osd;
    const old_clear_frames = osd_state.osd_clear_frames;
    const old_clear_type = osd_state.osd_clear_type;
    defer {
        osd.active_osd = old_active_osd;
        osd_state.osd_clear_frames = old_clear_frames;
        osd_state.osd_clear_type = old_clear_type;
    }

    osd.active_osd = .none;
    osd_state.osd_clear_frames = 1;
    osd_state.osd_clear_type = .settings;

    var frame: [buf_size]u8 = undefined;
    @memset(&frame, 0x7f);

    const logical_x = SETTINGS_CARD_X_LOGICAL + osd.SETTINGS_CARD_W - 4;
    const logical_y = osd.SETTINGS_CARD_Y_FINAL + osd.SETTINGS_CARD_H / 2;
    const pixel_x = device.config.screen_width - 1 - logical_x;
    const pixel_y = device.config.screen_height - 1 - logical_y;
    const pixel_index = (@as(usize, pixel_y) * device.config.screen_width + pixel_x) * 4;
    const expected = [_]u8{ 0x00, 0x00, 0x00, 0xff };

    compositeSettingsCardOsd(&frame, 0, 0, 0, 0);

    try std.testing.expectEqualSlices(u8, &expected, frame[pixel_index..][0..4]);
}

test "dismissal cleanup preserves the dismissed strip region" {
    const old_clear_frames = osd_state.osd_clear_frames;
    const old_clear_type = osd_state.osd_clear_type;
    const old_anim_last_frame = osd_state.osd_anim_last_frame;
    const old_active_osd = osd.active_osd;
    const old_anim_state = osd.anim_state;
    const old_anim_t = osd.anim_t;
    const old_anim_start_ns = osd.anim_start_ns;
    const old_hide_at_ns = osd.hide_at_ns;
    const old_test_now_ns = test_now_ns;
    defer {
        osd_state.osd_clear_frames = old_clear_frames;
        osd_state.osd_clear_type = old_clear_type;
        osd.active_osd = old_active_osd;
        osd.anim_state = old_anim_state;
        osd.anim_t = old_anim_t;
        osd.anim_start_ns = old_anim_start_ns;
        osd.hide_at_ns = old_hide_at_ns;
        osd_state.osd_anim_last_frame = old_anim_last_frame;
        test_now_ns = old_test_now_ns;
    }

    test_now_ns = 200_000_000;
    const sentinel = [_]u8{ 0x7f, 0x7f, 0x7f, 0x7f };
    const black = [_]u8{ 0x00, 0x00, 0x00, 0xff };
    const card_pixel_x = HINTS_CARD_X_LOGICAL + osd.HINTS_CARD_TILE_W / 2;
    const card_pixel_y = osd.HINTS_CARD_Y_FINAL + osd.HINTS_CARD_H / 2;
    const card_pixel_index = (@as(usize, device.config.screen_height - 1 - card_pixel_y) * device.config.screen_width + (device.config.screen_width - 1 - card_pixel_x)) * 4;

    const dismissAndComposite = struct {
        fn run(osd_type: osd.OsdType, frame: *[buf_size]u8) !void {
            osd_state.osd_anim_last_frame = 0;
            osd.active_osd = osd_type;
            osd.anim_state = .dismissing;
            osd.anim_t = 0.0;
            osd.anim_start_ns = 0;
            renderOsdAnimState();
            try std.testing.expectEqual(osd.OsdType.none, osd.active_osd);
            try std.testing.expectEqual(osd_type, osd_state.osd_clear_type);
            compositeStripOsd(frame);
        }
    }.run;
    const expectStrip = struct {
        fn run(frame: *const [buf_size]u8, expected: []const u8) !void {
            var logical_y = osd.STRIP_Y_FINAL;
            while (logical_y < osd.STRIP_Y_FINAL + osd.STRIP_H) : (logical_y += 1) {
                var logical_x: u32 = 0;
                while (logical_x < osd.STRIP_W) : (logical_x += 1) {
                    const pixel_x = device.config.screen_width - 1 - logical_x;
                    const pixel_y = device.config.screen_height - 1 - logical_y;
                    const pixel_index = (@as(usize, pixel_y) * device.config.screen_width + pixel_x) * 4;
                    try std.testing.expectEqualSlices(u8, expected, frame[pixel_index..][0..4]);
                }
            }
        }
    }.run;

    var frame: [buf_size]u8 = undefined;
    @memset(&frame, 0x7f);
    try dismissAndComposite(.hints, &frame);
    try expectStrip(&frame, &sentinel);

    @memset(&frame, 0x7f);
    try dismissAndComposite(.settings, &frame);
    try expectStrip(&frame, &sentinel);

    @memset(&frame, 0x7f);
    try dismissAndComposite(.volume, &frame);
    try expectStrip(&frame, &sentinel);

    @memset(&frame, 0x7f);
    try dismissAndComposite(.brightness, &frame);
    try expectStrip(&frame, &sentinel);

    @memset(&frame, 0x7f);
    try dismissAndComposite(.hints, &frame);
    compositeHintsCardOsd(&frame, 0, 0, 0, 0);
    try std.testing.expectEqualSlices(u8, &black, frame[card_pixel_index..][0..4]);
}

/// Composites and submits the settings frame.
pub fn compositeAndSubmitSettingsFrame() void {
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    const screenshot_pending = dev_screenshot.pending();
    if (tryBuildSettingsMiGfxFramePlan(back)) |lease| {
        queueMiGfxFramePlan(lease, back, screenshot_pending);
        framebuffer.db_page = back;
        return;
    }

    const composite_buf: *[buf_size]u8 = &framebuffer.pixel_bufs[back];

    @memset(std.mem.bytesAsSlice(u32, composite_buf), 0xff000000);
    if (osd_state.raw_snapshot_state == .ready and osd_state.raw_core_w > 0 and osd_state.raw_core_h > 0 and scale_state.scale_ready) {
        switch (osd_state.raw_core_format) {
            .xrgb8888 => scale_xrgb.scaleXrgb8888(
                osd_state.raw_core_buf[0 .. osd_state.raw_core_pitch * @as(usize, osd_state.raw_core_h)],
                osd_state.raw_core_pitch,
                composite_buf[0..],
                .{
                    .frame_width = device.config.screen_width,
                    .frame_height = device.config.screen_height,
                    .source_width = osd_state.raw_core_w,
                    .source_height = osd_state.raw_core_h,
                    .draw_width = scale_state.scale_draw_w,
                    .draw_height = scale_state.scale_draw_h,
                    .x_offset = scale_state.scale_x_off,
                    .y_offset = scale_state.scale_y_off,
                    .col_lut = scale_state.col_lut[0..],
                    .col_lut_rev = scale_state.col_lut_rev[0..],
                    .row_lut = scale_state.row_lut[0..],
                    .effect = video_state.effect.active,
                },
            ),
            .rgb565 => {
                scale_state.dst_col0_cache = device.config.screen_width - scale_state.scale_x_off - scale_state.scale_draw_w;
                var preview_col_lut_rev: [device.config.screen_width]u32 = undefined;
                var preview_row_lut: [device.config.screen_height]u32 = undefined;
                var dst_col: u32 = 0;
                while (dst_col < scale_state.scale_draw_w) : (dst_col += 1) {
                    preview_col_lut_rev[dst_col] = @min(scale_state.col_lut_rev[dst_col], osd_state.raw_core_w - 1);
                }
                var dst_row: u32 = 0;
                while (dst_row < scale_state.scale_draw_h) : (dst_row += 1) {
                    preview_row_lut[dst_row] = @min(scale_state.row_lut[dst_row], osd_state.raw_core_h - 1);
                }
                const raw_src: [*]const u16 = @ptrCast(@alignCast(&osd_state.raw_core_buf));
                const neon_dst: [*]u32 = @ptrCast(@alignCast(composite_buf));
                c_neon.scale_neon_rgb565_to_bgra32(
                    raw_src,
                    @intCast(osd_state.raw_core_pitch / 2),
                    neon_dst,
                    device.config.screen_width,
                    device.config.screen_height,
                    scale_state.scale_draw_w,
                    scale_state.scale_draw_h,
                    &preview_col_lut_rev,
                    &preview_row_lut,
                    scale_state.dst_col0_cache,
                    scale_state.scale_y_off,
                    @intFromEnum(video_state.effect.active),
                );
            },
        }
    }

    if (scale_state.scale_ready) {
        video_osd.clearOutsideViewport(
            composite_buf,
            scale_state.scale_x_off,
            scale_state.scale_y_off,
            scale_state.scale_draw_w,
            scale_state.scale_draw_h,
        );
    }

    compositeOverlayIntoBuf(composite_buf);

    compositeSettingsCardOsd(composite_buf, 0, 0, device.config.screen_width, device.config.screen_height);

    if (ff.ff_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        compositeCardTileBgra(composite_buf, &osd.ff_badge_tile, osd.FF_BADGE_W, osd.BADGE_H, FF_BADGE_X, FF_BADGE_Y);
    }

    capturePendingSoftwareFrame(back);

    framebuffer.hardware_pages_ready[back] = false;
    if (framebuffer.mmap_ptr != null and framebuffer.db_enabled) {
        asm volatile ("dsb sy" ::: .{ .memory = true });
        const drain_word = @as(*volatile u32, @ptrCast(@alignCast(&framebuffer.pixel_bufs[back])));
        _ = drain_word.*;
        framebuffer.blit_thread.submit(back, .{ .ptr = &framebuffer.pixel_bufs[back], .len = buf_size });
        framebuffer.db_page = back;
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

    try std.testing.expect(buildSettingsMiGfxFramePlan(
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

test "settings MI_GFX eligibility ignores pending screenshots" {
    const valid_settings_frame = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .scale_ready = true,
        .draw_w = device.config.screen_width,
        .draw_h = device.config.screen_height,
        .safe_w = device.config.screen_width,
        .safe_h = device.config.screen_height,
        .xrgb_source_enabled = true,
        .clear_source_available = true,
        .osd_layer_available = true,
        .screenshot_pending = false,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = true,
        .osd_cleanup_pending = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(valid_settings_frame));

    var pending_screenshot = valid_settings_frame;
    pending_screenshot.screenshot_pending = true;
    try std.testing.expect(miGfxFrameEligible(pending_screenshot));
}

test "settings XRGB retained snapshots stage opaque ARGB rows" {
    const source = [_]u32{
        0x00112233,
        0x00445566,
        0x00778899,
        0x00aabbcc,
    };
    var destination = [_]u32{0xdeadbeef} ** 6;

    try std.testing.expect(stageSettingsMiGfxArgb8888Frame(destination[0..].ptr, 3, &source, 2, 2, 2));
    try std.testing.expectEqualSlices(u32, &[_]u32{
        0xff112233,
        0xff445566,
        0xdeadbeef,
        0xff778899,
        0xffaabbcc,
        0xdeadbeef,
    }, &destination);
}

test "settings RGB565 retained snapshots clamp lookup values before staging" {
    const source = [_]u16{ 0xf800, 0x07e0, 0x001f, 0xffff };
    const staging_len = @as(usize, device.config.screen_width) * device.config.screen_height;
    const staging = try std.testing.allocator.alloc(u16, staging_len);
    defer std.testing.allocator.free(staging);

    const col_lut_rev = [_]u32{ 0, 99 };
    const row_lut = [_]u32{ 0, 99 };
    try std.testing.expect(stageSettingsMiGfxRgb565Frame(
        staging.ptr,
        device.config.screen_width,
        &source,
        2,
        2,
        2,
        2,
        0,
        0,
        2,
        2,
        &col_lut_rev,
        &row_lut,
    ));

    const row0 = (@as(usize, device.config.screen_height) - 2) * device.config.screen_width + (device.config.screen_width - 2);
    const row1 = (@as(usize, device.config.screen_height) - 1) * device.config.screen_width + (device.config.screen_width - 2);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 0xffff, 0x001f }, staging[row0..][0..2]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 0x07e0, 0xf800 }, staging[row1..][0..2]);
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

    try std.testing.expect(tryBuildSettingsMiGfxFramePlan(0) == null);
}

test "settings XRGB preview preserves reversed columns and source scanline parity" {
    resetState();
    ff.resetState();
    defer {
        resetState();
        ff.resetState();
    }

    scale_state.scale_ready = true;
    scale_state.scale_draw_w = device.config.screen_width;
    scale_state.scale_draw_h = device.config.screen_height;
    scale_state.scale_x_off = 0;
    scale_state.scale_y_off = 0;
    var col: u32 = 0;
    while (col < device.config.screen_width) : (col += 1) {
        scale_state.col_lut[col] = 0;
        scale_state.col_lut_rev[col] = 0;
    }
    scale_state.col_lut_rev[0] = 1;
    scale_state.col_lut_rev[1] = 0;
    var row: u32 = 0;
    while (row < device.config.screen_height) : (row += 1) scale_state.row_lut[row] = 0;
    scale_state.row_lut[1] = 1;
    video_state.effect.active = .scanlines;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_w = 2;
    osd_state.raw_core_h = 2;
    osd_state.raw_core_pitch = 8;
    osd_state.raw_snapshot_state = .ready;

    const source = [_]u8{
        10, 20,  30,  0, 40,  50,  60,  0,
        80, 100, 120, 0, 160, 200, 240, 0,
    };
    @memcpy(osd_state.raw_core_buf[0..source.len], &source);

    compositeAndSubmitSettingsFrame();

    const frame = &framebuffer.pixel_bufs[0];
    const row0 = @as(usize, device.config.screen_height - 1) * device.config.screen_width * 4;
    const row1 = @as(usize, device.config.screen_height - 2) * device.config.screen_width * 4;
    const source_row0_col1 = [_]u8{ 40, 50, 60, 0xff };
    const source_row0_col0 = [_]u8{ 10, 20, 30, 0xff };
    const source_row1_col1_dimmed = [_]u8{ 120, 150, 180, 0xff };
    const source_row1_col0_dimmed = [_]u8{ 60, 75, 90, 0xff };

    try std.testing.expectEqualSlices(u8, &source_row0_col1, frame[row0..][0..4]);
    try std.testing.expectEqualSlices(u8, &source_row0_col0, frame[row0 + 4 ..][0..4]);
    try std.testing.expectEqualSlices(u8, &source_row1_col1_dimmed, frame[row1..][0..4]);
    try std.testing.expectEqualSlices(u8, &source_row1_col0_dimmed, frame[row1 + 4 ..][0..4]);
}

test "settings RGB565 preview bounds oversized source lookup mappings" {
    resetState();
    ff.resetState();
    defer {
        resetState();
        ff.resetState();
    }

    scale_state.scale_ready = true;
    scale_state.scale_draw_w = device.config.screen_width;
    scale_state.scale_draw_h = device.config.screen_height;
    scale_state.scale_x_off = 0;
    scale_state.scale_y_off = 0;
    _ = scale_mod.refreshLutsForSourceDimensions(device.config.screen_width * 2, device.config.screen_height * 2);
    video_state.effect.active = .scanlines;
    osd_state.raw_core_format = .rgb565;
    osd_state.raw_core_w = 2;
    osd_state.raw_core_h = 2;
    osd_state.raw_core_pitch = 4;
    osd_state.raw_snapshot_state = .ready;

    const source = std.mem.bytesAsSlice(u16, osd_state.raw_core_buf[0..]);
    @memset(source, 0xaaaa);
    source[0] = 0xf800;
    source[1] = 0x07e0;
    source[2] = 0x001f;
    source[3] = 0xffff;

    compositeAndSubmitSettingsFrame();

    const frame = &framebuffer.pixel_bufs[0];
    const row0 = @as(usize, device.config.screen_height - 1) * device.config.screen_width * 4;
    const row1 = @as(usize, device.config.screen_height - 2) * device.config.screen_width * 4;
    const col0 = @as(usize, device.config.screen_width - 2) * 4;
    const source_row0_col1 = [_]u8{ 0, 255, 0, 0xff };
    const source_row0_col0 = [_]u8{ 0, 0, 255, 0xff };
    const source_row1_col1_dimmed = [_]u8{ 191, 191, 191, 0xff };
    const source_row1_col0_dimmed = [_]u8{ 191, 0, 0, 0xff };

    try std.testing.expectEqualSlices(u8, &source_row0_col1, frame[row0 + col0 ..][0..4]);
    try std.testing.expectEqualSlices(u8, &source_row0_col0, frame[row0 + col0 + 4 ..][0..4]);
    try std.testing.expectEqualSlices(u8, &source_row1_col1_dimmed, frame[row1 + col0 ..][0..4]);
    try std.testing.expectEqualSlices(u8, &source_row1_col0_dimmed, frame[row1 + col0 + 4 ..][0..4]);
}

test "settings preview clears an empty viewport to opaque black" {
    resetState();
    ff.resetState();
    defer {
        resetState();
        ff.resetState();
    }

    scale_state.scale_ready = true;
    scale_state.scale_draw_w = 2;
    scale_state.scale_draw_h = 2;
    scale_state.scale_x_off = 0;
    scale_state.scale_y_off = 0;

    compositeAndSubmitSettingsFrame();

    const frame = &framebuffer.pixel_bufs[0];
    const viewport_pixel: usize = 0;
    const black = [_]u8{ 0, 0, 0, 0xff };
    try std.testing.expectEqualSlices(u8, &black, frame[viewport_pixel..][0..4]);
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
        framebuffer.blit_thread.stop();
        framebuffer.db_enabled = false;
    }

    @memcpy(&framebuffer.anim_source, &framebuffer.pixel_bufs[framebuffer.db_page]);

    {
        var i: usize = 0;
        while (i < device.config.screen_width * device.config.screen_height) : (i += 1) {
            const b: u16 = framebuffer.pixel_bufs[framebuffer.db_page][i * 4 + 0];
            const g: u16 = framebuffer.pixel_bufs[framebuffer.db_page][i * 4 + 1];
            const r: u16 = framebuffer.pixel_bufs[framebuffer.db_page][i * 4 + 2];
            const b5: u16 = b >> 3;
            const g6: u16 = g >> 2;
            const r5: u16 = r >> 3;
            const px: u16 = (r5 << 11) | (g6 << 5) | b5;
            framebuffer.screenshot_buf[i * 2 + 0] = @truncate(px);
            framebuffer.screenshot_buf[i * 2 + 1] = @truncate(px >> 8);
        }
        framebuffer.screenshot_buf_valid = true;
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

/// Saves captured or mapped pixels.
pub fn saveScreenshot(path: [:0]const u8) void {
    const TOTAL_BYTES: usize = device.config.screen_width * device.config.screen_height * 2;

    const writeAll = struct {
        fn call(fd: i32, buf: []const u8) bool {
            var written: usize = 0;
            while (written < buf.len) {
                const n: isize = @bitCast(linux.write(fd, buf.ptr + written, buf.len - written));
                if (n <= 0) return false;
                written += @intCast(n);
            }
            return true;
        }
    }.call;

    if (framebuffer.screenshot_buf_valid) {
        const data = framebuffer.screenshot_buf[0..TOTAL_BYTES];
        const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
        if (fd_raw < 0) {
            argonrun_log.err("video: saveScreenshot: open failed (pre-captured)");
            return;
        }
        const fd: i32 = @intCast(fd_raw);
        defer _ = linux.close(fd);
        if (!writeAll(fd, data)) {
            argonrun_log.err("video: saveScreenshot: write failed (pre-captured)");
            return;
        }
        _ = linux.syscall1(.fsync, @intCast(fd));
        argonrun_log.info("video: saveScreenshot: wrote pre-captured 843520 bytes OK");
        return;
    }

    const base = framebuffer.mmap_ptr orelse {
        argonrun_log.err("video: saveScreenshot: framebuffer.mmap_ptr is null");
        return;
    };
    const src = base[@as(usize, framebuffer.db_page) * framebuffer.mmap_page_stride ..][0..buf_size];

    var i: usize = 0;
    while (i < device.config.screen_width * device.config.screen_height) : (i += 1) {
        const b: u16 = src[i * 4 + 0];
        const g: u16 = src[i * 4 + 1];
        const r: u16 = src[i * 4 + 2];
        const b5: u16 = b >> 3;
        const g6: u16 = g >> 2;
        const r5: u16 = r >> 3;
        const px: u16 = (r5 << 11) | (g6 << 5) | b5;
        framebuffer.screenshot_buf[i * 2 + 0] = @truncate(px);
        framebuffer.screenshot_buf[i * 2 + 1] = @truncate(px >> 8);
    }
    const data = framebuffer.screenshot_buf[0..TOTAL_BYTES];

    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
    if (fd_raw < 0) {
        argonrun_log.err("video: saveScreenshot: open failed");
        return;
    }
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);

    if (!writeAll(fd, data)) {
        argonrun_log.err("video: saveScreenshot: write failed");
        return;
    }

    _ = linux.syscall1(.fsync, @intCast(fd));

    argonrun_log.info("video: saveScreenshot: wrote and synced 843520 bytes OK");
}

test "runner drains the blit worker before shutdown and releases MI_GFX after CRT animation" {
    const source = @embedFile("runner.zig");
    const stop_worker = std.mem.indexOf(u8, source, "video.stopMmaWorker();") orelse return error.TestUnexpectedResult;
    const stop_audio = std.mem.indexOfPos(u8, source, stop_worker, "audio.stopGame();") orelse return error.TestUnexpectedResult;
    const save_state = std.mem.indexOfPos(u8, source, stop_audio, "savestate.saveAndDiscard") orelse return error.TestUnexpectedResult;
    const unload_game = std.mem.indexOfPos(u8, source, save_state, "fns.retro_unload_game();") orelse return error.TestUnexpectedResult;
    const deinit_core = std.mem.indexOfPos(u8, source, unload_game, "fns.retro_deinit();") orelse return error.TestUnexpectedResult;
    const sync = std.mem.indexOfPos(u8, source, deinit_core, "linux.syscall0(.sync);") orelse return error.TestUnexpectedResult;
    const render_shutdown = std.mem.indexOfPos(u8, source, sync, "video.renderCrtShutdown();") orelse return error.TestUnexpectedResult;
    const release_mma = std.mem.indexOfPos(u8, source, render_shutdown, "video.releaseMmaBuffers();") orelse return error.TestUnexpectedResult;

    try std.testing.expect(stop_worker < stop_audio);
    try std.testing.expect(stop_audio < save_state);
    try std.testing.expect(save_state < unload_game);
    try std.testing.expect(unload_game < deinit_core);
    try std.testing.expect(deinit_core < sync);
    try std.testing.expect(sync < render_shutdown);
    try std.testing.expect(render_shutdown < release_mma);
}
