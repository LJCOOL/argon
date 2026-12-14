//! Streams core frames to the display and coordinates the video_* composition and presentation modules.

const neon_ops = @import("video_neon.zig");
const NeonCoreInput = neon_ops.NeonCoreInput;
const NeonViewportGeometry = neon_ops.NeonViewportGeometry;
const stageNeonCoreFrame = neon_ops.stageNeonCoreFrame;
const fillNeonFallbackLuts = neon_ops.fillNeonFallbackLuts;

const crt_anim = @import("video_crt.zig");
const layers = @import("video_layers.zig");
const osd_plan = @import("video_osd_plan.zig");
const requests = @import("video_requests.zig");
const settings_view = @import("video_settings.zig");
const bench_hash = @import("video_bench.zig");
const capture = @import("video_capture.zig");
const display = @import("video_display.zig");
const video_ds = @import("video_ds.zig");
const present = @import("video_present.zig");
const shared = &present.shared;
const settleDeferredPresentFailure = present.settleDeferredPresentFailure;
const disablePresenter = present.disablePresenter;
const presenterStillActive = present.presenterStillActive;
const presentReady = present.presentReady;
const submitVideoBuffer = present.submitVideoBuffer;
const presentFrame = present.presentFrame;
const perf_log = @import("video_perf_log.zig");
const clock = @import("video_clock.zig");
const osd_events = @import("video_osd_events.zig");
const screenshot = @import("video_screenshot.zig");
const video_record = @import("video_record.zig");
const preview_ops = @import("video_preview.zig");

const frame_ops = @import("video_frame.zig");
const SoftwareFrame = frame_ops.SoftwareFrame;
const copyRawCoreFrame = frame_ops.copyRawCoreFrame;
const validateSoftwareFrame = frame_ops.validateSoftwareFrame;

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");
const dev_screenshot = @import("dev_screenshot");
const dev_recording = @import("dev_recording");
const libretro = @import("libretro");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const argonrun_log = @import("runner_log");

const osd = @import("osd");
const UiLayout = @import("ui_layout");
const ff = @import("runner_ff");
const runner_input = @import("runner_input");
const presenter = device.FramePresenter;
const request_types = device.frame_request;
const video_state = @import("video_state.zig");
const display_effect = @import("display_effect");
const scale_mod = @import("scale.zig");

const core_frame = @import("core_frame");

const OverlaySpan = video_state.OverlaySpan;

/// Selects launcher UI scale for OSD geometry without changing core video scaling.
pub fn setUiScale(requested: ?u8) void {
    const session = &video_state.current().session;
    session.requested_ui_scale = requested;
    osd.ensureLayout(UiLayout.init(device.config.screen_width, device.config.screen_height, requested, device.config.default_ui_scale));
}

/// Aggregates the runner-owned video state; the runner binds one instance.
pub const State = video_state.State;

/// Holds per-frame control flags.
pub const Flags = video_state.Flags;

/// Holds frame-timing counters for the performance log.
pub const Perf = video_state.Perf;

/// Routes video entry points to the given state until `unbind`.
pub const bind = video_state.bind;

/// Stops routing video entry points to any state.
pub const unbind = video_state.unbind;

const NUM_PAGES: u32 = 3;

const buf_size: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
const buf_size_pixels: usize = buf_size / @sizeOf(z2d.pixel.ARGB);

/// Counts successful raw snapshots since the video session reset.
pub const RawCaptureStats = video_state.RawCaptureStats;

fn recordRawCapture(total_ns: u64) void {
    const session = &video_state.current().session;
    const perf = &video_state.current().perf;
    perf.raw_capture_count += 1;
    perf.raw_capture_ns_total += total_ns;
    session.raw_capture_lifetime.count += 1;
    session.raw_capture_lifetime.total_ns += total_ns;
}

/// Clears the current performance-log window without changing lifetime totals.
pub fn resetRawCaptureWindow() void {
    const perf = &video_state.current().perf;
    perf.raw_capture_count = 0;
    perf.raw_capture_ns_total = 0;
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
    bench_hash.requestBenchmarkFrameHash(&video_state.current().bench, slot);
}

/// Returns the three checkpoint hashes captured during this video session.
pub fn benchmarkFrameHashes() [3]?u64 {
    return bench_hash.benchmarkFrameHashes(&video_state.current().bench);
}

/// Takes and clears the most recent checkpoint hash cost.
pub fn takeBenchmarkHashCostNs() u64 {
    return bench_hash.takeBenchmarkHashCostNs(&video_state.current().bench);
}

/// Clears checkpoint hashes, pending requests, and one-shot timing state.
pub fn resetBenchmarkFrameHashes() void {
    bench_hash.resetBenchmarkFrameHashes(&video_state.current().bench);
}

/// Requests that the next valid software frame be retained for settings preview.
pub fn requestRawSnapshot() void {
    const osd_state = &video_state.current().osd_state;
    if (osd_state.raw_snapshot_state == .requested) return;
    clearRawSnapshot();
    osd_state.raw_snapshot_state = .requested;
}

/// Starts or continues retaining the latest valid core frame for Save States.
pub fn requestSaveStateFrame(allocator: std.mem.Allocator) void {
    video_state.current().save_state_frame.request(allocator);
}

/// Materializes a native DS preview on demand, or returns the retained generic frame.
pub fn saveStateFrameView() ?core_frame.FrameView {
    const ds = &video_state.current().ds;
    if (ds.staged_preview.pixels != null) {
        presenter.acquireStaging();
        defer presenter.releaseStaging();
        if (ds.staged_preview.composeInto(&ds_capture_layout)) {
            return .{ .width = 512, .height = 384, .format = .xrgb8888, .pixels = std.mem.sliceAsBytes(&ds_capture_layout) };
        }
    }
    return video_state.current().save_state_frame.view();
}

/// Releases a pending capture or retained Save States frame.
pub fn clearSaveStateFrame() void {
    const ds = &video_state.current().ds;
    ds.staged_preview.clear();
    video_state.current().save_state_frame.clear();
}

/// Encodes the retained native frame to its existing `.screenshot.raw` path.
pub fn writeSaveStateFrame(path: [:0]const u8) bool {
    const frame = saveStateFrameView() orelse return false;
    const allocator = video_state.current().save_state_frame.allocator orelse return false;
    const encoded = core_frame.encode(allocator, frame) catch return false;
    defer allocator.free(encoded);

    return capture.writeFileAtomically(path, encoded);
}

/// Reports whether a UI frame must be presented even when nothing changed.
pub fn uiPresentRequired() bool {
    return dev_recording.active() or dev_screenshot.pending();
}

/// Settles a recorded hardware present failure; true when one was pending, so the UI frame must be redrawn.
pub fn settleUiDeferredFailure() bool {
    if (shared.deferred_failure.load(.acquire) == 0) return false;
    present.settleDeferredPresentFailure();
    return true;
}

/// Presents a runner-owned UI canvas through the normal framebuffer/page path; false when nothing was presented.
pub fn presentUiFrame(pixels: []const u32) bool {
    const framebuffer = &video_state.current().framebuffer;
    const recording = dev_recording.active();
    var recorded = false;
    defer if (recording and !recorded) video_record.recordMenuRepeat();
    const pixel_count = buf_size / @sizeOf(u32);
    if (pixels.len < pixel_count) return false;
    settleDeferredPresentFailure();
    const page_count = @max(framebuffer.active_pages, 1);
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % page_count else 0;
    if (!framebuffer.blit_thread.waitUntilPageAvailable(back)) return false;
    const destination = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    @memcpy(destination[0..pixel_count], pixels[0..pixel_count]);
    if (recording) recorded = video_record.recordMenuPage(back);
    submitVideoBuffer(back, dev_screenshot.pending());
    return true;
}

/// Reports whether a retained settings preview frame is ready.
pub fn rawSnapshotReady() bool {
    const osd_state = &video_state.current().osd_state;
    return osd_state.raw_snapshot_state == .ready;
}

/// Cancels a pending settings preview request.
pub fn cancelRawSnapshot() void {
    const osd_state = &video_state.current().osd_state;
    if (osd_state.raw_snapshot_state != .requested) return;
    clearRawSnapshot();
}

/// Discards a retained settings preview frame.
pub fn clearRawSnapshot() void {
    const ds = &video_state.current().ds;
    const osd_state = &video_state.current().osd_state;
    const session = &video_state.current().session;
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
    const session = &video_state.current().session;
    return session.raw_capture_lifetime;
}

fn activeOsdState() osd_plan.OsdState {
    const session = &video_state.current().session;
    return osd_plan.activeOsdState(session.requested_ui_scale);
}

fn effectRequest(active: display_effect.DisplayEffect, input: requests.FrameInput) ?request_types.Effect {
    return requests.effectRequest(active, input);
}

fn prepareSettingsBackground() bool {
    const session = &video_state.current().session;
    return settings_view.prepareSettingsBackground(&session.settings_background_ready);
}

fn captureRawCoreFrame(frame: SoftwareFrame) bool {
    const elapsed_ns = capture.captureRawCoreFrame(frame) orelse {
        cancelRawSnapshot();
        return false;
    };
    recordRawCapture(elapsed_ns);
    return true;
}

fn captureSaveStateFrame(frame: SoftwareFrame) bool {
    const ds = &video_state.current().ds;
    if (!capture.captureSaveStateFrame(frame)) return false;
    ds.staged_preview.clear();
    return true;
}

/// Names why a core frame took the software path, for the one-line path log.
const HardwarePath = enum { accepted, osd_unavailable, capture, crop, gate, dimensions, stride, effect, presenter, inactive, overlay_layer, osd_layer, badge_layer, stage };
var last_hardware_path: ?HardwarePath = null;

/// Logs the core-frame path when it changes, so a log shows which check sent frames to software.
fn noteHardwarePath(path: HardwarePath) void {
    if (last_hardware_path == path) return;
    last_hardware_path = path;
    var buf: [64]u8 = undefined;
    argonrun_log.info(std.fmt.bufPrint(&buf, "video: hardware frame path={s}", .{@tagName(path)}) catch "video: hardware frame path changed");
}

fn rejectHardware(path: HardwarePath) ?*presenter.Frame {
    noteHardwarePath(path);
    return null;
}

fn tryBeginHardwareFrame(frame_input: requests.FrameInput) ?*presenter.Frame {
    const drawn_effect = video_state.drawnEffect(video_state.current());
    var input = frame_input;
    input.crt = drawn_effect == .crt and input.filter == .nearest;
    const framebuffer = &video_state.current().framebuffer;
    const ds = &video_state.current().ds;
    const scale_state = &video_state.current().scale;
    const session = &video_state.current().session;
    const overlay_rects = layers.overlayRectsFor(&session.overlay_rects_cache, .{ .x = input.x_offset, .y = input.y_offset, .width = input.safe_w, .height = input.safe_h });
    const overlay_active = overlay_rects != null;
    const osd_plan_state = activeOsdState();
    const osd_tile = osd_plan.visibleOsdTile(osd_plan_state);
    const badge_active = ff.ff_active;
    if (osd_plan_state == .unavailable) return rejectHardware(.osd_unavailable);
    // A screenshot or recording needs a logical source, which a composing presenter does not keep.
    if (!screenshot.hardwareMayCapture() and (dev_screenshot.pending() or dev_recording.active())) return rejectHardware(.capture);
    if (!requests.hardwareHonorsCrop(scale_state.crop_x, scale_state.crop_y, input.filter, input.crt)) return rejectHardware(.crop);

    if (!requests.frameGateOpen(.{
        .active = shared.presenter_active.load(.acquire),
        .present_ready = presentReady() or present.singlePageReady(),
        .scale_ready = scale_state.scale_ready,
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .safe_w = input.safe_w,
        .safe_h = input.safe_h,
    })) {
        return rejectHardware(.gate);
    }

    const dimensions = requests.coreDimensions(input) orelse return rejectHardware(.dimensions);
    const staging_stride_bytes = presenter.stagingStrideBytes(dimensions.width) orelse return rejectHardware(.stride);
    const staged = request_types.StagedImage{ .width = dimensions.width, .height = dimensions.height, .stride_bytes = staging_stride_bytes };
    const effect = effectRequest(drawn_effect, input) orelse return rejectHardware(.effect);
    const request = requests.coreFrameRequest(input, staged, effect, overlay_rects, osd_tile, badge_active);

    const lease_start_ns = clock.nowNs();
    const lease = presenter.beginFrame(&request);
    const perf = &video_state.current().perf;
    perf.lease_ns_total += clock.nowNs() -| lease_start_ns;
    perf.lease_frames += 1;
    const frame = lease orelse return rejectHardware(.presenter);
    var keep_frame = false;
    defer if (!keep_frame) presenter.cancelFrame(frame);
    if (!presenterStillActive()) return rejectHardware(.inactive);

    ds.staged_preview.clear();
    if (overlay_active and !layers.prepareOverlayLayer(&session.overlay_layer_ready)) return rejectHardware(.overlay_layer);
    if (osd_tile) |tile| if (!layers.prepareTileLayer(tile.pixels, tile.width, tile.height)) return rejectHardware(.osd_layer);
    if (badge_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.get().ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.get().ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        if (!osd.get().ff_badge_tile_ready or !layers.prepareBadgeLayer()) return rejectHardware(.badge_layer);
    }

    if (!requests.stageBegunCore(frame, input, staged, stageNeonCoreFrame)) return rejectHardware(.stage);
    keep_frame = true;
    noteHardwarePath(.accepted);
    return frame;
}

fn tryBeginCardFrame(back: u32, background: []const u8, background_key: u32, tile: ?osd_plan.OsdTile, tile_key: u32, patch: ?CardPatch) ?*presenter.Frame {
    const ds = &video_state.current().ds;
    if (!shared.presenter_active.load(.acquire) or !presentReady()) return null;
    if (!screenshot.hardwareMayCapture() and dev_screenshot.pending()) return null;
    const request = requests.cardFrameRequest(back, osd_plan.tileRect(tile));
    const frame = presenter.beginFrame(&request) orelse return null;
    var keep_frame = false;
    defer if (!keep_frame) presenter.cancelFrame(frame);
    if (!presenterStillActive()) return null;
    ds.staged_preview.clear();
    // Staging and the OSD layer persist between frames; a keyed copy is skipped while the
    // buffer still holds it. Any other writer drops the key, so zero or a miss copies again.
    if (!presenter.stagingHolds(background_key)) {
        if (!presenter.stageFullFrame(frame, background)) return null;
        presenter.markStaging(background_key);
    }
    if (tile) |visible| {
        if (!presenter.layerHolds(.osd, tile_key)) {
            const patched = if (patch) |p| presenter.layerHolds(.osd, p.base_key) and
                layers.updateTileLayerRows(visible.pixels, visible.width, visible.height, p.rows.top, p.rows.bottom) else false;
            if (!patched and !layers.prepareTileLayer(visible.pixels, visible.width, visible.height)) return null;
            presenter.markLayer(.osd, tile_key);
        }
    }
    keep_frame = true;
    return frame;
}

fn queueHardwareFrame(frame: *presenter.Frame, back: u32, screenshot_pending: bool) void {
    const framebuffer = &video_state.current().framebuffer;
    if (!framebuffer.db_enabled) {
        // No page flipping: draw onto the shown page now; a failure falls back to software from the next frame.
        if (presenter.present(frame) != .presented) present.disablePresenter();
        return;
    }
    const capture_screenshot = screenshot_pending and screenshot.hardwareMayCapture() and screenshot.claimScreenshotAtFrameBoundary();
    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[back],
        .len = buf_size,
        .hw_on_error_job = present.handlePresentFailure,
        .hw_on_complete_job = present.releaseJobScreenshotClaim,
        .hw_on_fence_job = if (capture_screenshot) screenshot.capturePendingHardwareFrame else null,
        .hw_callback_page = back,
        .hw_callback_capture_screenshot = capture_screenshot,
        .hw_release_before_pan = true,
    };
    requests.applySubmission(&job, presenter.submission(frame));
    framebuffer.blit_thread.submit(back, job);
}

/// Carries a 600-frame performance log window.
pub const FramePerformanceLog = perf_log.FramePerformanceLog;

/// Formats one 600-frame performance log line.
pub const formatFramePerformanceLog = perf_log.formatFramePerformanceLog;

fn initPresenter() void {
    const framebuffer = &video_state.current().framebuffer;
    const session = &video_state.current().session;
    session.overlay_layer_ready = false;
    session.overlay_rects_cache.valid = false;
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
    const framebuffer = &video_state.current().framebuffer;
    const perf = &video_state.current().perf;
    framebuffer.g_io = io;
    presenter.setIo(io);
    framebuffer.g_allocator = allocator;
    shared.presenter_active.store(false, .release);
    shared.deferred_failure.store(0, .release);
    perf.blit_stage_timing_enabled = if (std.c.getenv("ARGON_BLIT_PROFILE")) |value| std.mem.len(value) > 0 else false;

    try display.open();
    initPresenter();

    display.loadInitialOverlay(overlay_path);
}

/// Replaces decoded overlay pixels from path.
pub fn reloadOverlay(allocator: std.mem.Allocator, path: []const u8) void {
    const session = &video_state.current().session;
    session.settings_background_ready = false;
    display.reloadOverlay(allocator, path, &session.overlay_layer_ready);
    session.overlay_rects_cache.valid = false;
}

/// Returns core dimensions in pixels.
pub fn getBaseDimensions() struct { w: u32, h: u32 } {
    const scale_state = &video_state.current().scale;
    return .{ .w = scale_state.base_w, .h = scale_state.base_h };
}

/// Stops the framebuffer worker without releasing presenter resources.
pub fn stopMmaWorker() void {
    const framebuffer = &video_state.current().framebuffer;
    framebuffer.blit_thread.drainAndStop();
    settleDeferredPresentFailure();
    framebuffer.db_enabled = false;
}

/// Stops blitting and releases mapped pages.
pub fn releaseMmaBuffers() void {
    const framebuffer = &video_state.current().framebuffer;
    const ds = &video_state.current().ds;
    const session = &video_state.current().session;
    session.overlay_layer_ready = false;
    session.overlay_rects_cache.valid = false;
    stopMmaWorker();
    shared.presenter_active.store(false, .release);
    ds.staged_preview.clear();
    presenter.deinit();
    if (framebuffer.mmap_ptr) |p| {
        if (framebuffer.mmap_owned) _ = linux.munmap(p, framebuffer.mmap_size);
        framebuffer.mmap_owned = true;
        framebuffer.blit_thread.pan_hook = null;
        framebuffer.mmap_ptr = null;
        framebuffer.mmap_size = 0;
        framebuffer.mmap_page_stride = 0;
    }
}

/// Releases framebuffer, overlay, and mapping resources.
pub fn deinit() void {
    const framebuffer = &video_state.current().framebuffer;
    const session = &video_state.current().session;
    clearSaveStateFrame();
    releaseMmaBuffers();

    display.releaseOverlay(framebuffer.g_allocator, &session.overlay_layer_ready);
    session.overlay_rects_cache.valid = false;
    if (framebuffer.fb_fd >= 0) {
        _ = linux.close(framebuffer.fb_fd);
        framebuffer.fb_fd = -1;
    }
}

/// Resets scale, OSD, and frame state.
pub fn resetState() void {
    const framebuffer = &video_state.current().framebuffer;
    const ds = &video_state.current().ds;
    const scale_state = &video_state.current().scale;
    const osd_state = &video_state.current().osd_state;
    const session = &video_state.current().session;
    const flags = &video_state.current().flags;
    const perf = &video_state.current().perf;
    session.settings_background_ready = false;
    session.requested_ui_scale = null;
    ds.screens_swapped = false;
    ds.layout = .pip;
    ds.settings_packed_ready = false;
    ds.composing_software = false;
    video_state.resetState(video_state.current());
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
    bench_hash.resetBenchmarkFrameHashes(&video_state.current().bench);
    perf.submission_ns_total = 0;
    scale_state.base_w = 0;
    scale_state.base_h = 0;

    osd.resetFfBadge();
    osd.resetAnimState();
}

/// Samples and resets page-pan timing counters.
pub fn samplePanStats() void {
    const framebuffer = &video_state.current().framebuffer;
    const perf = &video_state.current().perf;
    if (!framebuffer.db_enabled) {
        perf.pan_ns_total = 0;
        perf.pan_frames = 0;
        perf.gpu_ns_total = 0;
        perf.flip_ns_total = 0;
        return;
    }
    const stats = framebuffer.blit_thread.takeStats();
    perf.pan_ns_total = stats.ns_total;
    perf.pan_frames = stats.count;
    perf.gpu_ns_total = stats.gpu_ns_total;
    perf.flip_ns_total = stats.flip_ns_total;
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
    const session = &video_state.current().session;
    session.settings_background_ready = false;
    scale_mod.setScaleParams(scale_mode, aspect_override, geo);
}

/// Selects the display effect used by subsequent video frames.
pub fn setDisplayEffect(effect: display_effect.DisplayEffect) void {
    const session = &video_state.current().session;
    if (video_state.current().effect.active == effect) return;
    session.settings_background_ready = false;
    video_state.current().effect.active = effect;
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
    const ds = &video_state.current().ds;
    ds.screens_swapped = !ds.screens_swapped;
    setDsLayout(ds.layout);
}

/// Selects the DS composition for subsequent frames and recomposes the retained settings preview.
pub fn setDsLayout(layout: osd.DsLayout) void {
    const ds = &video_state.current().ds;
    const osd_state = &video_state.current().osd_state;
    const session = &video_state.current().session;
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
    // Borrowed screens are gone; keep the current page and let the next frame use software.
    disablePresenter();
}

/// Presents borrowed DS screens through hardware or composes the selected layout for software presentation.
pub fn presentNativeDs(native: *const libretro.DsNativeFrame) bool {
    const framebuffer = &video_state.current().framebuffer;
    const ds = &video_state.current().ds;
    const osd_state = &video_state.current().osd_state;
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
    const bench = &video_state.current().bench;
    const framebuffer = &video_state.current().framebuffer;
    const ds = &video_state.current().ds;
    const scale_state = &video_state.current().scale;
    const osd_state = &video_state.current().osd_state;
    const session = &video_state.current().session;
    const flags = &video_state.current().flags;
    const perf = &video_state.current().perf;
    if (native.version != 1 or scale_state.effectiveFilter() != .bilinear) return false;
    if (scale_state.crop_x != 0 or scale_state.crop_y != 0) return false;
    const top = native.top orelse return false;
    const bottom = native.bottom orelse return false;
    if (dev_screenshot.pending() or osd_state.raw_snapshot_state == .requested or
        bench_hash.pendingSlot(bench) != null or video_state.drawnEffect(video_state.current()) != .off) return false;
    // While recording, compose in software so the tick is recorded.
    if (dev_recording.active()) return false;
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
    const tile = osd_plan.visibleOsdTile(state);
    const overlay_rects = layers.overlayRectsFor(&session.overlay_rects_cache, .{ .x = x, .y = y, .width = draw_w, .height = draw_h });
    const overlay = overlay_rects != null;
    // Fast-forward badge preparation follows the standard path.
    if (ff.ff_active) return false;
    const full_page = x == 0 and y == 0 and draw_w == device.config.screen_width and draw_h == device.config.screen_height;
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    if (!framebuffer.blit_thread.waitUntilPageAvailable(back)) return false;
    const request = requests.dualScreenRequest(.{ .x = x, .y = y, .width = draw_w, .height = draw_h }, ds.screens_swapped, ds.layout == .pip, full_page, back, overlay_rects, tile);
    const frame = presenter.beginFrame(&request) orelse return false;
    var held = true;
    defer if (held) presenter.cancelFrame(frame);
    if (!presenterStillActive()) return false;
    if (overlay and !layers.prepareOverlayLayer(&session.overlay_layer_ready)) return false;
    if (tile) |t| if (!layers.prepareTileLayer(t.pixels, t.width, t.height)) return false;
    const staging = presenter.stagingPixels(frame) orelse return false;
    if (staging.len < ds_native.screen_pixels * 2) return false;
    const pixels = staging[0 .. ds_native.screen_pixels * 2];
    const t0 = clock.nowNs();
    defer {
        perf.blit_ns_total += clock.nowNs() - t0;
        perf.blit_frames += 1;
    }
    ds.staged_preview.clear();
    ds_native.packOpaqueMain(pixels, top, bottom, ds.screens_swapped);
    if (runner_input.pointerPosition()) |pointer| {
        ds_native.drawPointer(pixels[ds_native.screen_pixels..], 256, pointer.x, pointer.y, framebuffer.g_osd_bg | 0xff000000, framebuffer.g_osd_accent | 0xff000000);
    }
    const inset_offset: usize = if (ds.screens_swapped) 0 else ds_native.screen_pixels;
    if (ds.layout == .pip) {
        for (pixels[inset_offset..][0..ds_native.screen_pixels]) |*pixel| pixel.* = (pixel.* & 0x00ffffff) | 0x80000000;
    }
    if (video_state.current().save_state_frame.tracking) {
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
    requests.applySubmission(&job, presenter.submission(frame));
    framebuffer.blit_thread.submit(back, job);
    held = false;
    framebuffer.db_page = back;
    if (!ds.native_announced) {
        argonrun_log.info("video: DS native presentation active (two 256x192 screens, hardware scaling)");
        ds.native_announced = true;
    }
    return true;
}

/// Receives each core frame from libretro and presents it on the runner thread.
pub fn videoRefreshCallback(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
) callconv(.c) void {
    const state = video_state.tryCurrent() orelse return;
    const bench = &state.bench;
    const framebuffer = &state.framebuffer;
    const ds = &state.ds;
    const scale_state = &state.scale;
    const osd_state = &state.osd_state;
    const flags = &state.flags;
    const perf = &state.perf;
    settleDeferredPresentFailure();
    // This snapshot controls validation and early skips. Recheck hardware screenshot ownership after beginning the hardware frame.
    const screenshot_requested = dev_screenshot.pending();
    const recording = dev_recording.active();
    // Every tick while recording writes a frame; any path that writes none repeats the last.
    var recorded = false;
    defer if (recording and !recorded) video_record.recordRepeat();
    if (recording and data == null) return;
    const raw_snapshot_pending = osd_state.raw_snapshot_state == .requested;
    const save_state_capture_pending = video_state.current().save_state_frame.tracking;
    const benchmark_hash_slot = bench_hash.pendingSlot(bench);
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

    if (benchmark_hash_slot) |slot| bench_hash.completeRequest(bench, slot, preflight_frame);

    const forced_composition = screenshot_requested or recording;

    if (framebuffer.fb_fd < 0 and !forced_composition) return;

    if (flags.skip_frame and !forced_composition) return;

    if (flags.ff_suppress_present and !forced_composition) return;

    const t0 = clock.nowNs();
    defer {
        perf.blit_ns_total += clock.nowNs() - t0;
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

    var fallback_col_lut: [device.config.screen_width]u32 = undefined;
    var fallback_col_lut_rev: [device.config.screen_width]u32 = undefined;
    var fallback_row_lut: [device.config.screen_height]u32 = undefined;
    var col_lut: []const u32 = undefined;
    var col_lut_rev: []const u32 = undefined;
    var row_lut: []const u32 = undefined;
    if (scale_state.scale_ready) {
        col_lut = scale_state.col_lut[0..];
        col_lut_rev = scale_state.col_lut_rev[0..];
        row_lut = scale_state.row_lut[0..];
    } else {
        if (!fillNeonFallbackLuts(&fallback_col_lut, &fallback_row_lut, w, h, safe_w, safe_h)) return;
        scale_mod.fillPhysicalColumnLut(device.config.panel_orientation, &fallback_col_lut_rev, &fallback_col_lut, safe_w);
        col_lut = fallback_col_lut[0..];
        col_lut_rev = fallback_col_lut_rev[0..];
        row_lut = fallback_row_lut[0..];
    }

    if (!framebuffer.blit_thread.waitUntilPageAvailable(back)) return;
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
        .col_lut = col_lut,
        .col_lut_rev = col_lut_rev,
        .row_lut = row_lut,
    }), back, frame, .{
        .x_offset = x_offset,
        .y_offset = y_offset,
        .draw_w = safe_w,
        .draw_h = safe_h,
        .col_lut = col_lut,
        .row_lut = row_lut,
    })) {
        .hardware => |hardware_frame| {
            queueHardwareFrame(hardware_frame, back, screenshot_requested);
            framebuffer.db_page = back;
            if (recording) recorded = video_record.recordDisplayedMappedPage();
            return;
        },
        .software => {
            if (recording) recorded = video_record.recordPresentedSoftwarePage(back);
            submitVideoBuffer(back, screenshot_requested);
        },
        .failed => return,
    }
}

/// Re-exports the OSD event entry point.
pub const notifyVolumeChange = osd_events.notifyVolumeChange;
/// Re-exports the OSD event entry point.
pub const notifyDiscSwap = osd_events.notifyDiscSwap;
/// Re-exports the OSD event entry point.
pub const notifyBrightnessChange = osd_events.notifyBrightnessChange;
/// Re-exports the OSD event entry point.
pub const notifyControlLayout = osd_events.notifyControlLayout;
/// Re-exports the OSD event entry point.
pub const notifyHintOsd = osd_events.notifyHintOsd;
/// Re-exports the OSD event entry point.
pub const notifyIdleWarning = osd_events.notifyIdleWarning;
/// Re-exports the OSD event entry point.
pub const dismissIdleWarning = osd_events.dismissIdleWarning;
/// Re-exports the OSD event entry point.
pub const setOsdThemeColours = osd_events.setOsdThemeColours;
/// Re-exports the OSD event entry point.
pub const renderBrightnessOsdIfActive = osd_events.renderBrightnessOsdIfActive;
/// Re-exports the OSD event entry point.
pub const renderOsdAnimState = osd_events.renderOsdAnimState;
/// Re-exports the OSD event entry point.
pub const renderOsdIfActive = osd_events.renderOsdIfActive;
/// Re-exports the OSD event entry point.
pub const renderDiscOsdIfActive = osd_events.renderDiscOsdIfActive;

/// Submits the cached settings background with the current animated card.
pub fn compositeAndSubmitSettingsFrame() void {
    settleDeferredPresentFailure();
    if (!prepareSettingsBackground()) {
        // Keep the recording's frame cadence while the backdrop is not ready.
        if (dev_recording.active()) video_record.recordMenuRepeat();
        return;
    }
    const osd_plan_state = activeOsdState();
    const card: ?CardTile = if (osd_plan.visibleOsdTile(osd_plan_state)) |tile| .{ .tile = tile } else null;
    presentCard(settings_view.backgroundBytes(), 0, card, osd_plan_state != .unavailable);
}

/// A menu card laid over a full-screen backdrop.
pub const CardTile = struct {
    /// Straight-alpha pixels and logical rect, as the hardware OSD layer blends them.
    tile: osd_plan.OsdTile,
    /// Premultiplied twin of `tile.pixels` for the CPU blend; null blends `tile` as straight alpha.
    premultiplied: ?[]const u32 = null,
    /// Names the tile's current pixels (see `newContentKey`); zero copies them every frame.
    key: u32 = 0,
    /// How the content named `base_key` differs from `key`: only `rows` changed.
    patch: ?CardPatch = null,
};

/// Tile rows `top..bottom`, bottom exclusive.
pub const RowSpan = struct { top: u32, bottom: u32 };

/// Lets a layer that still holds `base_key` be brought up to date by rewriting only `rows`.
pub const CardPatch = struct { base_key: u32, rows: RowSpan };

var last_content_key: u32 = 0;

/// Returns a fresh nonzero key naming content passed to `presentCardFrame`. Main thread only.
pub fn newContentKey() u32 {
    last_content_key +%= 1;
    if (last_content_key == 0) last_content_key = 1;
    return last_content_key;
}

/// Presents an upright backdrop with a card blended over it, in hardware when the presenter
/// takes the card's rect and on the CPU otherwise. Recording always composes on the CPU.
/// `background_key` names the backdrop's pixels (see `newContentKey`); zero copies them every frame.
pub fn presentCardFrame(background: []const u8, background_key: u32, card: ?CardTile) void {
    settleDeferredPresentFailure();
    presentCard(background, background_key, card, true);
}

fn presentCard(background: []const u8, background_key: u32, card: ?CardTile, hardware_allowed: bool) void {
    const framebuffer = &video_state.current().framebuffer;
    // While recording, compose in software so the page holds the card, and record every submit.
    const recording = dev_recording.active();
    var recorded = false;
    defer if (recording and !recorded) video_record.recordMenuRepeat();
    if (background.len < buf_size) return;
    const page_count = @max(framebuffer.active_pages, 1);
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % page_count else 0;
    if (back >= NUM_PAGES) return;
    if (!framebuffer.blit_thread.waitUntilPageAvailable(back)) return;
    const screenshot_pending = dev_screenshot.pending();
    const tile: ?osd_plan.OsdTile = if (card) |c| c.tile else null;
    if (!recording and hardware_allowed) if (tryBeginCardFrame(back, background[0..buf_size], background_key, tile, if (card) |c| c.key else 0, if (card) |c| c.patch else null)) |frame| {
        queueHardwareFrame(frame, back, screenshot_pending);
        framebuffer.db_page = back;
        return;
    };
    @memcpy(framebuffer.pixel_bufs[back][0..], background[0..buf_size]);
    if (card) |c| {
        if (c.premultiplied) |pixels| {
            const page = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
            settings_view.blendPremultipliedCard(page, c.tile, pixels);
        } else settings_view.blendSettingsCard(back, c.tile);
    }
    if (recording) recorded = video_record.recordMenuPage(back);
    submitVideoBuffer(back, screenshot_pending);
}

/// Runs the timed CRT shutdown transition.
pub const renderCrtShutdown = crt_anim.renderCrtShutdown;
/// Runs the timed CRT wake transition.
pub const renderCrtWake = crt_anim.renderCrtWake;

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
    const framebuffer = &video_state.current().framebuffer;
    const scale_state = &video_state.current().scale;
    if (back >= NUM_PAGES) return false;
    const destination = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    var filtered_geometry = geometry;
    filtered_geometry.filter = scale_state.effectiveFilter();
    filtered_geometry.crt = video_state.drawnEffect(video_state.current()) == .crt;
    return neon_ops.renderNeonBaseFrame(destination, frame, filtered_geometry);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the video clock for regression tests.
    pub const video_clock = clock;
    /// Provides the original declaration for regression tests.
    pub const FF_BADGE_X = osd_plan.FF_BADGE_X;
    pub const badgeX = osd_plan.badgeX;
    /// Provides the original declaration for regression tests.
    pub const FF_BADGE_Y = osd_plan.FF_BADGE_Y;
    /// Provides the original declaration for regression tests.
    pub const FrameInput = requests.FrameInput;
    /// Provides the original declaration for regression tests.
    pub const OsdTile = osd_plan.OsdTile;
    /// Provides the original declaration for regression tests.
    pub const NUM_PAGES = ModuleTestOwner.NUM_PAGES;
    /// Provides the original declaration for regression tests.
    pub const NeonCoreInput = ModuleTestOwner.NeonCoreInput;
    /// Provides the original declaration for regression tests.
    pub const OverlaySpan = ModuleTestOwner.OverlaySpan;
    /// Provides the original declaration for regression tests.
    pub const SETTINGS_CARD_X_LOGICAL = osd_plan.SETTINGS_CARD_X_LOGICAL;
    /// Provides the original declaration for regression tests.
    pub const SoftwareFrame = ModuleTestOwner.SoftwareFrame;
    /// Provides the original declaration for regression tests.
    pub const activeOsdState = ModuleTestOwner.activeOsdState;
    /// Provides the original declaration for regression tests.
    pub const buf_size = ModuleTestOwner.buf_size;
    /// Provides the original declaration for regression tests.
    pub const builtin = ModuleTestOwner.builtin;
    /// Provides the original declaration for regression tests.
    pub const capturePendingHardwareFrame = screenshot.capturePendingHardwareFrame;
    /// Provides the original declaration for regression tests.
    pub const capturedFrameSurfaceFor = screenshot.capturedFrameSurfaceFor;
    /// Provides the original declaration for regression tests.
    pub const copyDisplayedFrameToAnimSourceFor = screenshot.copyDisplayedFrameToAnimSourceFor;
    /// Provides the original declaration for regression tests.
    pub const captureRawCoreFrame = ModuleTestOwner.captureRawCoreFrame;
    /// Provides the original declaration for regression tests.
    pub const claimScreenshotAtFrameBoundary = screenshot.claimScreenshotAtFrameBoundary;
    /// Provides the original declaration for regression tests.
    pub const copyOverlayLayer = layers.copyOverlayLayer;
    /// Provides the original declaration for regression tests.
    pub const copyTileLayer = layers.copyTileLayer;
    pub const copyTileRows = layers.copyTileRows;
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
    pub const fillScanlineRows = frame_ops.fillScanlineRows;
    /// Provides the original declaration for regression tests.
    pub const fillScanlineRowsFor = frame_ops.fillScanlineRowsFor;
    /// Provides the original declaration for regression tests.
    pub const framebuffer = &ModuleTestOwner.video_state.test_state.framebuffer;
    /// Provides the original declaration for regression tests.
    pub const copyMappedPageToTightBuffer = screenshot.copyMappedPageToTightBuffer;
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
    /// Provides the original declaration for regression tests.
    pub const linux = ModuleTestOwner.linux;
    /// Provides the original declaration for regression tests.
    pub const FrameGate = requests.FrameGate;
    /// Provides the original declaration for regression tests.
    pub const finishFailedFrame = present.finishFailedFrame;
    /// Provides the original declaration for regression tests.
    pub const settleDeferredPresentFailure = ModuleTestOwner.settleDeferredPresentFailure;
    /// Provides the original declaration for regression tests.
    pub const stopMmaWorker = ModuleTestOwner.stopMmaWorker;
    /// Provides the original declaration for regression tests.
    pub const frameGateOpen = requests.frameGateOpen;
    /// Provides the original declaration for regression tests.
    pub const handlePresentFailure = present.handlePresentFailure;
    /// Provides the original declaration for regression tests.
    pub const stageBegunCore = requests.stageBegunCore;
    /// Provides the original declaration for regression tests.
    pub const stageCoreFrame = requests.stageCoreFrame;
    /// Provides the original declaration for regression tests.
    pub const tileRect = osd_plan.tileRect;
    /// Provides the original declaration for regression tests.
    pub const pageFlipReady = present.pageFlipReady;
    /// Provides the original declaration for regression tests.
    pub const visibleOsdTile = osd_plan.visibleOsdTile;
    /// Provides the original declaration for regression tests.
    pub const request_types = ModuleTestOwner.request_types;
    /// Provides the original declaration for regression tests.
    pub const coreFrameRequest = requests.coreFrameRequest;
    /// Provides the original declaration for regression tests.
    pub const coreDimensions = requests.coreDimensions;
    /// Provides the original declaration for regression tests.
    pub const settingsFrameRequest = requests.settingsFrameRequest;
    /// Exposes the shared CPU card blend for panel-order tests.
    pub const blendPremultipliedCard = settings_view.blendPremultipliedCard;
    /// Exposes the straight-alpha layer conversion.
    pub const unpremultiplyCard = settings_view.unpremultiplyCard;
    pub const unpremultiplyCardScalar = settings_view.unpremultiplyCardScalar;
    /// Provides the original declaration for regression tests.
    pub const transitionFrameRequest = requests.transitionFrameRequest;
    /// Provides the original declaration for regression tests.
    pub const dualScreenRequest = requests.dualScreenRequest;
    /// Provides the original declaration for regression tests.
    pub const effectRequest = ModuleTestOwner.effectRequest;
    /// Provides the original declaration for regression tests.
    pub const sourceFormat = requests.sourceFormat;
    /// Provides the original declaration for regression tests.
    pub const badgeRect = osd_plan.badgeRect;
    /// Provides the original declaration for regression tests.
    pub const applySubmission = requests.applySubmission;
    /// Provides the original declaration for regression tests.
    pub const presenterStillActive = ModuleTestOwner.presenterStillActive;
    /// Borrows original mutable storage for regression tests.
    pub const presenter_active = &ModuleTestOwner.shared.presenter_active;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
    /// Provides the original declaration for regression tests.
    pub const osd_state = &ModuleTestOwner.video_state.test_state.osd_state;
    /// Provides the original declaration for regression tests.
    pub const prepareCachedOverlayLayer = layers.prepareCachedOverlayLayer;
    /// Provides the original declaration for regression tests.
    pub const presentSoftwareBuffer = present.presentSoftwareBuffer;
    /// Borrows original mutable storage for regression tests.
    pub const raw_capture_lifetime = &ModuleTestOwner.video_state.test_state.session.raw_capture_lifetime;
    /// Borrows the per-frame flags of the test state.
    pub const flags = &ModuleTestOwner.video_state.test_state.flags;
    /// Borrows the timing counters of the test state.
    pub const perf = &ModuleTestOwner.video_state.test_state.perf;
    /// Provides the original declaration for regression tests.
    pub const renderNeonBaseFrame = ModuleTestOwner.renderNeonBaseFrame;
    /// Provides the original declaration for regression tests.
    pub const restoreScreenshotClaim = screenshot.restoreScreenshotClaim;
    /// Provides the original declaration for regression tests.
    pub const scale_state = &ModuleTestOwner.video_state.test_state.scale;
    /// Provides the original declaration for regression tests.
    pub const selectHardwareOrSoftwareFrame = ModuleTestOwner.selectHardwareOrSoftwareFrame;
    /// Provides the original declaration for regression tests.
    pub const stageNeonCoreFrame = ModuleTestOwner.stageNeonCoreFrame;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns = &clock.test_clock.now_ns;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_calls = &clock.test_clock.calls;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_sequence = &clock.test_clock.sequence;
    /// Borrows original mutable storage for regression tests.
    pub const test_now_ns_sequence_index = &clock.test_clock.sequence_index;
    /// Provides the original declaration for regression tests.
    pub const tryBeginHardwareFrame = ModuleTestOwner.tryBeginHardwareFrame;
    /// Provides the original declaration for regression tests.
    pub const prepareSettingsBackground = ModuleTestOwner.prepareSettingsBackground;
    /// Provides the original declaration for regression tests.
    pub const video_state = ModuleTestOwner.video_state;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
