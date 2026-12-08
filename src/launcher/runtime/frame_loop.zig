//! Coordinates launcher frame preparation, presentation, and input scheduling.

const std = @import("std");
const easing = @import("easing");
const linux = std.os.linux;
const device = @import("device");
const dev_screenshot = @import("dev_screenshot");
const dev_recording = @import("dev_recording");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const input_mod = @import("input");
const input_dispatch = @import("input_dispatch");
const screen_mod = @import("screen");
const render_mod = @import("render_dispatch");
const render_frame = @import("render_frame");
const atlas = @import("atlas");
const chrome = @import("chrome");
const footer = @import("footer");
const osd = @import("osd");
const idle = @import("idle");
const runner = @import("runner");
const scheduler = @import("scheduler");
const input_runtime = @import("input_runtime");
const launch_runtime = @import("launch_runtime");
const art_schedule = @import("art_schedule");
const art_frame_plan = @import("art_frame_plan");
const cover_pool = @import("cover_pool");
const background_cache = @import("background_cache");
const art_worker_mod = @import("art_worker");
const boot = @import("boot");
const daemon = @import("daemon");
const vol_brt = @import("vol_brt");
const control_ops_contract = @import("control_ops_contract");

const log = @import("log");

const FRAME_NS: i64 = 16_666_667;
const FRAME_POLL_MS: i32 = 16;
const ANIM_DURATION: f32 = 0.12;
const PERF_WINDOW: u32 = 60;
const COMPLETION_CAPACITY: usize = 4;
const buf_size = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;

fn activeLayout(ctx: *const input_dispatch.Ctx) render_frame.Layout {
    return render_frame.Layout.init(device.config.screen_width, device.config.screen_height, ctx.ui_scale, device.config.default_ui_scale);
}

fn prepareChrome(ctx: *input_dispatch.Ctx, surface: *z2d.Surface, layout: render_frame.Layout, layered: bool, header_y: f64, footer_y: f64) ?chrome.OsdStripFrame {
    const strip = chrome.prepareOsdStrip(ctx, layout);
    if (layered) {
        const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
        chrome.drawTintOverlay(ctx, pixels, layout, header_y, footer_y);
    } else {
        chrome.drawTints(ctx, surface, layout, header_y, footer_y);
    }
    return strip;
}

const TargetOrientation = enum { software, hardware };

fn renderTargetOrientation(has_hardware_lease: bool) TargetOrientation {
    return if (has_hardware_lease) .hardware else .software;
}

fn appliesPanelOrder(has_hardware_lease: bool) bool {
    return appliesPanelOrderFor(device.config.panel_orientation, has_hardware_lease);
}

fn appliesPanelOrderFor(comptime panel: device.PanelOrientation, has_hardware_lease: bool) bool {
    return renderTargetOrientation(has_hardware_lease) == .software and device.panel_order.reversesRows(panel);
}

fn screenshotOrientation(has_hardware_lease: bool) dev_screenshot.CaptureOrientation {
    return screenshotOrientationFor(device.config.panel_orientation, has_hardware_lease);
}

fn screenshotOrientationFor(comptime panel: device.PanelOrientation, has_hardware_lease: bool) dev_screenshot.CaptureOrientation {
    return if (has_hardware_lease) .logical else dev_screenshot.CaptureOrientation.forPanel(panel);
}

fn recordingOrientation(has_hardware_lease: bool) dev_recording.Orientation {
    return recordingOrientationFor(device.config.panel_orientation, has_hardware_lease);
}

fn recordingOrientationFor(comptime panel: device.PanelOrientation, has_hardware_lease: bool) dev_recording.Orientation {
    return switch (screenshotOrientationFor(panel, has_hardware_lease)) {
        .logical => .logical,
        .panel_reversed => .panel_reversed,
    };
}

fn copyBackgroundForTarget(
    destination: []z2d.pixel.ARGB,
    logical_pixels: []const z2d.pixel.ARGB,
    applies_panel_order: bool,
) void {
    copyBackgroundForTargetFor(device.config.panel_orientation, destination, logical_pixels, applies_panel_order);
}

fn copyBackgroundForTargetFor(
    comptime panel: device.PanelOrientation,
    destination: []z2d.pixel.ARGB,
    logical_pixels: []const z2d.pixel.ARGB,
    reorder_for_panel: bool,
) void {
    const width = @as(usize, device.config.screen_width);
    const height = @as(usize, device.config.screen_height);
    const pixel_count = width * height;
    if (destination.len < pixel_count or logical_pixels.len < pixel_count) return;

    if (!reorder_for_panel) {
        @memcpy(destination[0..pixel_count], logical_pixels[0..pixel_count]);
        return;
    }

    var source_index: usize = 0;
    while (source_index < pixel_count) : (source_index += 1) {
        destination[device.panel_order.index(panel, source_index, pixel_count)] = logical_pixels[source_index];
    }
}

const RenderTarget = struct {
    surface: *z2d.Surface,
    pixels: []u32,
    lease: ?device.PresenterLease,
    acquire_wait_ns: u64,
};

fn durationNs(end_ns: i64, start_ns: i64) u64 {
    if (end_ns <= start_ns) return 0;
    return @intCast(end_ns - start_ns);
}

comptime {
    if (!@hasDecl(@This(), "waitForPoweroffWithError")) {
        @compileError("frame loop must propagate poweroff wait errors");
    }
    if (!@hasDecl(@This(), "pollPoweroffWithError")) {
        @compileError("frame loop must poll retained power worker before frame work");
    }
}

/// Carries active frame deadlines and artwork polling state.
pub const PollInputs = struct {
    /// Gives the timestamp used for deadline subtraction.
    now_ns: i64,
    /// Requests a wakeup for animation, OSD, or marquee work.
    frame_deadline_ns: ?i64 = null,
    /// Requests a wakeup for a held directional key.
    repeat_deadline_ns: ?i64 = null,
    /// Requests a wakeup while rapid scrolling remains active.
    fast_deadline_ns: ?i64 = null,
    /// Requests a wakeup while a launcher transition remains active.
    transition_deadline_ns: ?i64 = null,
    /// Requests periodic wakeups while artwork publication remains pending.
    artwork_pending: bool = false,
};

/// Computes the next input poll timeout from active frame deadlines.
pub fn pollTimeoutMs(inputs: PollInputs) i32 {
    var earliest_deadline_ns: i64 = std.math.maxInt(i64);
    var has_deadline = false;
    var transition_active = false;

    if (inputs.frame_deadline_ns) |deadline_ns| {
        earliest_deadline_ns = @min(earliest_deadline_ns, deadline_ns);
        has_deadline = true;
    }
    if (inputs.repeat_deadline_ns) |deadline_ns| {
        earliest_deadline_ns = @min(earliest_deadline_ns, deadline_ns);
        has_deadline = true;
    }
    if (inputs.fast_deadline_ns) |deadline_ns| {
        earliest_deadline_ns = @min(earliest_deadline_ns, deadline_ns);
        has_deadline = true;
    }
    if (inputs.transition_deadline_ns) |deadline_ns| {
        earliest_deadline_ns = @min(earliest_deadline_ns, deadline_ns);
        has_deadline = true;
        transition_active = true;
    }

    const base_timeout_ms: i32 = if (has_deadline) blk: {
        const remaining_ns = earliest_deadline_ns - inputs.now_ns;
        const remaining_ms = @max(0, @divTrunc(remaining_ns, 1_000_000));
        break :blk @intCast(remaining_ms);
    } else 2_000;
    const transition_timeout_ms = if (transition_active) @min(base_timeout_ms, FRAME_POLL_MS) else base_timeout_ms;
    return scheduler.artRefreshPollTimeout(transition_timeout_ms, inputs.artwork_pending);
}

/// Borrows launcher resources required to run one frame loop.
pub const Dependencies = struct {
    /// Borrows the existing launcher context for screen state and input-facing data.
    ctx: *input_dispatch.Ctx,
    /// Stores the completed launcher frame.
    surface: *z2d.Surface,
    /// Receives the current background pixels.
    bg_pixels_buf: []z2d.pixel.ARGB,
    /// Identifies the open framebuffer descriptor.
    fd_int: i32,
    /// Reports whether framebuffer double buffering is active.
    db_enabled: bool,
    /// Stores the currently displayed framebuffer page.
    db_page: *u1,
    /// Stores framebuffer geometry for page panning.
    db_var_info: *fb_mod.FbVarScreenInfo,
    /// Runs retained poweroff monitoring and shutdown synchronization.
    power_worker: *daemon.PowerWorker,
    /// Marks whether the power worker has already been waited.
    poweroff_waited: *bool,
    /// Runs asynchronous artwork publication.
    art_worker: *art_worker_mod.ArtWorker,
    /// Enables periodic frame performance logging.
    perf_log_enabled: bool,
    /// Owns the optional launcher hardware presentation path.
    presenter: ?*device.Presenter = null,
    /// Owns an optional full-screen background source for horizontal coverflow.
    background_cache: ?*background_cache.BackgroundCache = null,
    /// Caches the unblended backdrop shown beneath the fading theme blend.
    raw_background_cache: ?*background_cache.BackgroundCache = null,
    /// Owns the graphics-memory slots frames stage visible covers into; null without a presenter.
    cover_pool: *?cover_pool.CoverPool,
    /// Sizes each cover pool slot.
    cover_pool_slot_bytes: u32,
};

/// Opens a cover pool and logs how many slots were granted.
pub fn openCoverPool(slot_bytes: u32) cover_pool.CoverPool {
    const pool = cover_pool.CoverPool.init(slot_bytes);
    var buf: [64]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "cover pool: {d}/{d} slots", .{ pool.slotCount(), cover_pool.SLOT_COUNT }) catch "cover pool opened";
    if (pool.slotCount() < cover_pool.SLOT_COUNT) log.warn(msg) else log.info(msg);
    return pool;
}

/// Coordinates rendering, framebuffer presentation, launch boundaries, and input scheduling.
pub const FrameLoop = struct {
    /// Borrows process resources and framebuffer state.
    deps: Dependencies,
    /// Borrows input state and dispatch policy.
    input: *input_runtime.InputRuntime,
    /// Borrows launch state and transition policy.
    launch: *launch_runtime.LaunchRuntime,
    /// Borrows artwork request and publication state.
    art: *art_schedule.ArtSchedule,
    /// Tracks whether the idle warning is visible.
    idle_warning_active: bool = false,
    /// Stores when the idle warning began.
    idle_warning_started_ns: i64 = 0,
    /// Counts performance samples for the active screen.
    perf_frame_count: u32 = 0,
    /// Accumulates performance duration for the active screen.
    perf_total_ns: u64 = 0,
    /// Accumulates CPU render duration for the active screen.
    perf_render_ns: u64 = 0,
    /// Accumulates presenter slot wait duration for the active screen.
    perf_acquire_wait_ns: u64 = 0,
    /// Accumulates hardware submission duration for the active screen.
    perf_hardware_submit_ns: u64 = 0,
    /// Accumulates hardware fence duration for the active screen.
    perf_fence_ns: u64 = 0,
    /// Accumulates framebuffer page-pan duration for the active screen.
    perf_pan_ns: u64 = 0,
    /// Counts presenter jobs coalesced during the active window.
    perf_coalesced: u32 = 0,
    /// Owns the fixed-step schedule and simulated UI time of a recording take.
    record_clock: RecordClock = .{},
    /// Counts presenter jobs failed during the active window.
    perf_failed: u32 = 0,
    /// Identifies the screen represented by performance samples.
    perf_screen_kind: ?[]const u8 = null,
    /// Stores completed presenter samples until they are accounted.
    completion_buffer: [COMPLETION_CAPACITY]device.PresenterCompletion = undefined,
    /// Reports whether the current hardware lease was submitted.
    lease_submitted: bool = false,
    /// Time of the last animation step, so animations advance by real elapsed time.
    last_anim_ns: ?i64 = null,
    /// Stores the last rendered background color.
    last_rendered_background: u32,
    /// Stores the last rendered foreground color.
    last_rendered_foreground: u32,
    /// Stores the last rendered accent color.
    last_rendered_accent: u32,

    /// Creates a coordinator borrowing all launcher-owned services.
    pub fn init(deps: Dependencies, input: *input_runtime.InputRuntime, launch: *launch_runtime.LaunchRuntime, art: *art_schedule.ArtSchedule) FrameLoop {
        return .{
            .deps = deps,
            .input = input,
            .launch = launch,
            .art = art,
            .last_rendered_background = deps.ctx.theme.background,
            .last_rendered_foreground = deps.ctx.theme.foreground,
            .last_rendered_accent = deps.ctx.theme.accent,
        };
    }

    /// Runs launcher frames until shutdown or a propagated runtime failure.
    pub fn run(self: *FrameLoop) !void {
        const ctx = self.deps.ctx;
        const fast = self.input.fastState();
        while (true) {
            const layout = activeLayout(ctx);
            const metrics = render_frame.LauncherMetrics.init(layout);
            ctx.max_visible = metrics.list_capacity;
            self.drainPresenterCompletions();
            if (try pollPoweroffWithError(self.deps.power_worker)) {
                self.deps.poweroff_waited.* = true;
                return;
            }
            const frame_start_ns = screen_mod.getMonotonicNs();
            const recording = dev_recording.active();
            self.record_clock.sync(recording, frame_start_ns);
            const record_tick = recording and self.record_clock.due(frame_start_ns);
            screen_mod.setUiClock(if (recording) self.record_clock.uiNowNs() else null);
            const software_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(self.deps.surface.image_surface_argb.buf));
            var target = RenderTarget{
                .surface = self.deps.surface,
                .pixels = software_pixels,
                .lease = null,
                .acquire_wait_ns = 0,
            };
            var layered_plan = art_frame_plan.Plan{};
            defer layered_plan.release();
            if (self.deps.cover_pool.*) |*pool| layered_plan.pool = .from(pool);
            var layered_frame = false;
            self.lease_submitted = false;
            if (self.deps.presenter) |presenter| {
                const acquire_start_ns = screen_mod.getMonotonicNs();
                if (presenter.acquire()) |lease| {
                    target.surface = lease.surface;
                    target.pixels = lease.pixels;
                    target.lease = lease;
                    target.acquire_wait_ns = durationNs(screen_mod.getMonotonicNs(), acquire_start_ns);
                }
            }
            defer {
                if (target.lease) |lease| {
                    if (!self.lease_submitted) {
                        self.deps.presenter.?.cancel(lease);
                    }
                }
            }

            atlas.setPixelTarget(if (target.lease == null) .software else .hardware);
            defer atlas.setPixelTarget(.software);

            const fast_quiet_settled = fast.settle(frame_start_ns);
            const fast_key_released = self.input.consumeReleaseEdge();
            if (fast_quiet_settled or fast_key_released) {
                self.art.resetAfterFastScroll();
            }
            self.deps.art_worker.setArtLoadingEnabled(true);

            if (runner.wasShutdownRequested()) {
                try ensureRunnerPoweroff(self.deps.power_worker);
                self.deps.poweroff_waited.* = true;
                return;
            }

            const now_ns = screen_mod.uiNowNs();
            const transition_offsets = self.launch.transitionState().offsets(if (osd.get().animations_enabled) now_ns else self.launch.transitionState().deadlineNs(), render_mod.transitionLayout(ctx, layout));
            const transition_frame_complete = !osd.get().animations_enabled or self.launch.transitionState().isComplete(now_ns);
            var returning_frame_complete = false;
            const layered_candidate = layeredCandidate(target.lease != null, captureBlocksLayers(dev_screenshot.pending(), dev_recording.active()));

            var zctx = z2d.Context.init(ctx.io, ctx.allocator, target.surface);
            defer zctx.deinit();
            if (target.lease == null) atlas.applyPanelTransform(&zctx, device.config.screen_width, device.config.screen_height);

            var foreground_surface: ?*z2d.Surface = null;
            var foreground_pixels: ?[]u32 = null;
            var foreground_zctx: z2d.Context = undefined;
            var foreground_zctx_initialized = false;
            defer if (foreground_zctx_initialized) foreground_zctx.deinit();
            if (layered_candidate) {
                if (target.lease) |lease| {
                    foreground_surface = lease.foreground_surface;
                    foreground_pixels = lease.foreground_pixels;
                    @memset(lease.foreground_pixels, 0);
                    foreground_zctx = z2d.Context.init(ctx.io, ctx.allocator, lease.foreground_surface);
                    foreground_zctx_initialized = true;
                }
            }

            const pixels = target.pixels;
            const screen_width = device.config.screen_width;

            if (ctx.theme.background != self.last_rendered_background or
                ctx.theme.foreground != self.last_rendered_foreground or
                ctx.theme.accent != self.last_rendered_accent)
            {
                boot.reloadLatestBackground(ctx, self.deps.bg_pixels_buf);
                self.last_rendered_background = ctx.theme.background;
                self.last_rendered_foreground = ctx.theme.foreground;
                self.last_rendered_accent = ctx.theme.accent;
            }

            const art_frame = self.deps.art_worker.beginArtFrame();
            var art_frame_held = true;
            defer {
                if (art_frame_held) self.deps.art_worker.endArtFrame();
            }

            self.art.prepare(ctx, fast.*, self.deps.art_worker, art_frame);
            self.art.resetForScreen(ctx.screen);

            const frame_data = self.art.frameData(art_frame);

            const bg_argb: z2d.pixel.ARGB = .{
                .b = @truncate(ctx.theme.background),
                .g = @truncate(ctx.theme.background >> 8),
                .r = @truncate(ctx.theme.background >> 16),
                .a = @truncate(ctx.theme.background >> 24),
            };
            render_mod.frame.* = .{
                .layout = layout,
                .metrics = metrics,
                .zctx = &zctx,
                .sfc = target.surface,
                .pixels = pixels,
                .screen_width = screen_width,
                .line_height = metrics.row_pitch,
                .art_snap = frame_data.art_snap,
                .art_snap_valid = frame_data.art_snap_valid,
                .fast_mode = fast.active,
                .art_identity = frame_data.art_identity,
                .art_snapshot_identity = frame_data.art_snapshot_identity,
                .foreground_pixels = foreground_pixels,
                .foreground_zctx = if (foreground_zctx_initialized) &foreground_zctx else null,
                .transition = transition_offsets,
            };

            if (layered_candidate) switch (ctx.screen) {
                .rom_browse => |*st| {
                    if (ctx.view_mode == .list) {
                        layered_frame = true;
                        render_mod.frame.art_plan = &layered_plan;
                    } else if (render_mod.buildRomBrowseArtPlan(ctx, st, &layered_plan)) {
                        layered_frame = true;
                        render_mod.frame.art_plan = &layered_plan;
                    } else {
                        layered_plan.release();
                    }
                },
                else => {
                    layered_frame = true;
                    render_mod.frame.art_plan = &layered_plan;
                },
            };
            // Screens draw over the GPU backdrop through the transparent foreground layer.
            if (layered_frame) {
                if (foreground_surface) |surface| render_mod.frame.sfc = surface;
                if (foreground_pixels) |fg_pixels| render_mod.frame.pixels = fg_pixels;
                if (foreground_zctx_initialized) render_mod.frame.zctx = &foreground_zctx;
            }

            var cached_background = false;
            if (layered_frame and target.lease != null) {
                if (self.deps.background_cache) |cache| {
                    if (cache.getSource(ctx.background_revision, ctx.theme.background, ctx.bg_pixels)) |source| {
                        // Raw source refreshes per revision so transitions find it cached.
                        const raw = if (ctx.bg_pixels != null and ctx.bg_raw_pixels != null) if (self.deps.raw_background_cache) |raw_cache|
                            raw_cache.getSource(ctx.background_revision, 0, ctx.bg_raw_pixels)
                        else
                            null else null;
                        const screen_rect = art_frame_plan.Rect{ .x = 0, .y = 0, .width = device.config.screen_width, .height = device.config.screen_height };
                        cached_background = layered_plan.setBlendedBackground(source, raw, transition_offsets.background_blend_opacity, screen_rect);
                    }
                }
            }
            if (!cached_background) {
                if (ctx.bg_pixels) |px| {
                    copyBackgroundForTarget(
                        target.surface.image_surface_argb.buf,
                        px,
                        appliesPanelOrder(target.lease != null),
                    );
                } else {
                    @memset(target.surface.image_surface_argb.buf, @bitCast(bg_argb));
                }
            }

            if (layered_frame) atlas.setPixelTarget(.foreground);

            switch (ctx.screen) {
                .console_list => |*st| try render_mod.renderConsoleList(ctx, st),
                .rom_browse => |*st| try render_mod.renderRomBrowse(ctx, st),
                .system_settings => |*st| try render_mod.renderSystemSettings(ctx, st),
                .button_layout => |*st| try render_mod.renderButtonLayout(ctx, st),
                .animations => |*st| try render_mod.renderAnimations(ctx, st),
                .font => |*st| try render_mod.renderFont(ctx, st),
                .theme_browser => |*st| try render_mod.renderThemeBrowser(ctx, st),
            }

            self.deps.art_worker.endArtFrame();
            art_frame_held = false;

            const chrome_surface = if (layered_frame) foreground_surface.? else target.surface;
            const chrome_pixels = if (layered_frame) foreground_pixels.? else pixels;
            const chrome_zctx = if (layered_frame) &foreground_zctx else &zctx;
            const osd_strip = prepareChrome(ctx, chrome_surface, layout, layered_frame, transition_offsets.header_y, transition_offsets.footer_y);

            switch (ctx.screen) {
                .console_list => |*st| try render_mod.renderConsoleListBreadcrumb(ctx, st),
                .rom_browse => |*st| try render_mod.renderRomBrowseBreadcrumb(ctx, st),
                .system_settings => |*st| try render_mod.renderSystemSettingsBreadcrumb(ctx, st),
                .button_layout => |*st| try render_mod.renderButtonLayoutBreadcrumb(ctx, st),
                .animations => |*st| try render_mod.renderAnimationsBreadcrumb(ctx, st),
                .font => |*st| try render_mod.renderFontBreadcrumb(ctx, st),
                .theme_browser => |*st| try render_mod.renderThemeBrowserBreadcrumb(ctx, st),
            }

            try chrome.drawFooter(chrome_zctx, chrome_pixels, screen_width, render_mod.screenKind(ctx), ctx.theme, ctx.recents_roms.len > 0, ctx.button_layout, transition_offsets.footer_y, layout, ctx.latestAutosave() != null);
            chrome.drawBanner(ctx, chrome_pixels, screen_width, layout);

            self.updateStatus(ctx);
            const headphone_plugged = runner.headphoneState() orelse false;
            try chrome.drawBattery(chrome_zctx, ctx.theme.foreground, headphone_plugged, transition_offsets.header_y, layout);
            if (osd_strip) |strip| {
                chrome.compositeOsdStrip(chrome_surface, strip);
            }

            if (!layered_frame and dev_screenshot.claim()) {
                const capture_succeeded = blk: {
                    dev_screenshot.capture(ctx.io, target.surface.*, screenshotOrientation(target.lease != null)) catch {
                        log.err("launcher screenshot capture failed");
                        dev_screenshot.restoreClaim();
                        break :blk false;
                    };
                    break :blk true;
                };
                if (capture_succeeded) {
                    dev_screenshot.completeClaim();
                }
            }
            // Only scheduled ticks are written, so every recorded frame is one simulated FRAME_NS step;
            // input-woken renders in between show their state on the next tick.
            if (record_tick) {
                if (!layered_frame) {
                    dev_recording.beginSegment(ctx.io, .launcher, 60, recordingOrientation(target.lease != null));
                    const width: u32 = device.config.screen_width;
                    dev_recording.writeFrame(ctx.io, target.pixels, width, device.config.screen_height, width);
                } else {
                    dev_recording.writeRepeat(ctx.io);
                }
                self.record_clock.completeTick();
            }

            if (try self.processIdle(ctx)) return;

            const screen_kind = performanceScreenKind(ctx);
            const completion = try self.present(target, frame_start_ns, screen_kind, &layered_plan, layered_frame);
            if (self.launch.transitionState().phase == .leaving and transition_frame_complete) {
                self.art.resetAfterLaunch();
                if (self.deps.presenter) |presenter| {
                    presenter.waitForIdle();
                    self.drainPresenterCompletions();
                    presenter.stop();
                    // Stopping releases plans the presenter quarantined, so slots are unreferenced only now.
                    if (self.deps.cover_pool.*) |*pool| {
                        var buf: [96]u8 = undefined;
                        const msg = std.fmt.bufPrint(&buf, "cover pool: misses={d} exhausted={d}", .{ pool.misses, pool.exhausted }) catch "cover pool closed";
                        log.info(msg);
                        pool.deinit();
                        self.deps.cover_pool.* = null;
                    }
                }
                runner.synchronizeHeadphone(true);
                const outcome = try self.launch.executePending(screen_mod.getMonotonicNs());
                // The game blocked this loop; resume the take's schedule from now and keep UI time
                // in the simulated domain the returning transition was stamped in.
                const return_wall_ns = screen_mod.getMonotonicNs();
                self.record_clock.reanchor(return_wall_ns);
                ctx.frame_deadline = return_wall_ns;
                screen_mod.setUiClock(if (dev_recording.active() and self.record_clock.running) self.record_clock.uiNowNs() else null);
                if (outcome == .poweroff_requested) {
                    try ensureRunnerPoweroff(self.deps.power_worker);
                    self.deps.poweroff_waited.* = true;
                    return;
                }
                if (outcome == .returning) {
                    self.resetIdleAfterReturn(screen_mod.getMonotonicNs());
                    runner.synchronizeHeadphone(true);
                    if (self.deps.presenter) |presenter| {
                        presenter.@"resume"();
                        if (presenter.enabled()) self.deps.cover_pool.* = openCoverPool(self.deps.cover_pool_slot_bytes);
                    }
                }
            } else if (self.launch.transitionState().phase == .returning and transition_frame_complete) {
                returning_frame_complete = true;
            }
            if (completion) |sample| self.accountPerformance(sample);

            const poll_timeout_ms = pollTimeoutMs(.{
                .now_ns = screen_mod.getMonotonicNs(),
                .frame_deadline_ns = if (recording) self.record_clock.next_tick_ns else if (ctx.animating or osd.osdShouldRender() or ctx.marquee_start_ns != 0) ctx.frame_deadline else null,
                .repeat_deadline_ns = if (self.input.repeatActive()) self.input.repeatDeadlineNs() else null,
                .fast_deadline_ns = if (fast.active) fast.quiet_deadline_ns else null,
                .transition_deadline_ns = if (self.launch.transitionState().phase != .idle) self.launch.transitionState().deadlineNs() else null,
                .artwork_pending = self.art.pending(),
            });
            var drain_result = self.input.drain(poll_timeout_ms);
            if (returning_frame_complete) {
                while (drain_result.status == .stopped_after_dispatch) {
                    drain_result = self.input.drain(0);
                }
            }
            switch (drain_result.status) {
                .idle, .drained, .stopped_after_dispatch => {},
                .notified => {
                    log.info("launcher: device notification (wake or headphone)");
                    self.recoverPresenterAfterWake();
                    runner.synchronizeHeadphone(true);
                },
                .read_failure => {
                    log.err("launcher input read failed");
                    return error.ReadFailed;
                },
                .poll_failure => {
                    log.err("launcher input poll failed");
                    return error.PollFailed;
                },
                .eof => {
                    log.err("launcher input closed");
                    return error.InputClosed;
                },
                .short_read => {
                    log.err("launcher input short read");
                    return error.InputShortRead;
                },
            }

            if (returning_frame_complete) {
                self.launch.finishReturn();
                _ = self.input.syncKeyState();
            }

            _ = self.input.dispatchDueRepeats(screen_mod.getMonotonicNs());
            if (!recording or record_tick) self.advanceAnimation(ctx, screen_mod.getMonotonicNs());
        }
    }

    fn updateStatus(self: *FrameLoop, ctx: *input_dispatch.Ctx) void {
        _ = self;
        _ = ctx;
        runSteadyStateControls(ControlIteration);
    }

    fn resetIdleAfterReturn(self: *FrameLoop, now_ns: i64) void {
        self.input.idle_last_activity_ns = now_ns;
        self.idle_warning_active = false;
        self.idle_warning_started_ns = 0;
        if (osd.get().active_osd == .warning) osd.resetAnimState();
    }

    fn processIdle(self: *FrameLoop, ctx: *input_dispatch.Ctx) !bool {
        const idle_now = screen_mod.getMonotonicNs();
        var timer: idle.IdleTimer = .{
            .last_activity_ns = self.input.idleLastActivityNs(),
            .warning_active = self.idle_warning_active,
            .warning_started_ns = self.idle_warning_started_ns,
        };
        const idle_action = stepIdle(&timer, dev_recording.active(), idle_now);
        self.input.idle_last_activity_ns = timer.last_activity_ns;
        self.idle_warning_active = timer.warning_active;
        self.idle_warning_started_ns = timer.warning_started_ns;
        switch (idle_action) {
            .noop => {},
            .enter_warning => {
                osd.triggerOsd(.warning, 10, 0, 10_000_000_000, screen_mod.uiNowNs());
                ctx.frame_deadline = idle_now;
            },
            .cancel_warning => {
                osd.startDismissal(screen_mod.uiNowNs());
            },
            .power_off => {
                try daemon.requestPowerOff();
                try waitForPoweroffWithError(self.deps.power_worker);
                self.deps.poweroff_waited.* = true;
                return true;
            },
        }
        return false;
    }

    fn present(
        self: *FrameLoop,
        target: RenderTarget,
        frame_start_ns: i64,
        screen_kind: ?[]const u8,
        plan: *art_frame_plan.Plan,
        layered_frame: bool,
    ) !?device.PresenterCompletion {
        const render_done_ns = screen_mod.getMonotonicNs();
        if (target.lease) |lease| {
            const presenter = self.deps.presenter.?;
            const info: device.PresenterSubmitInfo = .{
                .frame_start_ns = frame_start_ns,
                .acquire_wait_ns = target.acquire_wait_ns,
                .render_done_ns = render_done_ns,
                .screen_kind = screen_kind,
            };
            const submitted = if (layered_frame)
                presenter.submitLayered(lease, plan, info)
            else
                presenter.submit(lease, info);
            if (submitted) {
                self.lease_submitted = true;
            } else if (layered_frame) {
                plan.release();
            }
            return null;
        }

        // The worker may still publish db_page for an in-flight hardware job after the fallback begins.
        if (self.deps.presenter) |presenter| presenter.waitForIdle();
        const raw_bytes = std.mem.sliceAsBytes(target.pixels);
        // A device whose panel is turned from the logical screen rotates and pans the frame itself.
        if (comptime @hasDecl(device, "presentLogicalFrame") and @TypeOf(device.presentLogicalFrame) != void) {
            const shown = device.presentLogicalFrame(self.deps.fd_int, raw_bytes) orelse {
                log.err("fb write failed");
                return error.FramebufferWriteFailed;
            };
            if (self.deps.db_enabled) self.deps.db_page.* = shown;
            return null;
        }
        const back: u1 = if (self.deps.db_enabled) self.deps.db_page.* ^ 1 else 0;
        const page_offset: u64 = @as(u64, back) * @as(u64, buf_size);
        if (!self.deps.db_enabled) input_mod.waitForVsync(self.deps.fd_int);
        const written = write_loop: while (true) {
            const w = linux.pwrite(self.deps.fd_int, raw_bytes.ptr, buf_size, @intCast(page_offset));
            const w_i: isize = @bitCast(w);
            if (w_i < 0) {
                const werr: linux.E = @enumFromInt(-w_i);
                if (werr == linux.E.INTR) continue :write_loop;
            }
            break :write_loop w;
        };
        const written_i: isize = @bitCast(written);
        if (written_i < 0 or @as(usize, @bitCast(written_i)) != buf_size) {
            log.err("fb write failed");
            return error.FramebufferWriteFailed;
        }
        if (self.deps.db_enabled) {
            fb_mod.panToPage(self.deps.fd_int, self.deps.db_var_info, back);
            self.deps.db_page.* = back;
        }
        return .{
            .frame_start_ns = frame_start_ns,
            .screen_kind = screen_kind,
            .acquire_wait_ns = 0,
            .render_ns = durationNs(render_done_ns, frame_start_ns),
            .hardware_submit_ns = 0,
            .fence_ns = 0,
            .pan_ns = 0,
            .frame_end_ns = screen_mod.getMonotonicNs(),
        };
    }

    /// A sleep hands the display to the daemon's animation and can time out the GPU fence while
    /// the launcher is stopped; restart the presenter so the launcher leaves the CPU path.
    fn recoverPresenterAfterWake(self: *FrameLoop) void {
        const presenter = self.deps.presenter orelse return;
        if (!@hasDecl(device.Presenter, "needsWakeRecovery")) return;
        if (!presenter.needsWakeRecovery()) return;
        presenter.waitForIdle();
        self.drainPresenterCompletions();
        presenter.stop();
        if (self.deps.cover_pool.*) |*pool| {
            pool.deinit();
            self.deps.cover_pool.* = null;
        }
        presenter.clearForWake();
        presenter.@"resume"();
        if (presenter.enabled()) self.deps.cover_pool.* = openCoverPool(self.deps.cover_pool_slot_bytes);
        log.info(if (presenter.enabled()) "launcher gles: GPU presenter restored after wake" else "launcher gles: GPU presenter not restored after wake");
    }

    fn drainPresenterCompletions(self: *FrameLoop) void {
        if (self.deps.presenter) |presenter| {
            const count = presenter.drainCompletions(&self.completion_buffer);
            for (self.completion_buffer[0..count]) |sample| {
                self.accountPerformance(sample);
            }
            const counters = presenter.takeCounters();
            self.perf_coalesced += counters.coalesced;
            self.perf_failed += counters.failed;
        }
    }

    fn resetPerformance(self: *FrameLoop) void {
        self.perf_frame_count = 0;
        self.perf_total_ns = 0;
        self.perf_render_ns = 0;
        self.perf_acquire_wait_ns = 0;
        self.perf_hardware_submit_ns = 0;
        self.perf_fence_ns = 0;
        self.perf_pan_ns = 0;
        self.perf_coalesced = 0;
        self.perf_failed = 0;
    }

    fn performanceScreenKind(ctx: *input_dispatch.Ctx) ?[]const u8 {
        return switch (ctx.screen) {
            .rom_browse => "rom_browse",
            else => null,
        };
    }

    fn accountPerformance(self: *FrameLoop, sample: device.PresenterCompletion) void {
        const screen_kind = sample.screen_kind;
        if (screen_kind) |kind| {
            if (self.perf_screen_kind == null or !std.mem.eql(u8, self.perf_screen_kind.?, kind)) {
                self.perf_screen_kind = kind;
                self.resetPerformance();
            }
            self.perf_total_ns += durationNs(sample.frame_end_ns, sample.frame_start_ns);
            self.perf_render_ns += sample.render_ns;
            self.perf_acquire_wait_ns += sample.acquire_wait_ns;
            self.perf_hardware_submit_ns += sample.hardware_submit_ns;
            self.perf_fence_ns += sample.fence_ns;
            self.perf_pan_ns += sample.pan_ns;
            self.perf_frame_count += 1;
            if (self.deps.perf_log_enabled and self.perf_frame_count == PERF_WINDOW) {
                var pb: [256]u8 = undefined;
                const pm = std.fmt.bufPrint(&pb, "launcher frame: screen={s} render_us={d} slot_us={d} submit_us={d} fence_us={d} pan_us={d} e2e_us={d} coalesced={d} failed={d} samples={d}", .{
                    kind,
                    self.perf_render_ns / PERF_WINDOW / 1000,
                    self.perf_acquire_wait_ns / PERF_WINDOW / 1000,
                    self.perf_hardware_submit_ns / PERF_WINDOW / 1000,
                    self.perf_fence_ns / PERF_WINDOW / 1000,
                    self.perf_pan_ns / PERF_WINDOW / 1000,
                    self.perf_total_ns / PERF_WINDOW / 1000,
                    self.perf_coalesced,
                    self.perf_failed,
                    PERF_WINDOW,
                }) catch "launcher frame: stats";
                log.info(pm);
                self.resetPerformance();
            }
        } else {
            self.perf_screen_kind = null;
            self.resetPerformance();
        }
    }

    fn advanceAnimation(self: *FrameLoop, ctx: *input_dispatch.Ctx, now_ns: i64) void {
        if (!ctx.animating) self.last_anim_ns = null;
        const recording = dev_recording.active();
        if (ctx.animating) {
            if (ctx.anim_t >= 1.0) {
                ctx.current_pos = ctx.target_pos;
                ctx.current_scroll = ctx.targetScroll();
                ctx.animating = false;
            } else {
                // The first step of an animation counts one frame period.
                const elapsed_ns = animElapsedNs(recording, self.last_anim_ns, now_ns);
                self.last_anim_ns = now_ns;
                ctx.anim_t = animStep(ctx.anim_t, elapsed_ns);
                if (ctx.anim_t >= 1.0) {
                    ctx.current_pos = ctx.target_pos;
                    ctx.current_scroll = ctx.targetScroll();
                    ctx.animating = false;
                } else {
                    const eased = easing.easeOutCubic(ctx.anim_t);
                    ctx.current_pos = ctx.anim_start_pos + (ctx.target_pos - ctx.anim_start_pos) * eased;
                    ctx.current_scroll = ctx.anim_start_scroll + (ctx.targetScroll() - ctx.anim_start_scroll) * eased;
                }
            }
            if (ctx.view_mode == .vertical_coverflow and ctx.screen == .rom_browse) {
                ctx.cover_transition.sample(easing.easeOutCubic(@min(ctx.anim_t, 1.0)));
            }
            ctx.frame_deadline += FRAME_NS;
            const now = screen_mod.getMonotonicNs();
            if (ctx.frame_deadline < now) ctx.frame_deadline = now;
        } else if (osd.osdShouldRender()) {
            ctx.frame_deadline += FRAME_NS;
            const deadline_now = screen_mod.getMonotonicNs();
            if (ctx.frame_deadline < deadline_now) ctx.frame_deadline = deadline_now;
        }
    }
};

const ControlIteration = struct {
    /// Leaves cached volume state unchanged during an idle iteration.
    pub fn consumePendingVolume() void {}

    /// Leaves cached brightness state unchanged during an idle iteration.
    pub fn consumePendingBrightness() void {}

    /// Checks the debounced volume persistence state.
    pub fn checkVolumePersist() void {
        vol_brt.checkVolumePersist();
    }

    /// Checks the debounced brightness persistence state.
    pub fn checkBrightnessPersist() void {
        vol_brt.checkBrightnessPersist();
    }
};

fn runSteadyStateControls(comptime Ops: type) void {
    comptime control_ops_contract.assertControlOps(Ops);
    Ops.consumePendingVolume();
    Ops.consumePendingBrightness();
    Ops.checkVolumePersist();
    Ops.checkBrightnessPersist();
}

fn waitForPoweroffWithError(worker: *daemon.PowerWorker) !void {
    const return_type = @typeInfo(@TypeOf(daemon.PowerWorker.waitForPoweroff)).@"fn".return_type.?;
    if (comptime return_type == void) {
        worker.waitForPoweroff();
    } else {
        try worker.waitForPoweroff();
    }
}

fn pollPoweroffWithError(worker: *daemon.PowerWorker) !bool {
    return switch (try worker.pollPoweroff()) {
        .running => false,
        .poweroff_started => {
            try waitForPoweroffWithError(worker);
            return true;
        },
    };
}

fn shouldRequestRunnerPoweroff(result: daemon.PowerWorkerPollResult) bool {
    return result == .running;
}

fn ensureRunnerPoweroff(worker: *daemon.PowerWorker) !void {
    if (shouldRequestRunnerPoweroff(try worker.pollPoweroff())) {
        try daemon.requestPowerOff();
    }
    try waitForPoweroffWithError(worker);
}

/// Longest time one frame may advance an animation, so a stall does not skip it to the end.
const MAX_ANIM_STEP_NS: i64 = 100 * std.time.ns_per_ms;

/// Advances animation progress by `elapsed_ns` of real time, so animations last as long at
/// any frame rate.
fn animStep(anim_t: f32, elapsed_ns: i64) f32 {
    const clamped = std.math.clamp(elapsed_ns, 0, MAX_ANIM_STEP_NS);
    return anim_t + @as(f32, @floatFromInt(clamped)) / 1_000_000_000.0 / ANIM_DURATION;
}

/// Returns the animation step for this frame: one fixed frame period while recording, so a
/// recorded take plays back at true speed however slowly frames were written.
pub fn animElapsedNs(recording: bool, last_ns: ?i64, now_ns: i64) i64 {
    if (recording) return FRAME_NS;
    // The first step of an animation counts one frame period.
    return if (last_ns) |last| now_ns - last else FRAME_NS;
}

/// Fixed 60 Hz schedule for a recording take. Each tick is one written frame and advances
/// simulated UI time by exactly FRAME_NS, independent of wall time. Late ticks are not skipped.
const RecordClock = struct {
    running: bool = false,
    base_ns: i64 = 0,
    frames: i64 = 0,
    next_tick_ns: i64 = 0,

    /// Starts the schedule at `wall_ns` when recording begins and stops it when recording ends.
    pub fn sync(self: *RecordClock, recording: bool, wall_ns: i64) void {
        if (recording and !self.running) {
            self.* = .{ .running = true, .base_ns = wall_ns, .next_tick_ns = wall_ns };
        } else if (!recording) {
            self.running = false;
        }
    }

    /// Whether the next scheduled frame is due.
    pub fn due(self: *const RecordClock, wall_ns: i64) bool {
        return self.running and wall_ns >= self.next_tick_ns;
    }

    /// Simulated UI time of the frame being produced.
    pub fn uiNowNs(self: *const RecordClock) i64 {
        return self.base_ns + self.frames * FRAME_NS;
    }

    /// Restarts the tick schedule at `wall_ns` after the loop was blocked (an in-process game),
    /// so no backlog is written; simulated UI time continues unchanged.
    pub fn reanchor(self: *RecordClock, wall_ns: i64) void {
        if (self.running) self.next_tick_ns = wall_ns;
    }

    /// Marks the due frame as written.
    pub fn completeTick(self: *RecordClock) void {
        self.frames += 1;
        self.next_tick_ns += FRAME_NS;
    }
};

/// Steps the idle timer, treating every frame as activity while recording.
fn stepIdle(timer: *idle.IdleTimer, recording: bool, now_ns: i64) idle.IdleAction {
    if (recording) timer.noteActivity(now_ns);
    return timer.step(now_ns);
}

/// Whether a pending capture needs a flat software-composited frame.
fn captureBlocksLayers(screenshot_pending: bool, recording: bool) bool {
    return screenshot_pending or recording;
}

fn layeredCandidate(has_lease: bool, screenshot_pending: bool) bool {
    return has_lease and !screenshot_pending;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const animStep = ModuleTestOwner.animStep;
    /// Provides the original declaration for regression tests.
    pub const ControlIteration = ModuleTestOwner.ControlIteration;
    /// Provides the original declaration for regression tests.
    pub const activeLayout = ModuleTestOwner.activeLayout;
    /// Prepares OSD state and tint bands through the production frame path.
    pub const prepareChrome = ModuleTestOwner.prepareChrome;
    /// Provides the original declaration for regression tests.
    pub const idle = ModuleTestOwner.idle;
    /// Provides the original declaration for regression tests.
    pub const input_dispatch = ModuleTestOwner.input_dispatch;
    /// Provides the original declaration for regression tests.
    pub const input_runtime = ModuleTestOwner.input_runtime;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
    /// Provides the original declaration for regression tests.
    pub const dev_screenshot = ModuleTestOwner.dev_screenshot;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const copyBackgroundForTargetFor = ModuleTestOwner.copyBackgroundForTargetFor;
    /// Provides the original declaration for regression tests.
    pub const screenshotOrientationFor = ModuleTestOwner.screenshotOrientationFor;
    /// Provides the original declaration for regression tests.
    pub const recordingOrientationFor = ModuleTestOwner.recordingOrientationFor;
    /// Provides the original declaration for regression tests.
    pub const dev_recording = ModuleTestOwner.dev_recording;
    /// Provides the original declaration for regression tests.
    pub const FRAME_NS = ModuleTestOwner.FRAME_NS;
    /// Provides the original declaration for regression tests.
    pub const RecordClock = ModuleTestOwner.RecordClock;
    /// Provides the original declaration for regression tests.
    pub const stepIdle = ModuleTestOwner.stepIdle;
    /// Provides the original declaration for regression tests.
    pub const captureBlocksLayers = ModuleTestOwner.captureBlocksLayers;
    /// Provides the original declaration for regression tests.
    pub const appliesPanelOrderFor = ModuleTestOwner.appliesPanelOrderFor;
    /// Provides the original declaration for regression tests.
    pub const renderTargetOrientation = ModuleTestOwner.renderTargetOrientation;
    /// Provides the original declaration for regression tests.
    pub const runSteadyStateControls = ModuleTestOwner.runSteadyStateControls;
    /// Provides the original declaration for regression tests.
    pub const screenshotOrientation = ModuleTestOwner.screenshotOrientation;
    /// Provides the original declaration for regression tests.
    pub const appliesPanelOrder = ModuleTestOwner.appliesPanelOrder;
    /// Provides the original declaration for regression tests.
    pub const shouldRequestRunnerPoweroff = ModuleTestOwner.shouldRequestRunnerPoweroff;
    /// Decides whether a frame composes through retained GPU layers.
    pub const layeredCandidate = ModuleTestOwner.layeredCandidate;
    /// Provides the original declaration for regression tests.
    pub const vol_brt = ModuleTestOwner.vol_brt;
    /// Provides the original private operation for regression tests.
    pub const advanceAnimation = ModuleTestOwner.FrameLoop.advanceAnimation;
    /// Provides the original private operation for regression tests.
    pub const resetIdleAfterReturn = ModuleTestOwner.FrameLoop.resetIdleAfterReturn;
} else struct {};
