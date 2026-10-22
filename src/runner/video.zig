//! Streams core frames and composes video.

const neon_ops = @import("video_neon.zig");
const NeonCoreInput = neon_ops.NeonCoreInput;
const NeonViewportGeometry = neon_ops.NeonViewportGeometry;
const stageNeonCoreFrame = neon_ops.stageNeonCoreFrame;
const fillNeonFallbackLuts = neon_ops.fillNeonFallbackLuts;
const copyStagedArgbFrameToTightPage = neon_ops.copyStagedArgbFrameToTightPage;

const preview_ops = @import("video_preview.zig");

const overlay_ops = @import("video_overlay.zig");

const frame_ops = @import("video_frame.zig");
const SoftwareFrame = frame_ops.SoftwareFrame;
const copyRawCoreFrame = frame_ops.copyRawCoreFrame;
const validateSoftwareFrameSpan = frame_ops.validateSoftwareFrameSpan;
const validateSoftwareFrame = frame_ops.validateSoftwareFrame;
const benchmarkFrameHash = frame_ops.benchmarkFrameHash;

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");
const dev_screenshot = @import("dev_screenshot");
const libretro = @import("libretro.zig");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const argonrun_log = @import("log.zig");

const osd = @import("osd");
const UiLayout = @import("ui_layout");
const ff = @import("ff.zig");
const runner_input = @import("input.zig");
const presenter = device.FramePresenter;
const video_state = @import("video_state.zig");
const display_effect = @import("display_effect");
var crt_beam_cache: display_effect.CrtBeamCache(device.config.screen_height) = .{};
const scale_mod = @import("scale.zig");
const transition = @import("transition.zig");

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

const MiGfxPlanOrNeonFallback = union(enum) {
    hardware: *presenter.FrameLease,
    software,
    failed,
};

inline fn selectMiGfxPlanOrRenderNeonFallback(
    plan: ?*presenter.FrameLease,
    back: u32,
    frame: SoftwareFrame,
    geometry: NeonViewportGeometry,
) MiGfxPlanOrNeonFallback {
    if (plan) |lease| return .{ .hardware = lease };
    if (!renderNeonBaseFrame(back, frame, geometry)) return .failed;
    return .software;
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
            ds_staged_preview.clear();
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
    ds_staged_preview.clear();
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

/// Materializes a native DS preview on demand, or returns the retained generic frame.
pub fn saveStateFrameView() ?core_frame.FrameView {
    if (ds_staged_preview.pixels != null) {
        presenter.acquireStaging();
        defer presenter.releaseStaging();
        if (ds_staged_preview.composeInto(&ds_capture_layout)) {
            return .{ .width = 512, .height = 384, .format = .xrgb8888, .pixels = std.mem.sliceAsBytes(&ds_capture_layout) };
        }
    }
    return video_state.save_state_frame.view();
}

/// Releases a pending capture or retained Save States frame.
pub fn clearSaveStateFrame() void {
    ds_staged_preview.clear();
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
    settings_background_ready = false;
    ds_settings_packed_ready = false;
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
    filter: osd.ScalingFilter = .nearest,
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
    clear_source: ?presenter.PlanSource = null,
    core_source: ?presenter.PlanSource = null,
    effect_source: ?presenter.PlanSource = null,
    overlay_source: ?presenter.PlanSource = null,
    osd_source: ?presenter.PlanSource = null,
    badge_source: ?presenter.PlanSource = null,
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
    if (width == 0 or height == 0 or width > device.config.screen_width or height > presenter.osdLayerDimensions(device.config.screen_width, device.config.default_ui_scale).height) return false;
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
    const destination = presenter.layerBytes(.overlay) orelse return false;
    const spans = framebuffer.overlay_spans;
    if (spans == null or spans.?.len == 0) {
        @memset(destination, 0);
        return true;
    }
    const pixels = framebuffer.overlay_pixels orelse return false;
    return prepareCachedMiGfxOverlayLayer(destination, spans.?, pixels, &mi_gfx_overlay_ready);
}

fn prepareMiGfxTileLayer(tile: []const z2d.pixel.ARGB, width: u32, height: u32) bool {
    const destination = presenter.layerBytes(.osd) orelse return false;
    const stride_bytes = presenter.layerStrideBytes(.osd) orelse return false;
    return copyMiGfxTileLayer(destination, stride_bytes, tile, width, height);
}

fn prepareMiGfxBadgeLayer() bool {
    const destination = presenter.layerBytes(.badge) orelse return false;
    const stride_bytes = presenter.layerStrideBytes(.badge) orelse return false;
    return copyMiGfxTileLayer(destination, stride_bytes, osd.ff_badge_tile[0..], osd.FF_BADGE_W, osd.BADGE_H);
}

fn miGfxOsdStateForTile(tile: MiGfxTile) MiGfxOsdState {
    if (tile.logical_y >= device.config.screen_height) return .{ .offscreen = tile };

    var visible_tile = tile;
    visible_tile.height = @min(tile.height, device.config.screen_height - tile.logical_y);
    return .{ .visible = visible_tile };
}

fn activeMiGfxOsdState() MiGfxOsdState {
    if (!osd.osdShouldRender()) return .inactive;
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
    lease: *presenter.FrameLease,
    source: ?presenter.PlanSource,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: @TypeOf(@as(presenter.PrimaryOperation, undefined).rotation),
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

fn appendMiGfxOverlaySource(lease: *presenter.FrameLease, source: ?presenter.PlanSource) bool {
    return appendMiGfxBlendSource(lease, source, 0, 0, device.config.screen_width, device.config.screen_height, .none);
}

fn appendMiGfxOsdSource(lease: *presenter.FrameLease, source: ?presenter.PlanSource, tile: MiGfxTile) bool {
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

fn appendMiGfxBadgeSource(lease: *presenter.FrameLease, source: ?presenter.PlanSource) bool {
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

fn appendMiGfxOverlay(lease: *presenter.FrameLease, dst_padd: u64) bool {
    _ = dst_padd;
    if (!miGfxOverlayHasSpans()) return true;
    const source = presenter.layerSource(.overlay, device.config.screen_width, device.config.screen_height, presenter.overlayLayerUsedBytes());
    return appendMiGfxOverlaySource(lease, source);
}

fn appendMiGfxOsd(lease: *presenter.FrameLease, tile: MiGfxTile) bool {
    const stride_bytes = presenter.layerStrideBytes(.osd) orelse return false;
    const used_bytes = std.math.mul(u32, tile.height, stride_bytes) catch return false;
    const source = presenter.layerSource(.osd, tile.width, tile.height, used_bytes);
    return appendMiGfxOsdSource(lease, source, tile);
}

fn appendMiGfxBadge(lease: *presenter.FrameLease) bool {
    const stride_bytes = presenter.layerStrideBytes(.badge) orelse return false;
    const used_bytes = std.math.mul(u32, osd.BADGE_H, stride_bytes) catch return false;
    const source = presenter.layerSource(.badge, osd.FF_BADGE_W, osd.BADGE_H, used_bytes);
    return appendMiGfxBadgeSource(lease, source);
}

fn buildMiGfxFramePlan(
    lease: *presenter.FrameLease,
    input: MiGfxFrameInput,
    resources: MiGfxPlanResources,
) bool {
    lease.plan = .{};
    lease.crt_coverage = null;
    if (input.frame.width == 0 or input.frame.height == 0 or input.draw_w == 0 or input.draw_h == 0 or
        input.safe_w == 0 or input.safe_h == 0 or input.safe_w > input.draw_w or input.safe_h > input.draw_h or
        input.x_offset > device.config.screen_width or input.y_offset > device.config.screen_height or
        input.safe_w > device.config.screen_width - input.x_offset or input.safe_h > device.config.screen_height - input.y_offset)
    {
        return false;
    }

    if (resources.effect == .crt) {
        const rows = crt_beam_cache.prepare(input.frame.height, input.draw_h, input.safe_h) orelse return false;
        var coverage: [device.config.screen_height]u8 = @splat(0);
        for (0..input.safe_h) |row| {
            const physical_y = device.config.screen_height - 1 - input.y_offset - row;
            coverage[physical_y] = rows[row];
        }
        lease.crt_coverage = coverage;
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
    const hardware_scaled = input.filter != .nearest;
    const dimensions = miGfxCoreDimensions(input) orelse return false;
    const primary_dst_x = if (hardware_scaled) destination.x else 0;
    const primary_dst_y = if (hardware_scaled) destination.y else 0;
    const primary_dst_w = if (hardware_scaled) input.safe_w else device.config.screen_width;
    const primary_dst_h = if (hardware_scaled) input.safe_h else device.config.screen_height;
    if (hardware_scaled and (core_source.width != dimensions.width or core_source.height != dimensions.height or input.safe_w != input.draw_w or input.safe_h != input.draw_h)) return false;
    if (!presenter.isValidArgb8888Blit(core_source.width, core_source.height, core_source.stride_bytes, primary_dst_x, primary_dst_y, primary_dst_w, primary_dst_h)) return false;
    if (!lease.plan.append(.{ .primary = .{
        .source = core_source,
        .format = .argb8888,
        .dst_x = primary_dst_x,
        .dst_y = primary_dst_y,
        .dst_w = primary_dst_w,
        .dst_h = primary_dst_h,
        .rotation = if (hardware_scaled) .rotate_180 else .none,
    } })) return false;

    const is_xrgb = input.format == libretro.RETRO_PIXEL_FORMAT_XRGB8888 or hardware_scaled;

    switch (resources.effect) {
        .off => {},
        .crt => {
            const source = resources.effect_source orelse return false;
            const dst_x = if (is_xrgb) destination.x else 0;
            const dst_y = if (is_xrgb) destination.y else 0;
            const dst_w = if (is_xrgb) input.safe_w else device.config.screen_width;
            const dst_h = if (is_xrgb) input.safe_h else device.config.screen_height;
            const rotation: @TypeOf(@as(presenter.PrimaryOperation, undefined).rotation) = if (is_xrgb) .rotate_180 else .none;
            if (!appendMiGfxBlendSource(lease, source, dst_x, dst_y, dst_w, dst_h, rotation)) return false;
        },
        .lcd => {
            const source = resources.effect_source orelse return false;
            const dst_x = if (is_xrgb) destination.x else 0;
            const dst_y = if (is_xrgb) destination.y else 0;
            const dst_w = if (is_xrgb) input.safe_w else device.config.screen_width;
            const dst_h = if (is_xrgb) input.safe_h else device.config.screen_height;
            const rotation: @TypeOf(@as(presenter.PrimaryOperation, undefined).rotation) = if (is_xrgb) .rotate_180 else .none;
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

fn miGfxCoreDimensions(input: MiGfxFrameInput) ?@import("video_filter.zig").PrescaleGeometry {
    return switch (input.filter) {
        .nearest => .{ .width = device.config.screen_width, .height = device.config.screen_height },
        .bilinear => .{ .width = input.frame.width, .height = input.frame.height },
        .sharp_bilinear => @import("video_filter.zig").prescaleGeometry(input.frame.width, input.frame.height, input.draw_w, input.draw_h),
    };
}

fn buildMiGfxPlanThenStageCore(
    lease: *presenter.FrameLease,
    input: MiGfxFrameInput,
    resources: MiGfxPlanResources,
    staging_pixels: []u32,
    stage_core: *const fn ([]u32, NeonCoreInput) bool,
) bool {
    if (!buildMiGfxFramePlan(lease, input, resources)) return false;
    const core_source = resources.core_source orelse return false;
    if (input.filter != .nearest) {
        if (resources.effect == .crt) return neon_ops.stageIntegerCrtFrame(staging_pixels, input.frame, core_source.stride_bytes / @sizeOf(u32), core_source.width, core_source.height);
        return neon_ops.stageIntegerCoreFrame(staging_pixels, input.frame, core_source.stride_bytes / @sizeOf(u32), core_source.width, core_source.height);
    }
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
        .filter = input.filter,
        .crt = resources.effect == .crt,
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
    return presenter.pagePhysicalAddress(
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

fn renderNativeBilinearFallback(page: u32, primary: presenter.PrimaryOperation, source: []const u8) bool {
    if (page >= NUM_PAGES) return false;
    const frame = SoftwareFrame{
        .bytes = source.ptr,
        .width = primary.source.width,
        .height = primary.source.height,
        .pitch = primary.source.stride_bytes,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    if (!validateSoftwareFrameSpan(frame, source.len)) return false;
    if (primary.dst_x > device.config.screen_width or primary.dst_w > device.config.screen_width - primary.dst_x or primary.dst_y > device.config.screen_height or primary.dst_h > device.config.screen_height - primary.dst_y) return false;
    var plan: @import("video_filter.zig").Plan = .{};
    if (!plan.prepare(frame.width, frame.height, primary.dst_w, primary.dst_h, .bilinear)) return false;
    const destination = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[page][0..]);
    @memset(destination, 0xff000000);
    for (0..primary.dst_h) |y| {
        const physical_y = primary.dst_y + primary.dst_h - 1 - y;
        for (0..primary.dst_w) |x| {
            const physical_x = primary.dst_x + primary.dst_w - 1 - x;
            destination[physical_y * device.config.screen_width + physical_x] = plan.sample(frame, @intCast(x), @intCast(y));
        }
    }
    return true;
}

fn presentMiGfxFailureFallback(job: *fb_mod.BlitJob, source: []const u8, source_stride_bytes: usize) bool {
    const page = job.gfx_callback_page;
    const capture_screenshot = job.gfx_callback_capture_screenshot;
    disableMiGfx();
    const copied = blk: {
        if (job.gfx_context) |context| {
            const lease: *presenter.FrameLease = @ptrCast(@alignCast(context));
            if (lease.plan.op_count >= 2 and lease.plan.ops[1] == .primary) {
                const primary = lease.plan.ops[1].primary;
                if (primary.rotation == .rotate_180) break :blk renderNativeBilinearFallback(page, primary, source);
            }
        }
        break :blk copyStagedArgbFrameToFallbackPage(page, source, source_stride_bytes);
    };
    if (!copied) {
        argonrun_log.err("video: could not copy the staged MI_GFX frame for software fallback");
        restoreMiGfxScreenshotClaim(job);
        return false;
    }
    if (job.gfx_context) |context| {
        const lease: *const presenter.FrameLease = @ptrCast(@alignCast(context));
        if (lease.crt_coverage) |coverage| {
            const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[page][0..]);
            for (coverage, 0..) |row_coverage, row| {
                if (row_coverage == 0) continue;
                for (pixels[row * device.config.screen_width ..][0..device.config.screen_width]) |*pixel| {
                    pixel.* = display_effect.attenuatePixelCoverage(pixel.*, row_coverage);
                }
            }
        }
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
    const staging_stride_bytes = presenter.stagingArgb8888StrideBytes(device.config.screen_width) orelse {
        disableMiGfx();
        restoreMiGfxScreenshotClaim(job);
        argonrun_log.err("video: MI_GFX staging stride unavailable for software fallback");
        return;
    };
    const staging = presenter.stagingPtr() orelse {
        disableMiGfx();
        restoreMiGfxScreenshotClaim(job);
        argonrun_log.err("video: MI_GFX staging buffer unavailable for software fallback");
        return;
    };
    const source = @as([*]const u8, @ptrCast(staging))[0..presenter.stagingAllocationBytes()];
    _ = presentMiGfxFailureFallback(job, source, staging_stride_bytes);
}

fn prepareMiGfxEffectSource(input: MiGfxFrameInput) ?presenter.PlanSource {
    switch (video_state.effect.active) {
        .off => return null,
        .crt => switch (if (input.filter != .nearest) libretro.RETRO_PIXEL_FORMAT_XRGB8888 else input.format) {
            libretro.RETRO_PIXEL_FORMAT_XRGB8888 => {
                const coverage = crt_beam_cache.prepare(input.frame.height, input.draw_h, input.safe_h) orelse return null;
                if (!presenter.prepareScanlineMask(coverage)) return null;
                const mask_bytes = std.math.mul(u32, input.safe_h, presenter.scanlineMaskStrideBytes() orelse return null) catch return null;
                return presenter.scanlineMaskSource(input.safe_h, mask_bytes);
            },
            libretro.RETRO_PIXEL_FORMAT_RGB565 => {
                if (input.y_offset > device.config.screen_height or input.safe_h > device.config.screen_height - input.y_offset) return null;
                const rows = crt_beam_cache.prepare(input.frame.height, input.draw_h, input.safe_h) orelse return null;
                var coverage: [device.config.screen_height]u8 = @splat(0);
                const destination_y = device.config.screen_height - input.y_offset - input.safe_h;
                var row: u32 = 0;
                while (row < input.safe_h) : (row += 1) {
                    const draw_row = input.safe_h - 1 - row;
                    coverage[destination_y + row] = rows[draw_row];
                }
                if (!presenter.prepareScanlineMask(coverage[0..])) return null;
                const mask_bytes = std.math.mul(u32, device.config.screen_height, presenter.scanlineMaskStrideBytes() orelse return null) catch return null;
                return presenter.scanlineMaskSource(device.config.screen_height, mask_bytes);
            },
            else => return null,
        },
        .lcd => {
            const col_lut_rev = if (input.col_lut_rev.len != 0) input.col_lut_rev else scale_state.col_lut_rev[0..];
            const row_lut = if (input.row_lut.len != 0) input.row_lut else scale_state.row_lut[0..];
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
            const destination = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565 and input.filter == .nearest)
                miGfxRgb565LcdMaskRequest(input.x_offset, input.y_offset, input.safe_w, input.safe_h)
            else
                MiGfxLcdMaskRequest{
                    .dst_x = miGfxDestinationRect(input.x_offset, input.y_offset, input.safe_w, input.safe_h).x,
                    .dst_y = miGfxDestinationRect(input.x_offset, input.y_offset, input.safe_w, input.safe_h).y,
                    .dst_w = input.safe_w,
                    .dst_h = input.safe_h,
                };
            const rotation: @TypeOf(@as(presenter.PrimaryOperation, undefined).rotation) = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565 and input.filter == .nearest) .none else .rotate_180;
            if (!presenter.prepareLcdMask(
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
            const mask_stride_bytes = presenter.lcdMaskStrideBytes() orelse return null;
            const source_width = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565 and input.filter == .nearest) device.config.screen_width else destination.dst_w;
            const source_height = if (input.format == libretro.RETRO_PIXEL_FORMAT_RGB565 and input.filter == .nearest) device.config.screen_height else input.safe_h;
            const mask_bytes = std.math.mul(u32, source_height, mask_stride_bytes) catch return null;
            return presenter.lcdMaskSource(source_width, source_height, mask_bytes);
        },
    }
}

fn releaseMiGfxFramePlan(context: *anyopaque) callconv(.c) void {
    presenter.releaseFrameLease(context);
}

fn releaseMiGfxFramePlanJob(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    restoreMiGfxScreenshotClaim(job);
}

fn tryBuildMiGfxFramePlan(input: MiGfxFrameInput) ?*presenter.FrameLease {
    const overlay_active = miGfxOverlayHasSpans();
    const osd_plan_state = activeMiGfxOsdState();
    const osd_tile = miGfxVisibleOsdTile(osd_plan_state);
    const badge_active = ff.ff_active;
    const clear_source = presenter.clearSource();
    if (osd_plan_state == .unavailable) return null;

    if (!miGfxFrameEligible(.{
        .hardware_available = mi_gfx_active.load(.acquire),
        .present_ready = miGfxPresentReady(),
        .scale_ready = scale_state.scale_ready,
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .safe_w = input.safe_w,
        .safe_h = input.safe_h,
        .clear_source_available = if (clear_source) |source| presenter.isValidPlanSource(source) else false,
        .overlay_layer_available = presenter.layerBytes(.overlay) != null,
        .osd_layer_available = presenter.layerBytes(.osd) != null,
        .badge_layer_available = presenter.layerBytes(.badge) != null,
        .source_width = input.frame.width,
        .source_height = input.frame.height,
        .overlay_active = overlay_active,
        .effect_active = video_state.effect.active != .off,
        .lcd_effect_active = video_state.effect.active == .lcd,
        .scanline_mask_available = presenter.scanlineMaskAvailable(),
        .lcd_mask_available = presenter.lcdMaskAvailable(),
        .osd_active = miGfxOsdLayerRequired(osd_plan_state),
        .fast_forward_active = badge_active,
    })) return null;

    const lease = presenter.acquireFrameLease() orelse return null;
    var keep_lease = true;
    defer if (keep_lease) presenter.releaseFrameLease(@ptrCast(lease));
    if (!miGfxLeaseStillActive()) return null;

    const dimensions = miGfxCoreDimensions(input) orelse return null;
    const staging_stride_bytes = presenter.stagingArgb8888StrideBytes(dimensions.width) orelse return null;
    const staging = presenter.stagingPtr() orelse return null;
    ds_staged_preview.clear();
    const staging_pixels = @as([*]u32, @ptrCast(@alignCast(staging)))[0 .. presenter.stagingAllocationBytes() / @sizeOf(u32)];
    const source_width = dimensions.width;
    const source_height = dimensions.height;
    const staging_used_bytes = std.math.mul(u32, source_height, staging_stride_bytes) catch return null;
    const core_source = presenter.stagingSource(.argb8888, source_width, source_height, staging_stride_bytes, staging_used_bytes) orelse return null;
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
        .overlay_source = if (overlay_active) presenter.layerSource(.overlay, device.config.screen_width, device.config.screen_height, presenter.overlayLayerUsedBytes()) else null,
        .osd_source = if (osd_tile) |tile| blk: {
            const stride_bytes = presenter.layerStrideBytes(.osd) orelse break :blk null;
            const used_bytes = std.math.mul(u32, tile.height, stride_bytes) catch break :blk null;
            break :blk presenter.layerSource(.osd, tile.width, tile.height, used_bytes);
        } else null,
        .badge_source = if (badge_active) blk: {
            const stride_bytes = presenter.layerStrideBytes(.badge) orelse break :blk null;
            const used_bytes = std.math.mul(u32, osd.BADGE_H, stride_bytes) catch break :blk null;
            break :blk presenter.layerSource(.badge, osd.FF_BADGE_W, osd.BADGE_H, used_bytes);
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

fn tryBuildSettingsMiGfxFramePlan() ?*presenter.FrameLease {
    if (!mi_gfx_active.load(.acquire) or !miGfxPresentReady()) return null;
    const osd_plan_state = activeMiGfxOsdState();
    if (osd_plan_state == .unavailable) return null;
    const tile = miGfxVisibleOsdTile(osd_plan_state);
    const lease = presenter.acquireFrameLease() orelse return null;
    var release_lease = true;
    defer if (release_lease) presenter.releaseFrameLease(@ptrCast(lease));
    if (!miGfxLeaseStillActive()) return null;
    ds_staged_preview.clear();
    if (!presenter.stageFullArgb8888Frame(std.mem.sliceAsBytes(&settings_background))) return null;
    const stride = presenter.stagingArgb8888StrideBytes(device.config.screen_width) orelse return null;
    const source = presenter.stagingSource(.argb8888, device.config.screen_width, device.config.screen_height, stride, stride * device.config.screen_height) orelse return null;
    lease.plan = .{};
    lease.crt_coverage = null;
    lease.plan.clear_required = false;
    if (!lease.plan.append(.{ .primary = .{
        .source = source,
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = device.config.screen_width,
        .dst_h = device.config.screen_height,
        .rotation = .none,
    } })) return null;
    if (tile) |visible| {
        if (!prepareMiGfxTileLayer(visible.pixels, visible.width, visible.height) or
            !appendMiGfxOsd(lease, visible)) return null;
    }
    if (!lease.plan.validate()) return null;
    release_lease = false;
    return lease;
}

fn queueMiGfxFramePlan(lease: *presenter.FrameLease, back: u32, screenshot_pending: bool) void {
    const capture_screenshot = screenshot_pending and claimMiGfxScreenshotAtPlanBoundary();
    framebuffer.blit_thread.submit(back, .{
        .ptr = &framebuffer.pixel_bufs[back],
        .len = buf_size,
        .gfx_submit_plan = presenter.submitFramePlan,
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

var idle_warning_active: bool = false;
var test_now_ns: ?u64 = null;
var test_now_ns_calls: u32 = 0;
var test_now_ns_sequence: ?[]const u64 = null;
var test_now_ns_sequence_index: usize = 0;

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
    if (!presenter.isInitialized()) {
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

    const lease = presenter.acquireFrameLease() orelse {
        disableMiGfx();
        return false;
    };
    var lease_held = true;
    defer if (lease_held) presenter.releaseFrameLease(@ptrCast(lease));

    ds_staged_preview.clear();
    if (!presenter.stageFullArgb8888Frame(framebuffer.pixel_bufs[0][0..])) {
        disableMiGfx();
        return false;
    }

    const stride_bytes = presenter.stagingArgb8888StrideBytes(device.config.screen_width) orelse {
        disableMiGfx();
        return false;
    };
    const used_bytes = std.math.mul(u32, device.config.screen_height, stride_bytes) catch {
        disableMiGfx();
        return false;
    };
    const source = presenter.stagingSource(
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

    const submit_rc = presenter.submitFramePlan(@ptrCast(lease), dst_padd);
    presenter.releaseFrameLease(@ptrCast(lease));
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
    presenter.setLogger(argonrun_log.info);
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
    if (!presenter.loadLibs() or !presenter.initMma()) return;

    mi_gfx_active.store(true, .release);
    argonrun_log.info("video: MI_GFX present active");
}

/// Opens framebuffer resources and loads overlays.
pub fn init(io: std.Io, allocator: std.mem.Allocator, overlay_path: ?[:0]const u8) !void {
    framebuffer.g_io = io;
    presenter.setIo(io);
    framebuffer.g_allocator = allocator;
    framebuffer.fb_phys_addr = 0;
    mi_gfx_active.store(false, .release);
    blit_stage_timing_enabled = if (std.c.getenv("ARGON_BLIT_PROFILE")) |value| std.mem.len(value) > 0 else false;

    framebuffer.active_pages = video_state.DEFAULT_PAGES;
    if (std.c.getenv("ARGON_PAGES")) |pages_env_z| {
        const pages_env = std.mem.span(pages_env_z);
        const parsed = std.fmt.parseInt(u32, pages_env, 10) catch video_state.DEFAULT_PAGES;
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
    const overlay = switch (overlay_ops.decodeOverlay(framebuffer.g_allocator, path.ptr)) {
        .loaded => |data| data,
        .decode_failed => {
            argonrun_log.info("video: overlay decode failed (stbi_load null)");
            return;
        },
        .wrong_size => |size| {
            var size_buf: [80]u8 = undefined;
            const size_msg = std.fmt.bufPrint(&size_buf, "video: overlay rejected, expected {d}x{d} got {d}x{d}", .{ device.config.screen_width, device.config.screen_height, size.width, size.height }) catch "video: overlay rejected (wrong size)";
            argonrun_log.info(size_msg);
            return;
        },
        .allocation_failed => {
            argonrun_log.info("video: overlay alloc failed");
            return;
        },
    };
    framebuffer.overlay_spans = overlay.spans;
    framebuffer.overlay_pixels = overlay.pixels;
    var loaded_buf: [48]u8 = undefined;
    const loaded_msg = std.fmt.bufPrint(&loaded_buf, "video: overlay loaded {d}x{d}", .{ device.config.screen_width, device.config.screen_height }) catch "video: overlay loaded";
    argonrun_log.info(loaded_msg);
}

/// Replaces decoded overlay pixels from path.
pub fn reloadOverlay(allocator: std.mem.Allocator, path: []const u8) void {
    settings_background_ready = false;
    releaseOverlay(allocator);

    if (path.len == 0) return;

    const overlay = switch (overlay_ops.decodeOverlay(allocator, path.ptr)) {
        .loaded => |data| data,
        .decode_failed => {
            argonrun_log.warn("reloadOverlay: stbi_load returned null for overlay");
            return;
        },
        .wrong_size => |size| {
            var sz_buf: [80]u8 = undefined;
            const sz_msg = std.fmt.bufPrint(&sz_buf, "reloadOverlay: overlay rejected, expected {d}x{d} got {d}x{d}", .{ device.config.screen_width, device.config.screen_height, size.width, size.height }) catch "reloadOverlay: overlay rejected (wrong size)";
            argonrun_log.warn(sz_msg);
            return;
        },
        .allocation_failed => {
            argonrun_log.warn("reloadOverlay: overlay alloc failed");
            return;
        },
    };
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
    ds_staged_preview.clear();
    presenter.deinitMma();
    presenter.closeDev();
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
    settings_background_ready = false;
    requested_ui_scale = null;
    ds_screens_swapped = false;
    ds_layout = .pip;
    ds_settings_packed_ready = false;
    ds_composing_software = false;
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

/// Selects interpolation for Fit and Stretch; Integer retains exact pixel replication.
pub fn setScalingFilter(filter: osd.ScalingFilter) void {
    if (scale_state.filter != filter) settings_background_ready = false;
    scale_state.filter = filter;
}

/// Updates scaling geometry and lookup tables.
pub fn setScaleParams(scale_mode: osd.ScaleMode, aspect_override: ?[]const u8, geo: libretro.c.retro_game_geometry) void {
    settings_background_ready = false;
    scale_mod.setScaleParams(scale_mode, aspect_override, geo);
}

/// Selects the display effect used by subsequent video frames.
pub fn setDisplayEffect(effect: display_effect.DisplayEffect) void {
    if (video_state.effect.active == effect) return;
    settings_background_ready = false;
    video_state.effect.active = effect;
}

/// Native DS capture reads runner-owned staging only while holding its source lease.
const ds_native = @import("ds_native_video.zig");
var ds_staged_preview: ds_native.StagedPreview = .{};
var ds_native_announced = false;
var ds_screens_swapped = false;
var ds_layout: osd.DsLayout = .pip;
var ds_composing_software = false;
var ds_swapped_layout: [512 * 384]u32 = undefined;
var ds_software_packed: [ds_native.screen_pixels * 2]u32 = undefined;
var ds_settings_packed: [ds_native.screen_pixels * 2]u32 = undefined;
var ds_settings_packed_ready = false;

/// Toggles DS screens and refreshes any retained settings preview.
pub fn toggleDsScreens() void {
    ds_screens_swapped = !ds_screens_swapped;
    setDsLayout(ds_layout);
}

/// Selects the DS composition for subsequent frames and recomposes the retained settings preview.
pub fn setDsLayout(layout: osd.DsLayout) void {
    settings_background_ready = false;
    ds_layout = layout;
    ds_staged_preview.clear();
    if (ds_settings_packed_ready and osd_state.raw_snapshot_state == .ready) {
        ds_native.composeSelectedLayout(&ds_swapped_layout, &ds_settings_packed, ds_screens_swapped, layout == .single_screen);
        @memcpy(osd_state.raw_core_buf[0..@sizeOf(@TypeOf(ds_swapped_layout))], std.mem.asBytes(&ds_swapped_layout));
    }
}

var ds_pointer_layout: [512 * 384]u32 = undefined;
var ds_capture_layout: [512 * 384]u32 = undefined;

fn handleNativeDsPresentFailure(_: *anyopaque) callconv(.c) void {
    // Borrowed core screens are no longer available here. Keep the previous
    // display page and let the next frame take the standard software path.
    disableMiGfx();
}

/// Presents borrowed DS screens through hardware or composes the selected layout for software presentation.
pub fn presentNativeDs(native: *const libretro.DsNativeFrame) bool {
    if (tryPresentNativeDs(native)) return true;
    if (native.version != 1) return false;
    const top = native.top orelse return false;
    const bottom = native.bottom orelse return false;
    ds_native.pack(&ds_software_packed, top, bottom);
    if (runner_input.pointerPosition()) |pointer| {
        ds_native.drawPointer(ds_software_packed[ds_native.screen_pixels..], 256, pointer.x, pointer.y, framebuffer.g_osd_bg, framebuffer.g_osd_accent);
    }
    if (osd_state.raw_snapshot_state == .requested) {
        @memcpy(&ds_settings_packed, &ds_software_packed);
        ds_settings_packed_ready = true;
    }
    ds_native.composeSelectedLayout(&ds_swapped_layout, &ds_software_packed, ds_screens_swapped, ds_layout == .single_screen);
    ds_composing_software = true;
    defer ds_composing_software = false;
    videoRefreshCallback(@ptrCast(&ds_swapped_layout), 512, 384, 512 * 4);
    return true;
}

fn tryPresentNativeDs(native: *const libretro.DsNativeFrame) bool {
    if (native.version != 1 or scale_state.effectiveFilter() != .bilinear) return false;
    const top = native.top orelse return false;
    const bottom = native.bottom orelse return false;
    if (dev_screenshot.pending() or osd_state.raw_snapshot_state == .requested or
        benchmark_hash_request != null or video_state.effect.active != .off) return false;
    if (skip_frame or ff_suppress_present) return true;
    if (!mi_gfx_active.load(.acquire) or !miGfxPresentReady() or !scale_state.scale_ready or
        framebuffer.fb_fd < 0 or device.config.screen_width < 256 or device.config.screen_height < 384) return false;
    const draw_w = scale_state.scale_draw_w;
    const draw_h = scale_state.scale_draw_h;
    const x = scale_state.scale_x_off;
    const y = scale_state.scale_y_off;
    if (draw_w == 0 or draw_h == 0 or x + draw_w > device.config.screen_width or
        y + draw_h > device.config.screen_height) return false;
    const state = activeMiGfxOsdState();
    if (state == .unavailable) return false;
    const tile = miGfxVisibleOsdTile(state);
    const overlay = miGfxOverlayHasSpans();
    // Fast-forward badge preparation follows the standard path.
    if (ff.ff_active) return false;
    const full_page = x == 0 and y == 0 and draw_w == device.config.screen_width and draw_h == device.config.screen_height;
    const clear = if (full_page) null else presenter.clearSource() orelse return false;
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    framebuffer.blit_thread.waitUntilPageAvailable(back);
    const lease = presenter.acquireFrameLease() orelse return false;
    var held = true;
    defer if (held) presenter.releaseFrameLease(@ptrCast(lease));
    if (!miGfxLeaseStillActive()) return false;
    if (overlay and !prepareMiGfxOverlayLayer()) return false;
    if (tile) |t| if (!prepareMiGfxTileLayer(t.pixels, t.width, t.height)) return false;
    const staging = presenter.stagingPtr() orelse return false;
    const bytes = ds_native.screen_pixels * 2 * 4;
    if (presenter.stagingAllocationBytes() < bytes) return false;
    const pixels = @as([*]u32, @ptrCast(@alignCast(staging)))[0 .. ds_native.screen_pixels * 2];
    const t0 = nowNs();
    defer {
        blit_ns_total += nowNs() - t0;
        blit_frames += 1;
    }
    ds_staged_preview.clear();
    ds_native.pack(pixels, top, bottom);
    if (runner_input.pointerPosition()) |pointer| {
        ds_native.drawPointer(pixels[ds_native.screen_pixels..], 256, pointer.x, pointer.y, framebuffer.g_osd_bg, framebuffer.g_osd_accent);
    }
    const source = presenter.stagingSource(.argb8888, 256, 192, 256 * 4, ds_native.screen_pixels * 4) orelse return false;
    var bottom_source = source;
    bottom_source.padd += ds_native.screen_pixels * 4;
    const main_source = if (ds_screens_swapped) bottom_source else source;
    const inset_source = if (ds_screens_swapped) source else bottom_source;
    const main_offset: usize = if (ds_screens_swapped) ds_native.screen_pixels else 0;
    const inset_offset: usize = if (ds_screens_swapped) 0 else ds_native.screen_pixels;
    for (pixels[main_offset..][0..ds_native.screen_pixels]) |*pixel| pixel.* |= 0xff000000;
    if (ds_layout == .pip) {
        for (pixels[inset_offset..][0..ds_native.screen_pixels]) |*pixel| pixel.* = (pixel.* & 0x00ffffff) | 0x80000000;
    }
    const main_dst = miGfxDestinationRect(x, y, draw_w, draw_h);
    const small_x = (draw_w + 1) / 2;
    const small_y = (draw_h + 1) / 2;
    const small_dst = miGfxDestinationRect(x + small_x, y + small_y, draw_w - small_x, draw_h - small_y);
    lease.plan = .{ .clear_required = !full_page };
    if (clear) |clear_source| if (!lease.plan.append(.{ .primary = .{ .source = clear_source, .format = .argb8888, .dst_x = 0, .dst_y = 0, .dst_w = device.config.screen_width, .dst_h = device.config.screen_height, .rotation = .none } })) return false;
    if (!lease.plan.append(.{ .primary = .{ .source = main_source, .format = .argb8888, .dst_x = main_dst.x, .dst_y = main_dst.y, .dst_w = draw_w, .dst_h = draw_h, .rotation = .rotate_180 } })) return false;
    if (ds_layout == .pip) {
        if (!lease.plan.append(.{ .blend = .{ .source = inset_source, .dst_x = small_dst.x, .dst_y = small_dst.y, .dst_w = draw_w - small_x, .dst_h = draw_h - small_y, .rotation = .rotate_180 } })) return false;
    }
    if (overlay and !appendMiGfxOverlay(lease, miGfxPageAddress(back))) return false;
    if (tile) |t| if (!appendMiGfxOsd(lease, t)) return false;
    if (!lease.plan.validate()) return false;
    if (video_state.save_state_frame.tracking) {
        ds_staged_preview.publish(pixels);
        ds_staged_preview.swapped = ds_screens_swapped;
        ds_staged_preview.single_screen = ds_layout == .single_screen;
    }
    if (!miGfxLeaseStillActive()) return false;
    framebuffer.blit_thread.submit(back, .{
        .ptr = &framebuffer.pixel_bufs[back],
        .len = buf_size,
        .gfx_submit_plan = presenter.submitFramePlan,
        .gfx_dst_padd = miGfxPageAddress(back),
        .gfx_context = @ptrCast(lease),
        .gfx_on_error_job = handleNativeDsPresentFailure,
        .gfx_on_complete_ctx = releaseMiGfxFramePlan,
        .gfx_release_before_pan = true,
    });
    held = false;
    framebuffer.db_page = back;
    if (!ds_native_announced) {
        argonrun_log.info("video: DS native presentation active (two 256x192 screens, MI_GFX scaling)");
        ds_native_announced = true;
    }
    return true;
}

pub fn videoRefreshCallback(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
) callconv(.c) void {
    // This snapshot controls validation and early skips. Recheck hardware screenshot ownership after acquiring the MI_GFX lease.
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

    var frame = if (preflight_pending)
        (preflight_frame orelse return)
    else
        (validateSoftwareFrame(data, width, height, pitch, libretro.env_state.pixel_format) orelse return);

    if (!ds_composing_software and !ds_screens_swapped and frame.width == 512 and frame.height == 384 and frame.format == .xrgb8888) {
        if (runner_input.pointerPosition()) |pointer| {
            copyRawCoreFrame(std.mem.sliceAsBytes(&ds_pointer_layout), frame.bytes[0 .. frame.pitch * frame.height], frame.pitch, 512, 384, 4);
            ds_native.drawPointer(ds_pointer_layout[192 * 512 + 256 ..], 512, pointer.x, pointer.y, framebuffer.g_osd_bg, framebuffer.g_osd_accent);
            frame.bytes = @ptrCast(&ds_pointer_layout);
            frame.pitch = 512 * 4;
        }
    }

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
        .filter = scale_state.effectiveFilter(),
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
    osd.setRunnerBackgroundTint(bg);
    framebuffer.g_osd_bg = bg;
    framebuffer.g_osd_fg = fg;
    framebuffer.g_osd_accent = accent;
    if (changed) osd.invalidateThemeTiles();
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

var settings_background: [device.config.screen_width * device.config.screen_height]u32 align(64) = undefined;
var settings_background_ready = false;

fn prepareSettingsBackground() bool {
    if (osd_state.raw_snapshot_state != .ready) return false;
    const width = osd_state.raw_core_w;
    const height = osd_state.raw_core_h;
    const format: core_frame.PixelFormat = if (osd_state.raw_core_format == .rgb565) .rgb565 else .xrgb8888;
    const count = std.math.mul(usize, width, height) catch return false;
    const size = std.math.mul(usize, count, format.bytesPerPixel()) catch return false;
    if (width == 0 or height == 0 or size > osd_state.raw_core_buf.len or
        osd_state.raw_core_pitch != @as(usize, width) * format.bytesPerPixel()) return false;
    if (settings_background_ready) return true;
    _ = scale_mod.refreshLutsForSourceDimensions(width, height);
    if (!preview_ops.renderCorePreview(&settings_background, .{
        .x = 0,
        .y = 0,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    }, .{ .width = width, .height = height, .format = format, .pixels = osd_state.raw_core_buf[0..size] })) return false;
    std.mem.reverse(u32, &settings_background);
    settings_background_ready = true;
    return true;
}

fn blendSettingsCard(back: u32) void {
    const tile = miGfxVisibleOsdTile(activeMiGfxOsdState()) orelse return;
    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    for (0..tile.height) |y| {
        for (0..tile.width) |x| {
            const logical_x = tile.logical_x + x;
            const logical_y = tile.logical_y + y;
            if (logical_x >= device.config.screen_width or logical_y >= device.config.screen_height) continue;
            const index = (device.config.screen_height - 1 - logical_y) * device.config.screen_width + device.config.screen_width - 1 - logical_x;
            const source: u32 = @bitCast(tile.pixels[y * tile.width + x]);
            const alpha = source >> 24;
            const inverse = 255 - alpha;
            var result: u32 = 0xff000000;
            inline for (.{ 0, 8, 16 }) |shift| {
                const channel = (((source >> shift) & 255) * alpha + ((pixels[index] >> shift) & 255) * inverse) / 255;
                result |= channel << shift;
            }
            pixels[index] = result;
        }
    }
}

/// Submits the cached settings background with the current animated card.
pub fn compositeAndSubmitSettingsFrame() void {
    if (!prepareSettingsBackground()) return;
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    if (back >= NUM_PAGES) return;
    framebuffer.blit_thread.waitUntilPageAvailable(back);
    const screenshot_pending = dev_screenshot.pending();
    if (tryBuildSettingsMiGfxFramePlan()) |lease| {
        queueMiGfxFramePlan(lease, back, screenshot_pending);
        framebuffer.db_page = back;
        return;
    }
    @memcpy(framebuffer.pixel_bufs[back][0..], std.mem.sliceAsBytes(&settings_background));
    blendSettingsCard(back);
    submitVideoBuffer(back, screenshot_pending);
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

    if (!osd.animations_enabled) {
        @memset(&framebuffer.pixel_bufs[0], 0);
        presentFrame();
        return;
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

/// Describes a runner-video preview region in destination pixels.
pub const PreviewRect = preview_ops.PreviewRect;

/// Carries launcher settings used to compose a retained core frame.
pub const CorePreviewSettings = preview_ops.CorePreviewSettings;

/// Draws a native frame using the current viewport, overlay, and display-effect settings.
pub fn renderCorePreview(destination: []u32, rect: PreviewRect, frame: core_frame.FrameView) bool {
    return preview_ops.renderCorePreview(destination, rect, frame);
}

/// Composes a retained frame with temporary launcher settings and restores active game settings afterward.
pub fn renderCorePreviewWithSettings(
    allocator: std.mem.Allocator,
    destination: []u32,
    rect: PreviewRect,
    frame: core_frame.FrameView,
    settings: CorePreviewSettings,
) bool {
    return preview_ops.renderCorePreviewWithSettings(allocator, destination, rect, frame, settings);
}

fn renderNeonBaseFrame(back: u32, frame: SoftwareFrame, geometry: NeonViewportGeometry) bool {
    if (back >= NUM_PAGES) return false;
    const destination = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    var filtered_geometry = geometry;
    filtered_geometry.filter = scale_state.effectiveFilter();
    filtered_geometry.crt = video_state.effect.active == .crt;
    return neon_ops.renderNeonBaseFrame(destination, frame, filtered_geometry);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const FF_BADGE_X = ModuleTestOwner.FF_BADGE_X;
    /// Provides the original declaration for regression tests.
    pub const FF_BADGE_Y = ModuleTestOwner.FF_BADGE_Y;
    /// Provides the original declaration for regression tests.
    pub const MiGfxFrameInfo = ModuleTestOwner.MiGfxFrameInfo;
    /// Provides the original declaration for regression tests.
    pub const MiGfxFrameInput = ModuleTestOwner.MiGfxFrameInput;
    /// Provides the original declaration for regression tests.
    pub const MiGfxPlanResources = ModuleTestOwner.MiGfxPlanResources;
    /// Provides the original declaration for regression tests.
    pub const MiGfxTile = ModuleTestOwner.MiGfxTile;
    /// Provides the original declaration for regression tests.
    pub const NUM_PAGES = ModuleTestOwner.NUM_PAGES;
    /// Provides the original declaration for regression tests.
    pub const NeonCoreInput = ModuleTestOwner.NeonCoreInput;
    /// Provides the original declaration for regression tests.
    pub const OverlaySpan = ModuleTestOwner.OverlaySpan;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_CARD_X_LOGICAL = ModuleTestOwner.SETTINGS_CARD_X_LOGICAL;
    /// Provides the original declaration for regression tests.
    pub const SoftwareFrame = ModuleTestOwner.SoftwareFrame;
    /// Provides the original declaration for regression tests.
    pub const activeMiGfxOsdState = ModuleTestOwner.activeMiGfxOsdState;
    /// Provides the original declaration for regression tests.
    pub const buf_size = ModuleTestOwner.buf_size;
    /// Provides the original declaration for regression tests.
    pub const buildMiGfxFramePlan = ModuleTestOwner.buildMiGfxFramePlan;
    /// Provides the original declaration for regression tests.
    pub const buildMiGfxPlanThenStageCore = ModuleTestOwner.buildMiGfxPlanThenStageCore;
    /// Provides the original declaration for regression tests.
    pub const builtin = ModuleTestOwner.builtin;
    /// Provides the original declaration for regression tests.
    pub const capturePendingMiGfxFrame = ModuleTestOwner.capturePendingMiGfxFrame;
    /// Provides the original declaration for regression tests.
    pub const captureRawCoreFrame = ModuleTestOwner.captureRawCoreFrame;
    /// Provides the original declaration for regression tests.
    pub const claimMiGfxScreenshotAtPlanBoundary = ModuleTestOwner.claimMiGfxScreenshotAtPlanBoundary;
    /// Provides the original declaration for regression tests.
    pub const copyMiGfxOverlayLayer = ModuleTestOwner.copyMiGfxOverlayLayer;
    /// Provides the original declaration for regression tests.
    pub const copyMiGfxTileLayer = ModuleTestOwner.copyMiGfxTileLayer;
    /// Provides the original declaration for regression tests.
    pub const core_frame = ModuleTestOwner.core_frame;
    /// Provides the original declaration for regression tests.
    pub const dev_screenshot = ModuleTestOwner.dev_screenshot;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const display_effect = ModuleTestOwner.display_effect;
    /// Provides the original declaration for regression tests.
    pub const fb_mod = ModuleTestOwner.fb_mod;
    /// Provides the original declaration for regression tests.
    pub const ff = ModuleTestOwner.ff;
    /// Provides the original declaration for regression tests.
    pub const fillMiGfxScanlineRows = ModuleTestOwner.fillMiGfxScanlineRows;
    /// Provides the original declaration for regression tests.
    pub const framebuffer = ModuleTestOwner.framebuffer;
    /// Provides the original declaration for regression tests.
    pub const hardwareCaptureSurface = ModuleTestOwner.hardwareCaptureSurface;
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
    /// Provides the original declaration for regression tests.
    pub const linux = ModuleTestOwner.linux;
    /// Provides the original declaration for regression tests.
    pub const miGfxDestinationRect = ModuleTestOwner.miGfxDestinationRect;
    /// Provides the original declaration for regression tests.
    pub const miGfxFrameEligible = ModuleTestOwner.miGfxFrameEligible;
    /// Provides the original declaration for regression tests.
    pub const miGfxLeaseStillActive = ModuleTestOwner.miGfxLeaseStillActive;
    /// Provides the original declaration for regression tests.
    pub const miGfxRgb565LcdMaskRequest = ModuleTestOwner.miGfxRgb565LcdMaskRequest;
    /// Provides the original declaration for regression tests.
    pub const miGfxShutdownDestinationReady = ModuleTestOwner.miGfxShutdownDestinationReady;
    /// Provides the original declaration for regression tests.
    pub const mi_gfx = ModuleTestOwner.mi_gfx;
    /// Borrows original mutable storage for regression tests.
    pub const mi_gfx_active = &ModuleTestOwner.mi_gfx_active;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
    /// Provides the original declaration for regression tests.
    pub const osd_state = ModuleTestOwner.osd_state;
    /// Provides the original declaration for regression tests.
    pub const prepareCachedMiGfxOverlayLayer = ModuleTestOwner.prepareCachedMiGfxOverlayLayer;
    /// Provides the original declaration for regression tests.
    pub const presentMiGfxFailureFallback = ModuleTestOwner.presentMiGfxFailureFallback;
    /// Provides the original declaration for regression tests.
    pub const presentSoftwareBuffer = ModuleTestOwner.presentSoftwareBuffer;
    /// Borrows original mutable storage for regression tests.
    pub const raw_capture_lifetime = &ModuleTestOwner.raw_capture_lifetime;
    /// Provides the original declaration for regression tests.
    pub const renderNeonBaseFrame = ModuleTestOwner.renderNeonBaseFrame;
    /// Provides the original declaration for regression tests.
    pub const restoreMiGfxScreenshotClaim = ModuleTestOwner.restoreMiGfxScreenshotClaim;
    /// Provides the original declaration for regression tests.
    pub const scale_state = ModuleTestOwner.scale_state;
    /// Provides the original declaration for regression tests.
    pub const selectMiGfxPlanOrRenderNeonFallback = ModuleTestOwner.selectMiGfxPlanOrRenderNeonFallback;
    /// Provides the original declaration for regression tests.
    pub const stageNeonCoreFrame = ModuleTestOwner.stageNeonCoreFrame;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns = &ModuleTestOwner.test_now_ns;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_calls = &ModuleTestOwner.test_now_ns_calls;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_sequence = &ModuleTestOwner.test_now_ns_sequence;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_sequence_index = &ModuleTestOwner.test_now_ns_sequence_index;
    /// Provides the original declaration for regression tests.
    pub const tryBuildMiGfxFramePlan = ModuleTestOwner.tryBuildMiGfxFramePlan;
    /// Provides the original declaration for regression tests.
    pub const prepareSettingsBackground = ModuleTestOwner.prepareSettingsBackground;
    /// Provides the original declaration for regression tests.
    pub const video_state = ModuleTestOwner.video_state;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
