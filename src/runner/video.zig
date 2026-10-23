//! Streams core frames and composes video.

const neon_ops = @import("video_neon.zig");
const NeonCoreInput = neon_ops.NeonCoreInput;
const NeonViewportGeometry = neon_ops.NeonViewportGeometry;
const stageNeonCoreFrame = neon_ops.stageNeonCoreFrame;
const fillNeonFallbackLuts = neon_ops.fillNeonFallbackLuts;

const preview_ops = @import("video_preview.zig");

const overlay_ops = @import("video_overlay.zig");

const frame_ops = @import("video_frame.zig");
const SoftwareFrame = frame_ops.SoftwareFrame;
const copyRawCoreFrame = frame_ops.copyRawCoreFrame;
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
const request_types = device.frame_request;
const FrameRequest = request_types.FrameRequest;
const video_state = @import("video_state.zig");
const display_effect = @import("display_effect");
const scale_mod = @import("scale.zig");
const transition = @import("transition.zig");

const core_frame = @import("core_frame");

const framebuffer = &video_state.framebuffer;
const scale_state = &video_state.scale;
const osd_state = &video_state.osd_state;
const OverlaySpan = video_state.OverlaySpan;

/// Holds state shared with blit worker callbacks.
/// Both fields are atomics; the worker touches nothing else here.
const Shared = struct {
    /// Main stores and loads with acquire/release; the worker clears it when hardware presentation fails.
    presenter_active: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Packed `DeferredFailure` the worker records and the main thread swaps out in `settleDeferredPresentFailure`.
    deferred_failure: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
};

var shared: Shared = .{};

/// Holds main-thread video session state, reset by `init` and `deinit`.
/// The blit worker never reads or writes these fields.
const Session = struct {
    crt_beam_cache: display_effect.CrtBeamCache(device.config.screen_height) = .{},
    requested_ui_scale: ?u8 = null,
    overlay_layer_ready: bool = false,
    raw_capture_lifetime: RawCaptureStats = .{ .count = 0, .total_ns = 0 },
    settings_background_ready: bool = false,
    idle_warning_active: bool = false,
};

var session: Session = .{};

/// Holds benchmark hashing requests and results; main thread only.
const Bench = struct {
    hash_request: ?u2 = null,
    frame_hashes: [3]?u64 = .{ null, null, null },
    hash_cost_ns: u64 = 0,
};

var bench: Bench = .{};

/// Holds native DS presentation state; main thread only.
const DsState = struct {
    staged_preview: ds_native.StagedPreview = .{},
    native_announced: bool = false,
    screens_swapped: bool = false,
    layout: osd.DsLayout = .pip,
    composing_software: bool = false,
    settings_packed_ready: bool = false,
};

var ds: DsState = .{};

/// Overrides the clock for tests; production leaves it unset. Main thread only.
const TestClock = struct {
    now_ns: ?u64 = null,
    calls: u32 = 0,
    sequence: ?[]const u64 = null,
    sequence_index: usize = 0,
};

var test_clock: TestClock = .{};



/// Selects launcher UI scale for OSD geometry without changing core video scaling.
pub fn setUiScale(requested: ?u8) void {
    session.requested_ui_scale = requested;
    osd.ensureLayout(UiLayout.init(device.config.screen_width, device.config.screen_height, requested, device.config.default_ui_scale));
}


/// Holds per-frame control flags.
/// Only the main thread reads or writes them; the blit worker never touches them.
pub const Flags = struct {
    /// Requests skipping the next video frame.
    skip_frame: bool = false,
    /// Suppresses presentation during fast-forward.
    ff_suppress_present: bool = false,
};

/// Process singleton because libretro callbacks and frame pacing reach it without a context.
pub var flags: Flags = .{};

/// Holds frame-timing counters for the performance log.
/// Only the main thread touches them; the blit worker counts separately.
pub const Perf = struct {
    /// Accumulates blit time in nanoseconds.
    blit_ns_total: u64 = 0,
    /// Counts frames included in blit timing.
    blit_frames: u32 = 0,
    /// Accumulates page-pan time in nanoseconds.
    pan_ns_total: u64 = 0,
    /// Counts pages included in pan timing.
    pan_frames: u32 = 0,
    /// Accumulates scaled output production time in nanoseconds.
    scale_ns_total: u64 = 0,
    /// Counts frames included in scaled output timing.
    scale_frames: u32 = 0,
    /// Enables opt-in callback stage timing.
    blit_stage_timing_enabled: bool = false,
    /// Accumulates raw core frame capture time in nanoseconds.
    raw_capture_ns_total: u64 = 0,
    /// Counts successful raw snapshots in the current performance-log window.
    raw_capture_count: u64 = 0,
    /// Accumulates framebuffer submission time in nanoseconds.
    submission_ns_total: u64 = 0,
};

/// Process singleton read by the frame performance log.
pub var perf: Perf = .{};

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



fn recordRawCapture(total_ns: u64) void {
    perf.raw_capture_count += 1;
    perf.raw_capture_ns_total += total_ns;
    session.raw_capture_lifetime.count += 1;
    session.raw_capture_lifetime.total_ns += total_ns;
}

/// Clears the current performance-log window without changing lifetime totals.
pub fn resetRawCaptureWindow() void {
    perf.raw_capture_count = 0;
    perf.raw_capture_ns_total = 0;
}

fn releaseOverlay(allocator: std.mem.Allocator) void {
    session.overlay_layer_ready = false;
    if (framebuffer.overlay_spans) |spans| {
        allocator.free(spans);
        framebuffer.overlay_spans = null;
    }
    if (framebuffer.overlay_pixels) |pixels| {
        allocator.free(pixels);
        framebuffer.overlay_pixels = null;
    }
}

const HardwareOrSoftwareFrame = union(enum) {
    hardware: *presenter.Frame,
    software,
    failed,
};

inline fn selectHardwareOrSoftwareFrame(
    hardware: ?*presenter.Frame,
    back: u32,
    frame: SoftwareFrame,
    geometry: NeonViewportGeometry,
) HardwareOrSoftwareFrame {
    if (hardware) |prepared| return .{ .hardware = prepared };
    if (!renderNeonBaseFrame(back, frame, geometry)) return .failed;
    return .software;
}

/// Requests a one-shot hash of the next valid software frame for a checkpoint.
pub fn requestBenchmarkFrameHash(slot: u2) void {
    if (slot >= bench.frame_hashes.len) return;
    bench.hash_request = slot;
    bench.hash_cost_ns = 0;
}

/// Returns the three checkpoint hashes captured during this video session.
pub fn benchmarkFrameHashes() [3]?u64 {
    return bench.frame_hashes;
}

/// Takes and clears the most recent checkpoint hash cost.
pub fn takeBenchmarkHashCostNs() u64 {
    const cost = bench.hash_cost_ns;
    bench.hash_cost_ns = 0;
    return cost;
}

/// Clears checkpoint hashes, pending requests, and one-shot timing state.
pub fn resetBenchmarkFrameHashes() void {
    bench.hash_request = null;
    bench.frame_hashes = .{ null, null, null };
    bench.hash_cost_ns = 0;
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
            ds.staged_preview.clear();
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
    ds.staged_preview.clear();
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
    if (ds.staged_preview.pixels != null) {
        presenter.acquireStaging();
        defer presenter.releaseStaging();
        if (ds.staged_preview.composeInto(&ds_capture_layout)) {
            return .{ .width = 512, .height = 384, .format = .xrgb8888, .pixels = std.mem.sliceAsBytes(&ds_capture_layout) };
        }
    }
    return video_state.save_state_frame.view();
}

/// Releases a pending capture or retained Save States frame.
pub fn clearSaveStateFrame() void {
    ds.staged_preview.clear();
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
    settleDeferredPresentFailure();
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
    session.settings_background_ready = false;
    ds.settings_packed_ready = false;
    osd_state.raw_snapshot_state = .empty;
    osd_state.raw_core_w = 0;
    osd_state.raw_core_h = 0;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = 0;
}

/// Returns raw snapshot counters since the video session reset.
pub fn rawCaptureStats() RawCaptureStats {
    return session.raw_capture_lifetime;
}

fn fillScanlineRows(
    destination: []u32,
    frame_height: u32,
    y_offset: u32,
    safe_h: u32,
    row_lut: []const u32,
) void {
    fillScanlineRowsFor(device.config.panel_orientation, destination, frame_height, y_offset, safe_h, row_lut);
}

fn fillScanlineRowsFor(
    comptime orientation: device.PanelOrientation,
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
    const dst_y = device.panel_order.rect(orientation, .{ .x = 0, .y = y_offset, .width = 1, .height = safe_h }, 1, frame_height).y;
    var destination_row: u32 = 0;
    while (destination_row < safe_h) : (destination_row += 1) {
        const source_row = row_lut[device.panel_order.index(orientation, destination_row, safe_h)];
        destination[dst_y + destination_row] = source_row;
    }
}

const FrameGate = struct {
    active: bool,
    present_ready: bool,
    scale_ready: bool,
    draw_w: u32,
    draw_h: u32,
    safe_w: u32,
    safe_h: u32,
};

fn frameGateOpen(gate: FrameGate) bool {
    return gate.active and gate.present_ready and gate.scale_ready and
        gate.draw_w > 0 and gate.draw_h > 0 and
        gate.draw_w <= device.config.screen_width and gate.draw_h <= device.config.screen_height and
        gate.safe_w > 0 and gate.safe_h > 0 and gate.safe_w <= gate.draw_w and
        gate.safe_h <= gate.draw_h;
}

const OsdTile = struct {
    pixels: []const z2d.pixel.ARGB,
    width: u32,
    height: u32,
    logical_x: u32,
    logical_y: u32,
};

const OsdState = union(enum) {
    inactive,
    offscreen: OsdTile,
    visible: OsdTile,
    unavailable,
};

const FrameInput = struct {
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

fn copyTileLayer(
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

fn copyOverlayLayer(destination: []u8, spans: []const OverlaySpan, pixels: []const u32) bool {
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

fn overlayHasSpans() bool {
    return if (framebuffer.overlay_spans) |spans| spans.len != 0 else false;
}

fn prepareCachedOverlayLayer(destination: []u8, spans: []const OverlaySpan, pixels: []const u32, ready: *bool) bool {
    if (ready.*) return true;
    if (!copyOverlayLayer(destination, spans, pixels)) return false;
    ready.* = true;
    return true;
}

fn prepareOverlayLayer() bool {
    const destination = presenter.layerBytes(.overlay) orelse return false;
    const spans = framebuffer.overlay_spans;
    if (spans == null or spans.?.len == 0) {
        @memset(destination, 0);
        return true;
    }
    const pixels = framebuffer.overlay_pixels orelse return false;
    return prepareCachedOverlayLayer(destination, spans.?, pixels, &session.overlay_layer_ready);
}

fn prepareTileLayer(tile: []const z2d.pixel.ARGB, width: u32, height: u32) bool {
    const destination = presenter.layerBytes(.osd) orelse return false;
    const stride_bytes = presenter.layerStrideBytes(.osd) orelse return false;
    return copyTileLayer(destination, stride_bytes, tile, width, height);
}

fn prepareBadgeLayer() bool {
    const destination = presenter.layerBytes(.badge) orelse return false;
    const stride_bytes = presenter.layerStrideBytes(.badge) orelse return false;
    return copyTileLayer(destination, stride_bytes, osd.ff_badge_tile[0..], osd.FF_BADGE_W, osd.BADGE_H);
}

fn osdStateForTile(tile: OsdTile) OsdState {
    if (tile.logical_y >= device.config.screen_height) return .{ .offscreen = tile };

    var visible_tile = tile;
    visible_tile.height = @min(tile.height, device.config.screen_height - tile.logical_y);
    return .{ .visible = visible_tile };
}

fn activeOsdState() OsdState {
    if (!osd.osdShouldRender()) return .inactive;
    const ui_layout = UiLayout.init(device.config.screen_width, device.config.screen_height, session.requested_ui_scale, device.config.default_ui_scale);
    osd.ensureLayout(ui_layout);
    if (!osd.usesLegacyFlipTiles(ui_layout)) {
        if (osd.get().active_osd == .none) return .inactive;
        const kind = osd.getActiveCardType();
        const level = if (kind == .disc) osd.get().disc_num_cache else osd.get().osd_level_cache;
        const tile = osd.renderLayoutTile(framebuffer.g_io, framebuffer.g_allocator, ui_layout, kind, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        const pos = osd.layoutTilePosition(ui_layout, kind, osd.get().anim_t, osd.get().anim_state != .dismissing);
        return osdStateForTile(.{
            .pixels = tile.pixels,
            .width = tile.width,
            .height = tile.height,
            .logical_x = pos.x,
            .logical_y = pos.y,
        });
    }
    switch (osd.get().active_osd) {
        .volume, .brightness, .disc, .warning => {
            if (!osd.get().strip_tile_ready) {
                const card_type = osd.getActiveCardType();
                const level = if (card_type == .disc) osd.get().disc_num_cache else osd.get().osd_level_cache;
                osd.renderStripTile(framebuffer.g_io, framebuffer.g_allocator, card_type, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.get().strip_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedStripY(osd.get().anim_t, osd.get().anim_state != .dismissing);
            const tile = OsdTile{
                .pixels = osd.strip_tile[0..],
                .width = osd.STRIP_W,
                .height = osd.STRIP_H,
                .logical_x = 0,
                .logical_y = logical_y,
            };
            return osdStateForTile(tile);
        },
        .hints => {
            if (!osd.get().hints_card_tile_ready) {
                osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .hints, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.get().hints_card_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedHintsCardY(osd.get().anim_t, osd.get().anim_state != .dismissing);
            const tile = OsdTile{
                .pixels = osd.hints_card_tile[0..],
                .width = osd.HINTS_CARD_TILE_W,
                .height = osd.HINTS_CARD_TILE_H,
                .logical_x = HINTS_CARD_X_LOGICAL,
                .logical_y = logical_y,
            };
            return osdStateForTile(tile);
        },
        .settings => {
            if (!osd.get().settings_card_tile_ready) {
                osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .settings, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.get().settings_card_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedSettingsCardY(osd.get().anim_t, osd.get().anim_state != .dismissing);
            const tile = OsdTile{
                .pixels = osd.settings_card_tile[0..],
                .width = osd.SETTINGS_CARD_TILE_W,
                .height = osd.SETTINGS_CARD_TILE_H,
                .logical_x = SETTINGS_CARD_X_LOGICAL,
                .logical_y = logical_y,
            };
            return osdStateForTile(tile);
        },
        .none => return .inactive,
    }
}

fn osdLayerRequired(state: OsdState) bool {
    return switch (state) {
        .inactive, .offscreen => false,
        .visible, .unavailable => true,
    };
}

fn visibleOsdTile(state: OsdState) ?OsdTile {
    return switch (state) {
        .visible => |tile| tile,
        .inactive, .offscreen, .unavailable => null,
    };
}

fn coreDimensions(input: FrameInput) ?@import("video_filter.zig").PrescaleGeometry {
    return switch (input.filter) {
        .nearest => .{ .width = device.config.screen_width, .height = device.config.screen_height },
        .bilinear => .{ .width = input.frame.width, .height = input.frame.height },
        .sharp_bilinear => @import("video_filter.zig").prescaleGeometry(input.frame.width, input.frame.height, input.draw_w, input.draw_h),
    };
}

fn stageCoreFrame(
    staging_pixels: []u32,
    input: FrameInput,
    crt: bool,
    staged: request_types.StagedImage,
    stage_core: *const fn ([]u32, NeonCoreInput) bool,
) bool {
    if (input.filter != .nearest) {
        if (crt) return neon_ops.stageIntegerCrtFrame(staging_pixels, input.frame, staged.stride_bytes / @sizeOf(u32), staged.width, staged.height);
        return neon_ops.stageIntegerCoreFrame(staging_pixels, input.frame, staged.stride_bytes / @sizeOf(u32), staged.width, staged.height);
    }
    const col_lut_rev = if (input.col_lut_rev.len != 0) input.col_lut_rev else scale_state.col_lut_rev[0..];
    const row_lut = if (input.row_lut.len != 0) input.row_lut else scale_state.row_lut[0..];
    return stage_core(staging_pixels, .{
        .frame = input.frame,
        .format = input.format,
        .destination_stride = staged.stride_bytes / @sizeOf(u32),
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .x_offset = input.x_offset,
        .y_offset = input.y_offset,
        .col_lut_rev = col_lut_rev,
        .row_lut = row_lut,
        .filter = input.filter,
        .crt = crt,
    });
}

fn stageBegunCore(
    begun: ?*presenter.Frame,
    input: FrameInput,
    crt: bool,
    staged: request_types.StagedImage,
    stage_core: *const fn ([]u32, NeonCoreInput) bool,
) bool {
    const frame = begun orelse return false;
    const staging_pixels = presenter.stagingPixels(frame) orelse return false;
    return stageCoreFrame(staging_pixels, input, crt, staged, stage_core);
}

fn tileRect(tile: ?OsdTile) ?request_types.Rect {
    const visible = tile orelse return null;
    return .{ .x = visible.logical_x, .y = visible.logical_y, .width = visible.width, .height = visible.height };
}

fn badgeRect() request_types.Rect {
    return .{ .x = FF_BADGE_X, .y = FF_BADGE_Y, .width = osd.FF_BADGE_W, .height = osd.BADGE_H };
}

fn sourceFormat(frame: SoftwareFrame) request_types.PixelFormat {
    return switch (frame.format) {
        .rgb565 => .rgb565,
        .xrgb8888 => .xrgb8888,
    };
}

fn effectRequest(active: display_effect.DisplayEffect, input: FrameInput) ?request_types.Effect {
    return switch (active) {
        .off => .none,
        .crt => .{ .crt = .{ .beam_coverage = session.crt_beam_cache.prepare(input.frame.height, input.draw_h, input.safe_h) orelse return null } },
        .lcd => .{ .lcd = .{
            .source_columns = if (input.col_lut_rev.len != 0) input.col_lut_rev else scale_state.col_lut_rev[0..],
            .source_rows = if (input.row_lut.len != 0) input.row_lut else scale_state.row_lut[0..],
        } },
    };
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
    dev_screenshot.capture(framebuffer.g_io, softwareCaptureSurface(back), dev_screenshot.CaptureOrientation.forPanel(device.config.panel_orientation)) catch {
        argonrun_log.err("video: development screenshot capture failed");
        dev_screenshot.restoreClaim();
        return;
    };
    dev_screenshot.completeClaim();
}

fn disablePresenter() callconv(.c) void {
    shared.presenter_active.store(false, .release);
    argonrun_log.warn("video: hardware present failed; using software fallback");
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

fn capturePendingHardwareFrame(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    if (!job.hw_callback_capture_screenshot) return;
    const page = job.hw_callback_page;

    if (hardwareCaptureSurface(page)) |surface| {
        dev_screenshot.capture(framebuffer.g_io, surface, dev_screenshot.CaptureOrientation.forPanel(device.config.panel_orientation)) catch {
            argonrun_log.err("video: development screenshot capture failed");
            restoreScreenshotClaim(job);
            return;
        };
    } else {
        argonrun_log.err("video: development screenshot capture failed; mapped page unavailable");
        dev_screenshot.completeClaim();
        job.hw_callback_capture_screenshot = false;
        return;
    }
    dev_screenshot.completeClaim();
    job.hw_callback_capture_screenshot = false;
}

fn pageFlipReady() bool {
    return framebuffer.mmap_ptr != null and framebuffer.db_enabled and framebuffer.active_pages >= 2;
}

fn presentReady() bool {
    return pageFlipReady() and presenter.displayReady();
}

fn copyDisplayedMappedPageToAnimSource() bool {
    return copyMappedPageToTightBuffer(framebuffer.db_page, framebuffer.anim_source[0..]);
}

fn presenterStillActive() bool {
    return shared.presenter_active.load(.acquire);
}

fn claimScreenshotAtFrameBoundary() bool {
    return dev_screenshot.claim();
}

fn restoreScreenshotClaim(job: *fb_mod.BlitJob) void {
    if (!job.hw_callback_capture_screenshot) return;
    dev_screenshot.restoreClaim();
    job.hw_callback_capture_screenshot = false;
}

/// Packs a failed hardware frame awaiting software presentation on the main thread.
const DeferredFailure = packed struct(u32) {
    page: u8 = 0,
    capture_screenshot: bool = false,
    valid: bool = false,
    _padding: u22 = 0,
};


/// Records a recovered failed frame from the blit worker without touching display state.
fn finishFailedFrame(job: *fb_mod.BlitJob, recovered: bool) bool {
    const page = job.hw_callback_page;
    const capture_screenshot = job.hw_callback_capture_screenshot;
    disablePresenter();
    if (!recovered) {
        argonrun_log.err("video: could not recover the failed hardware frame for software presentation");
        restoreScreenshotClaim(job);
        return false;
    }
    // The main thread takes over any screenshot claim with the recorded frame.
    job.hw_callback_capture_screenshot = false;
    var current = shared.deferred_failure.load(.acquire);
    while (true) {
        const previous: DeferredFailure = @bitCast(current);
        const next = DeferredFailure{
            .page = @intCast(page),
            .capture_screenshot = capture_screenshot or (previous.valid and previous.capture_screenshot),
            .valid = true,
        };
        current = shared.deferred_failure.cmpxchgWeak(current, @bitCast(next), .acq_rel, .acquire) orelse return true;
    }
}

/// Presents a recorded failed frame in software; call only from the main thread.
fn settleDeferredPresentFailure() void {
    if (shared.deferred_failure.load(.acquire) == 0) return;
    framebuffer.blit_thread.waitUntilIdle();
    const recorded: DeferredFailure = @bitCast(shared.deferred_failure.swap(0, .acq_rel));
    if (!recorded.valid) return;
    const page: u32 = recorded.page;
    presentSoftwareBuffer(page);
    if (recorded.capture_screenshot) {
        dev_screenshot.restoreClaim();
        capturePendingSoftwareFrame(page);
    }
}

fn handlePresentFailure(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    const page = job.hw_callback_page;
    const frame: ?*const presenter.Frame = if (job.hw_context) |held| @ptrCast(@alignCast(held)) else null;
    const recovered = page < NUM_PAGES and presenter.recoverFrame(frame, framebuffer.pixel_bufs[page][0..]);
    _ = finishFailedFrame(job, recovered);
}

fn releaseJobScreenshotClaim(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    restoreScreenshotClaim(job);
}

fn coreFrameRequest(
    input: FrameInput,
    staged: request_types.StagedImage,
    effect: request_types.Effect,
    overlay: bool,
    osd_tile: ?OsdTile,
    badge: bool,
) FrameRequest {
    return .{
        .content = .{ .core = .{
            .source_width = input.frame.width,
            .source_height = input.frame.height,
            .source_format = sourceFormat(input.frame),
            .staged = staged,
            .staging = if (input.filter == .nearest) .cpu_scaled else .device_scaled,
            .viewport = .{
                .x_offset = input.x_offset,
                .y_offset = input.y_offset,
                .draw_width = input.draw_w,
                .draw_height = input.draw_h,
                .safe_width = input.safe_w,
                .safe_height = input.safe_h,
            },
            .effect = effect,
        } },
        .page = input.back,
        .overlay = overlay,
        .osd = tileRect(osd_tile),
        .badge = if (badge) badgeRect() else null,
    };
}

fn settingsFrameRequest(back: u32, tile: ?OsdTile) FrameRequest {
    return .{ .content = .display_image, .page = back, .osd = tileRect(tile) };
}

fn transitionFrameRequest() FrameRequest {
    return .{ .content = .display_image, .page = 0 };
}

fn dualScreenRequest(
    rect: request_types.Rect,
    swapped: bool,
    inset: bool,
    full_display: bool,
    back: u32,
    overlay: bool,
    tile: ?OsdTile,
) FrameRequest {
    return .{
        .content = .{ .dual_screen = .{
            .placement = rect,
            .screen = .{ .width = 256, .height = 192, .stride_bytes = 256 * 4 },
            .swapped = swapped,
            .inset = inset,
            .full_display = full_display,
        } },
        .page = back,
        .overlay = overlay,
        .osd = tileRect(tile),
    };
}

fn tryBeginHardwareFrame(input: FrameInput) ?*presenter.Frame {
    const overlay_active = overlayHasSpans();
    const osd_plan_state = activeOsdState();
    const osd_tile = visibleOsdTile(osd_plan_state);
    const badge_active = ff.ff_active;
    if (osd_plan_state == .unavailable) return null;

    if (!frameGateOpen(.{
        .active = shared.presenter_active.load(.acquire),
        .present_ready = presentReady(),
        .scale_ready = scale_state.scale_ready,
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .safe_w = input.safe_w,
        .safe_h = input.safe_h,
    })) return null;

    const dimensions = coreDimensions(input) orelse return null;
    const staging_stride_bytes = presenter.stagingStrideBytes(dimensions.width) orelse return null;
    const staged = request_types.StagedImage{ .width = dimensions.width, .height = dimensions.height, .stride_bytes = staging_stride_bytes };
    const effect = effectRequest(video_state.effect.active, input) orelse return null;
    const request = coreFrameRequest(input, staged, effect, overlay_active, osd_tile, badge_active);

    const frame = presenter.beginFrame(&request) orelse return null;
    var keep_frame = false;
    defer if (!keep_frame) presenter.cancelFrame(frame);
    if (!presenterStillActive()) return null;

    ds.staged_preview.clear();
    if (overlay_active and !prepareOverlayLayer()) return null;
    if (osd_tile) |tile| if (!prepareTileLayer(tile.pixels, tile.width, tile.height)) return null;
    if (badge_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.get().ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.get().ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        if (!osd.get().ff_badge_tile_ready or !prepareBadgeLayer()) return null;
    }

    if (!stageBegunCore(frame, input, video_state.effect.active == .crt, staged, stageNeonCoreFrame)) return null;
    keep_frame = true;
    return frame;
}

fn tryBeginSettingsFrame(back: u32) ?*presenter.Frame {
    if (!shared.presenter_active.load(.acquire) or !presentReady()) return null;
    const osd_plan_state = activeOsdState();
    if (osd_plan_state == .unavailable) return null;
    const tile = visibleOsdTile(osd_plan_state);
    const request = settingsFrameRequest(back, tile);
    const frame = presenter.beginFrame(&request) orelse return null;
    var keep_frame = false;
    defer if (!keep_frame) presenter.cancelFrame(frame);
    if (!presenterStillActive()) return null;
    ds.staged_preview.clear();
    if (!presenter.stageFullFrame(frame, std.mem.sliceAsBytes(&settings_background))) return null;
    if (tile) |visible| {
        if (!prepareTileLayer(visible.pixels, visible.width, visible.height)) return null;
    }
    keep_frame = true;
    return frame;
}

fn applySubmission(job: *fb_mod.BlitJob, submission: request_types.Submission) void {
    job.hw_submit_plan = submission.run;
    job.hw_dst_padd = submission.token;
    job.hw_context = submission.context;
    job.hw_on_complete_ctx = submission.complete;
}

fn queueHardwareFrame(frame: *presenter.Frame, back: u32, screenshot_pending: bool) void {
    const capture_screenshot = screenshot_pending and claimScreenshotAtFrameBoundary();
    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[back],
        .len = buf_size,
        .hw_on_error_job = handlePresentFailure,
        .hw_on_complete_job = releaseJobScreenshotClaim,
        .hw_on_fence_job = if (capture_screenshot) capturePendingHardwareFrame else null,
        .hw_callback_page = back,
        .hw_callback_capture_screenshot = capture_screenshot,
    };
    applySubmission(&job, presenter.submission(frame));
    framebuffer.blit_thread.submit(back, job);
}


const HINTS_CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.HINTS_CARD_TILE_W) / 2;
const SETTINGS_CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.SETTINGS_CARD_W) / 2;
const CARD_Y_LOGICAL: u32 = device.config.screen_height - osd.CARD_MARGIN_BOTTOM - osd.CARD_H;

const FF_BADGE_X: u32 = 664;
const FF_BADGE_Y: u32 = 8;

fn nowNs() u64 {
    if (test_clock.sequence) |sequence| {
        std.debug.assert(test_clock.sequence_index < sequence.len);
        const value = sequence[test_clock.sequence_index];
        test_clock.sequence_index += 1;
        test_clock.calls += 1;
        return value;
    }
    if (test_clock.now_ns) |value| {
        test_clock.calls += 1;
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
    if (!shared.presenter_active.load(.acquire)) return false;
    if (!presenter.isInitialized()) {
        disablePresenter();
        return false;
    }
    if (!presenter.displayReady() or (framebuffer.mmap_ptr == null and framebuffer.fb_fd < 0)) {
        disablePresenter();
        return false;
    }

    const request = transitionFrameRequest();
    const frame = presenter.beginFrame(&request) orelse {
        disablePresenter();
        return false;
    };

    ds.staged_preview.clear();
    if (!presenter.stageFullFrame(frame, framebuffer.pixel_bufs[0][0..])) {
        presenter.cancelFrame(frame);
        disablePresenter();
        return false;
    }
    if (presenter.present(frame) != .presented) {
        disablePresenter();
        return false;
    }

    if (!fb_mod.panToPageChecked(framebuffer.fb_fd, &framebuffer.db_var_info, 0)) {
        disablePresenter();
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
    settleDeferredPresentFailure();
    if (tryPresentTransitionFrame()) return;
    presentSoftwareBuffer(0);
}

fn refreshFbLineLength() void {
    var finfo: fb_mod.FbFixScreenInfo = undefined;
    const r_fix = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&finfo));
    if (@as(isize, @bitCast(r_fix)) >= 0) {
        framebuffer.fb_line_length = finfo.line_length;
    } else {
        framebuffer.fb_line_length = device.config.screen_width * device.config.bytes_per_pixel;
    }
}

fn initPresenter() void {
    session.overlay_layer_ready = false;
    presenter.setLogger(argonrun_log.info);
    if (presenter.init(.{
        .fd = framebuffer.fb_fd,
        .page_count = framebuffer.active_pages,
        .line_length_bytes = framebuffer.fb_line_length,
        .rows = framebuffer.db_var_info.yres,
        .virtual_rows = framebuffer.db_var_info.yres_virtual,
        .mapped = framebuffer.mmap_ptr != null,
        .buffered = framebuffer.db_enabled,
    })) shared.presenter_active.store(true, .release);
}

/// Opens framebuffer resources and loads overlays.
pub fn init(io: std.Io, allocator: std.mem.Allocator, overlay_path: ?[:0]const u8) !void {
    framebuffer.g_io = io;
    presenter.setIo(io);
    framebuffer.g_allocator = allocator;
    shared.presenter_active.store(false, .release);
    shared.deferred_failure.store(0, .release);
    perf.blit_stage_timing_enabled = if (std.c.getenv("ARGON_BLIT_PROFILE")) |value| std.mem.len(value) > 0 else false;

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
    initPresenter();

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
    session.settings_background_ready = false;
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

/// Stops the framebuffer worker without releasing presenter resources.
pub fn stopMmaWorker() void {
    framebuffer.blit_thread.drainAndStop();
    settleDeferredPresentFailure();
    framebuffer.db_enabled = false;
}

/// Stops blitting and releases mapped pages.
pub fn releaseMmaBuffers() void {
    session.overlay_layer_ready = false;
    stopMmaWorker();
    shared.presenter_active.store(false, .release);
    ds.staged_preview.clear();
    presenter.deinit();
    if (framebuffer.mmap_ptr) |p| {
        _ = linux.munmap(p, framebuffer.mmap_size);
        framebuffer.mmap_ptr = null;
        framebuffer.mmap_size = 0;
        framebuffer.mmap_page_stride = 0;
    }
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
    session.settings_background_ready = false;
    session.requested_ui_scale = null;
    ds.screens_swapped = false;
    ds.layout = .pip;
    ds.settings_packed_ready = false;
    ds.composing_software = false;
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
    session.idle_warning_active = false;
    flags.skip_frame = false;
    flags.ff_suppress_present = false;
    perf.blit_ns_total = 0;
    perf.blit_frames = 0;
    perf.scale_ns_total = 0;
    perf.scale_frames = 0;
    resetRawCaptureWindow();
    session.raw_capture_lifetime = .{ .count = 0, .total_ns = 0 };
    resetBenchmarkFrameHashes();
    perf.submission_ns_total = 0;
    scale_state.base_w = 0;
    scale_state.base_h = 0;

    osd.resetFfBadge();
    osd.resetAnimState();
}

/// Samples and resets page-pan timing counters.
pub fn samplePanStats() void {
    if (!framebuffer.db_enabled) {
        perf.pan_ns_total = 0;
        perf.pan_frames = 0;
        return;
    }
    perf.pan_ns_total = framebuffer.blit_thread.pan_ns_total;
    perf.pan_frames = framebuffer.blit_thread.pan_count;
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
    if (scale_state.filter != filter) session.settings_background_ready = false;
    scale_state.filter = filter;
}

/// Updates scaling geometry and lookup tables.
pub fn setScaleParams(scale_mode: osd.ScaleMode, aspect_override: ?[]const u8, geo: libretro.c.retro_game_geometry) void {
    session.settings_background_ready = false;
    scale_mod.setScaleParams(scale_mode, aspect_override, geo);
}

/// Selects the display effect used by subsequent video frames.
pub fn setDisplayEffect(effect: display_effect.DisplayEffect) void {
    if (video_state.effect.active == effect) return;
    session.settings_background_ready = false;
    video_state.effect.active = effect;
}

/// Native DS capture reads runner-owned staging only while holding its source lease.
const ds_native = @import("ds_native_video.zig");
/// Main-thread scratch holding the swapped DS layout.
var ds_swapped_layout: [512 * 384]u32 = undefined;
/// Main-thread scratch holding packed DS screens for software composition.
var ds_software_packed: [ds_native.screen_pixels * 2]u32 = undefined;
/// Main-thread scratch holding the packed DS settings preview.
var ds_settings_packed: [ds_native.screen_pixels * 2]u32 = undefined;

/// Toggles DS screens and refreshes any retained settings preview.
pub fn toggleDsScreens() void {
    ds.screens_swapped = !ds.screens_swapped;
    setDsLayout(ds.layout);
}

/// Selects the DS composition for subsequent frames and recomposes the retained settings preview.
pub fn setDsLayout(layout: osd.DsLayout) void {
    session.settings_background_ready = false;
    ds.layout = layout;
    ds.staged_preview.clear();
    if (ds.settings_packed_ready and osd_state.raw_snapshot_state == .ready) {
        ds_native.composeSelectedLayout(&ds_swapped_layout, &ds_settings_packed, ds.screens_swapped, layout == .single_screen);
        @memcpy(osd_state.raw_core_buf[0..@sizeOf(@TypeOf(ds_swapped_layout))], std.mem.asBytes(&ds_swapped_layout));
    }
}

/// Main-thread scratch for the DS pointer overlay layout.
var ds_pointer_layout: [512 * 384]u32 = undefined;
/// Main-thread scratch for DS screenshot capture layout.
var ds_capture_layout: [512 * 384]u32 = undefined;

fn handleNativeDsPresentFailure(_: *anyopaque) callconv(.c) void {
    // Borrowed core screens are no longer available here. Keep the previous
    // display page and let the next frame take the standard software path.
    disablePresenter();
}

/// Presents borrowed DS screens through hardware or composes the selected layout for software presentation.
pub fn presentNativeDs(native: *const libretro.DsNativeFrame) bool {
    settleDeferredPresentFailure();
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
        ds.settings_packed_ready = true;
    }
    ds_native.composeSelectedLayout(&ds_swapped_layout, &ds_software_packed, ds.screens_swapped, ds.layout == .single_screen);
    ds.composing_software = true;
    defer ds.composing_software = false;
    videoRefreshCallback(@ptrCast(&ds_swapped_layout), 512, 384, 512 * 4);
    return true;
}

fn tryPresentNativeDs(native: *const libretro.DsNativeFrame) bool {
    if (native.version != 1 or scale_state.effectiveFilter() != .bilinear) return false;
    const top = native.top orelse return false;
    const bottom = native.bottom orelse return false;
    if (dev_screenshot.pending() or osd_state.raw_snapshot_state == .requested or
        bench.hash_request != null or video_state.effect.active != .off) return false;
    if (flags.skip_frame or flags.ff_suppress_present) return true;
    if (!shared.presenter_active.load(.acquire) or !presentReady() or !scale_state.scale_ready or
        framebuffer.fb_fd < 0 or device.config.screen_width < 256 or device.config.screen_height < 384) return false;
    const draw_w = scale_state.scale_draw_w;
    const draw_h = scale_state.scale_draw_h;
    const x = scale_state.scale_x_off;
    const y = scale_state.scale_y_off;
    if (draw_w == 0 or draw_h == 0 or x + draw_w > device.config.screen_width or
        y + draw_h > device.config.screen_height) return false;
    const state = activeOsdState();
    if (state == .unavailable) return false;
    const tile = visibleOsdTile(state);
    const overlay = overlayHasSpans();
    // Fast-forward badge preparation follows the standard path.
    if (ff.ff_active) return false;
    const full_page = x == 0 and y == 0 and draw_w == device.config.screen_width and draw_h == device.config.screen_height;
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    framebuffer.blit_thread.waitUntilPageAvailable(back);
    const request = dualScreenRequest(.{ .x = x, .y = y, .width = draw_w, .height = draw_h }, ds.screens_swapped, ds.layout == .pip, full_page, back, overlay, tile);
    const frame = presenter.beginFrame(&request) orelse return false;
    var held = true;
    defer if (held) presenter.cancelFrame(frame);
    if (!presenterStillActive()) return false;
    if (overlay and !prepareOverlayLayer()) return false;
    if (tile) |t| if (!prepareTileLayer(t.pixels, t.width, t.height)) return false;
    const staging = presenter.stagingPixels(frame) orelse return false;
    if (staging.len < ds_native.screen_pixels * 2) return false;
    const pixels = staging[0 .. ds_native.screen_pixels * 2];
    const t0 = nowNs();
    defer {
        perf.blit_ns_total += nowNs() - t0;
        perf.blit_frames += 1;
    }
    ds.staged_preview.clear();
    ds_native.pack(pixels, top, bottom);
    if (runner_input.pointerPosition()) |pointer| {
        ds_native.drawPointer(pixels[ds_native.screen_pixels..], 256, pointer.x, pointer.y, framebuffer.g_osd_bg, framebuffer.g_osd_accent);
    }
    const main_offset: usize = if (ds.screens_swapped) ds_native.screen_pixels else 0;
    const inset_offset: usize = if (ds.screens_swapped) 0 else ds_native.screen_pixels;
    for (pixels[main_offset..][0..ds_native.screen_pixels]) |*pixel| pixel.* |= 0xff000000;
    if (ds.layout == .pip) {
        for (pixels[inset_offset..][0..ds_native.screen_pixels]) |*pixel| pixel.* = (pixel.* & 0x00ffffff) | 0x80000000;
    }
    if (video_state.save_state_frame.tracking) {
        ds.staged_preview.publish(pixels);
        ds.staged_preview.swapped = ds.screens_swapped;
        ds.staged_preview.single_screen = ds.layout == .single_screen;
    }
    if (!presenterStillActive()) return false;
    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[back],
        .len = buf_size,
        .hw_on_error_job = handleNativeDsPresentFailure,
        .hw_release_before_pan = true,
    };
    applySubmission(&job, presenter.submission(frame));
    framebuffer.blit_thread.submit(back, job);
    held = false;
    framebuffer.db_page = back;
    if (!ds.native_announced) {
        argonrun_log.info("video: DS native presentation active (two 256x192 screens, hardware scaling)");
        ds.native_announced = true;
    }
    return true;
}

pub fn videoRefreshCallback(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
) callconv(.c) void {
    settleDeferredPresentFailure();
    // This snapshot controls validation and early skips. Recheck hardware screenshot ownership after beginning the hardware frame.
    const screenshot_requested = dev_screenshot.pending();
    const raw_snapshot_pending = osd_state.raw_snapshot_state == .requested;
    const save_state_capture_pending = video_state.save_state_frame.tracking;
    const benchmark_hash_slot = bench.hash_request;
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
        bench.hash_request = null;
        bench.hash_cost_ns = 0;
        if (preflight_frame) |software_frame| {
            const hash_start_ns = nowNs();
            bench.frame_hashes[slot] = benchmarkFrameHash(software_frame);
            bench.hash_cost_ns = nowNs() -| hash_start_ns;
        }
    }

    if (framebuffer.fb_fd < 0 and !screenshot_requested) return;

    if (flags.skip_frame and !screenshot_requested) return;

    if (flags.ff_suppress_present and !screenshot_requested) return;

    const t0 = nowNs();
    defer {
        perf.blit_ns_total += nowNs() - t0;
        perf.blit_frames += 1;
    }

    var frame = if (preflight_pending)
        (preflight_frame orelse return)
    else
        (validateSoftwareFrame(data, width, height, pitch, libretro.env_state.pixel_format) orelse return);

    if (!ds.composing_software and !ds.screens_swapped and frame.width == 512 and frame.height == 384 and frame.format == .xrgb8888) {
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
    switch (selectHardwareOrSoftwareFrame(tryBeginHardwareFrame(.{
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
        .hardware => |hardware_frame| {
            queueHardwareFrame(hardware_frame, back, screenshot_requested);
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
    if (osd.get().active_osd == .warning and osd.get().anim_state == .visible) {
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

    const prev_anim_state = osd.get().anim_state;
    const dismissed_type = osd.get().active_osd;
    osd.updateAnimState(@as(i64, @intCast(now_ns)));

    if (prev_anim_state == .dismissing and osd.get().anim_state == .idle) {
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

/// Main-thread settings backdrop pixels; valid while `session.settings_background_ready`.
var settings_background: [device.config.screen_width * device.config.screen_height]u32 align(64) = undefined;

fn toPanelOrder(comptime orientation: device.PanelOrientation, pixels: []u32, width: usize) void {
    std.debug.assert(width != 0 and pixels.len % width == 0);
    const rows = pixels.len / width;
    const reverse_rows = comptime device.panel_order.reversesRows(orientation);
    const reverse_columns = comptime device.panel_order.reversesColumns(orientation);
    if (comptime reverse_rows and reverse_columns) {
        std.mem.reverse(u32, pixels);
        return;
    }
    if (comptime reverse_rows) {
        for (0..rows / 2) |row| {
            const opposite = rows - 1 - row;
            for (0..width) |col| std.mem.swap(u32, &pixels[row * width + col], &pixels[opposite * width + col]);
        }
    }
    if (comptime reverse_columns) {
        for (0..rows) |row| std.mem.reverse(u32, pixels[row * width ..][0..width]);
    }
}

fn panelPixelIndex(comptime orientation: device.PanelOrientation, logical_x: u32, logical_y: u32) usize {
    const physical = device.panel_order.point(orientation, logical_x, logical_y, device.config.screen_width, device.config.screen_height);
    return @as(usize, physical.y) * device.config.screen_width + physical.x;
}

fn prepareSettingsBackground() bool {
    if (osd_state.raw_snapshot_state != .ready) return false;
    const width = osd_state.raw_core_w;
    const height = osd_state.raw_core_h;
    const format: core_frame.PixelFormat = if (osd_state.raw_core_format == .rgb565) .rgb565 else .xrgb8888;
    const count = std.math.mul(usize, width, height) catch return false;
    const size = std.math.mul(usize, count, format.bytesPerPixel()) catch return false;
    if (width == 0 or height == 0 or size > osd_state.raw_core_buf.len or
        osd_state.raw_core_pitch != @as(usize, width) * format.bytesPerPixel()) return false;
    if (session.settings_background_ready) return true;
    _ = scale_mod.refreshLutsForSourceDimensions(width, height);
    if (!preview_ops.renderCorePreview(&settings_background, .{
        .x = 0,
        .y = 0,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    }, .{ .width = width, .height = height, .format = format, .pixels = osd_state.raw_core_buf[0..size] })) return false;
    toPanelOrder(device.config.panel_orientation, &settings_background, device.config.screen_width);
    session.settings_background_ready = true;
    return true;
}

fn blendSettingsCard(back: u32) void {
    const tile = visibleOsdTile(activeOsdState()) orelse return;
    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    for (0..tile.height) |y| {
        for (0..tile.width) |x| {
            const logical_x = tile.logical_x + x;
            const logical_y = tile.logical_y + y;
            if (logical_x >= device.config.screen_width or logical_y >= device.config.screen_height) continue;
            const index = panelPixelIndex(device.config.panel_orientation, @intCast(logical_x), @intCast(logical_y));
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
    settleDeferredPresentFailure();
    if (!prepareSettingsBackground()) return;
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    if (back >= NUM_PAGES) return;
    framebuffer.blit_thread.waitUntilPageAvailable(back);
    const screenshot_pending = dev_screenshot.pending();
    if (tryBeginSettingsFrame(back)) |frame| {
        queueHardwareFrame(frame, back, screenshot_pending);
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
    settleDeferredPresentFailure();

    if (!copyDisplayedMappedPageToAnimSource()) {
        @memcpy(&framebuffer.anim_source, &framebuffer.pixel_bufs[framebuffer.db_page]);
    }

    if (!osd.get().animations_enabled) {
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
    pub const FrameInput = ModuleTestOwner.FrameInput;
    /// Provides the original declaration for regression tests.
    pub const OsdTile = ModuleTestOwner.OsdTile;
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
    pub const activeOsdState = ModuleTestOwner.activeOsdState;
    /// Provides the original declaration for regression tests.
    pub const buf_size = ModuleTestOwner.buf_size;
    /// Provides the original declaration for regression tests.
    pub const builtin = ModuleTestOwner.builtin;
    /// Provides the original declaration for regression tests.
    pub const capturePendingHardwareFrame = ModuleTestOwner.capturePendingHardwareFrame;
    /// Provides the original declaration for regression tests.
    pub const captureRawCoreFrame = ModuleTestOwner.captureRawCoreFrame;
    /// Provides the original declaration for regression tests.
    pub const claimScreenshotAtFrameBoundary = ModuleTestOwner.claimScreenshotAtFrameBoundary;
    /// Provides the original declaration for regression tests.
    pub const copyOverlayLayer = ModuleTestOwner.copyOverlayLayer;
    /// Provides the original declaration for regression tests.
    pub const copyTileLayer = ModuleTestOwner.copyTileLayer;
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
    pub const fillScanlineRows = ModuleTestOwner.fillScanlineRows;
    /// Provides the original declaration for regression tests.
    pub const fillScanlineRowsFor = ModuleTestOwner.fillScanlineRowsFor;
    /// Provides the original declaration for regression tests.
    pub const toPanelOrder = ModuleTestOwner.toPanelOrder;
    /// Provides the original declaration for regression tests.
    pub const panelPixelIndex = ModuleTestOwner.panelPixelIndex;
    /// Provides the original declaration for regression tests.
    pub const framebuffer = ModuleTestOwner.framebuffer;
    /// Provides the original declaration for regression tests.
    pub const hardwareCaptureSurface = ModuleTestOwner.hardwareCaptureSurface;
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
    /// Provides the original declaration for regression tests.
    pub const linux = ModuleTestOwner.linux;
    /// Provides the original declaration for regression tests.
    pub const FrameGate = ModuleTestOwner.FrameGate;
    /// Provides the original declaration for regression tests.
    pub const finishFailedFrame = ModuleTestOwner.finishFailedFrame;
    pub const settleDeferredPresentFailure = ModuleTestOwner.settleDeferredPresentFailure;
    pub const stopMmaWorker = ModuleTestOwner.stopMmaWorker;
    /// Provides the original declaration for regression tests.
    pub const frameGateOpen = ModuleTestOwner.frameGateOpen;
    /// Provides the original declaration for regression tests.
    pub const handlePresentFailure = ModuleTestOwner.handlePresentFailure;
    /// Provides the original declaration for regression tests.
    pub const stageBegunCore = ModuleTestOwner.stageBegunCore;
    /// Provides the original declaration for regression tests.
    pub const stageCoreFrame = ModuleTestOwner.stageCoreFrame;
    /// Provides the original declaration for regression tests.
    pub const tileRect = ModuleTestOwner.tileRect;
    /// Provides the original declaration for regression tests.
    pub const pageFlipReady = ModuleTestOwner.pageFlipReady;
    /// Provides the original declaration for regression tests.
    pub const visibleOsdTile = ModuleTestOwner.visibleOsdTile;
    /// Provides the original declaration for regression tests.
    pub const request_types = ModuleTestOwner.request_types;
    /// Provides the original declaration for regression tests.
    pub const coreFrameRequest = ModuleTestOwner.coreFrameRequest;
    /// Provides the original declaration for regression tests.
    pub const settingsFrameRequest = ModuleTestOwner.settingsFrameRequest;
    /// Provides the original declaration for regression tests.
    pub const transitionFrameRequest = ModuleTestOwner.transitionFrameRequest;
    /// Provides the original declaration for regression tests.
    pub const dualScreenRequest = ModuleTestOwner.dualScreenRequest;
    /// Provides the original declaration for regression tests.
    pub const effectRequest = ModuleTestOwner.effectRequest;
    /// Provides the original declaration for regression tests.
    pub const sourceFormat = ModuleTestOwner.sourceFormat;
    /// Provides the original declaration for regression tests.
    pub const badgeRect = ModuleTestOwner.badgeRect;
    /// Provides the original declaration for regression tests.
    pub const applySubmission = ModuleTestOwner.applySubmission;
    /// Provides the original declaration for regression tests.
    pub const presenterStillActive = ModuleTestOwner.presenterStillActive;
    /// Borrows original mutable storage for regression tests.
    pub const presenter_active = &ModuleTestOwner.shared.presenter_active;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
    /// Provides the original declaration for regression tests.
    pub const osd_state = ModuleTestOwner.osd_state;
    /// Provides the original declaration for regression tests.
    pub const prepareCachedOverlayLayer = ModuleTestOwner.prepareCachedOverlayLayer;
    /// Provides the original declaration for regression tests.
    pub const presentSoftwareBuffer = ModuleTestOwner.presentSoftwareBuffer;
    /// Borrows original mutable storage for regression tests.
    pub const raw_capture_lifetime = &ModuleTestOwner.session.raw_capture_lifetime;
    /// Provides the original declaration for regression tests.
    pub const renderNeonBaseFrame = ModuleTestOwner.renderNeonBaseFrame;
    /// Provides the original declaration for regression tests.
    pub const restoreScreenshotClaim = ModuleTestOwner.restoreScreenshotClaim;
    /// Provides the original declaration for regression tests.
    pub const scale_state = ModuleTestOwner.scale_state;
    /// Provides the original declaration for regression tests.
    pub const selectHardwareOrSoftwareFrame = ModuleTestOwner.selectHardwareOrSoftwareFrame;
    /// Provides the original declaration for regression tests.
    pub const stageNeonCoreFrame = ModuleTestOwner.stageNeonCoreFrame;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns = &ModuleTestOwner.test_clock.now_ns;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_calls = &ModuleTestOwner.test_clock.calls;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_sequence = &ModuleTestOwner.test_clock.sequence;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_sequence_index = &ModuleTestOwner.test_clock.sequence_index;
    /// Provides the original declaration for regression tests.
    pub const tryBeginHardwareFrame = ModuleTestOwner.tryBeginHardwareFrame;
    /// Provides the original declaration for regression tests.
    pub const prepareSettingsBackground = ModuleTestOwner.prepareSettingsBackground;
    /// Provides the original declaration for regression tests.
    pub const video_state = ModuleTestOwner.video_state;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
