//! Coordinates launcher frame preparation, presentation, and input scheduling.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const dev_screenshot = @import("dev_screenshot");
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
const osd_layer_cache = @import("osd_layer_cache");
const background_cache = @import("background_cache");
const art_worker_mod = @import("art_worker");
const boot = @import("boot");
const daemon = @import("daemon");
const mi_gfx_presenter = @import("mi_gfx_presenter");
const vol_brt = @import("vol_brt");
const backend = @import("backend");
const tmpfs = @import("tmpfs");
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

test "active layout refreshes after a UI scale selection" {
    var ctx = input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .ui_scale = 1,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .system_settings = .{ .selected = 2, .scroll = 0 } },
    });
    defer ctx.deinit();
    try std.testing.expectEqual(@as(u8, 1), activeLayout(&ctx).scale);
    ctx.ui_scale = 2;
    try std.testing.expectEqual(@as(u8, 2), activeLayout(&ctx).scale);
    try std.testing.expectEqual(@as(u32, 44), activeLayout(&ctx).px(22));
}

const TargetOrientation = enum { software, hardware };

fn renderTargetOrientation(has_hardware_lease: bool) TargetOrientation {
    return if (has_hardware_lease) .hardware else .software;
}

fn shouldApplySoftwareRotation(has_hardware_lease: bool) bool {
    return renderTargetOrientation(has_hardware_lease) == .software;
}

fn screenshotOrientation(has_hardware_lease: bool) dev_screenshot.CaptureOrientation {
    return if (has_hardware_lease) .logical else .framebuffer_rotated_180;
}

fn copyBackgroundForTarget(
    destination: []z2d.pixel.ARGB,
    logical_pixels: []const z2d.pixel.ARGB,
    rotate_for_software: bool,
) void {
    const width = @as(usize, device.config.screen_width);
    const height = @as(usize, device.config.screen_height);
    const pixel_count = width * height;
    if (destination.len < pixel_count or logical_pixels.len < pixel_count) return;

    if (!rotate_for_software) {
        @memcpy(destination[0..pixel_count], logical_pixels[0..pixel_count]);
        return;
    }

    var source_index: usize = 0;
    while (source_index < pixel_count) : (source_index += 1) {
        destination[pixel_count - 1 - source_index] = logical_pixels[source_index];
    }
}

const RenderTarget = struct {
    surface: *z2d.Surface,
    pixels: []u32,
    lease: ?mi_gfx_presenter.Lease,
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
    /// Owns the optional launcher MI GFX presentation path.
    presenter: ?*mi_gfx_presenter.Presenter = null,
    /// Owns reusable text-row source surfaces for the flat ROM list.
    row_cache: ?*render_frame.RowCache = null,
    /// Owns optional cached OSD strip sources for layered MI GFX frames.
    osd_layer_cache: ?*osd_layer_cache.OsdLayerCache = null,
    /// Owns an optional full-screen background source for horizontal coverflow.
    background_cache: ?*background_cache.BackgroundCache = null,
};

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
    /// Accumulates MI GFX submission duration for the active screen.
    perf_hardware_submit_ns: u64 = 0,
    /// Accumulates MI GFX fence duration for the active screen.
    perf_fence_ns: u64 = 0,
    /// Accumulates framebuffer page-pan duration for the active screen.
    perf_pan_ns: u64 = 0,
    /// Counts presenter jobs coalesced during the active window.
    perf_coalesced: u32 = 0,
    /// Counts presenter jobs failed during the active window.
    perf_failed: u32 = 0,
    /// Identifies the screen represented by performance samples.
    perf_screen_kind: ?[]const u8 = null,
    /// Stores completed presenter samples until they are accounted.
    completion_buffer: [COMPLETION_CAPACITY]mi_gfx_presenter.Completion = undefined,
    /// Reports whether the current hardware lease was submitted.
    lease_submitted: bool = false,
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
            const software_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(self.deps.surface.image_surface_argb.buf));
            var target = RenderTarget{
                .surface = self.deps.surface,
                .pixels = software_pixels,
                .lease = null,
                .acquire_wait_ns = 0,
            };
            var layered_plan = art_frame_plan.Plan{};
            defer layered_plan.release();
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
                switch (ctx.screen) {
                    .rom_browse => |state| ctx.settleTo(state.selected),
                    else => {},
                }
                self.art.resetAfterFastScroll();
            }
            self.deps.art_worker.setArtLoadingEnabled(true);

            if (runner.wasShutdownRequested()) {
                try ensureRunnerPoweroff(self.deps.power_worker);
                self.deps.poweroff_waited.* = true;
                return;
            }

            const now_ns = screen_mod.getMonotonicNs();
            const transition_offsets = self.launch.transitionState().offsets(now_ns, render_mod.transitionLayout(ctx, layout));
            const transition_frame_complete = self.launch.transitionState().isComplete(now_ns);
            var returning_frame_complete = false;
            const layered_candidate = target.lease != null and !dev_screenshot.pending() and switch (ctx.screen) {
                .rom_browse => |state| switch (ctx.view_mode) {
                    .list => self.deps.row_cache != null and state.roms.len > 1 and transition_offsets.list_x == 0,
                    .horizontal_coverflow => true,
                },
                else => false,
            };

            var zctx = z2d.Context.init(ctx.io, ctx.allocator, target.surface);
            defer zctx.deinit();
            if (target.lease == null) {
                zctx.translate(
                    @as(f64, @floatFromInt(device.config.screen_width)),
                    @as(f64, @floatFromInt(device.config.screen_height)),
                );
                zctx.rotate(std.math.pi);
            }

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
                .row_cache = self.deps.row_cache,
                .foreground_pixels = foreground_pixels,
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
                else => {},
            };

            var cached_background = false;
            if (layered_frame and ctx.view_mode == .horizontal_coverflow and target.lease != null) {
                switch (ctx.screen) {
                    .rom_browse => {
                        if (self.deps.background_cache) |cache| {
                            if (cache.getSource(ctx.background_revision, ctx.theme.background, ctx.bg_pixels)) |source| {
                                cached_background = layered_plan.setBackground(source);
                            }
                        }
                    },
                    else => {},
                }
            }
            if (!cached_background) {
                if (ctx.bg_pixels) |px| {
                    copyBackgroundForTarget(
                        target.surface.image_surface_argb.buf,
                        px,
                        shouldApplySoftwareRotation(target.lease != null),
                    );
                } else {
                    @memset(target.surface.image_surface_argb.buf, @bitCast(bg_argb));
                }
            }

            switch (ctx.screen) {
                .console_list => |*st| try render_mod.renderConsoleList(ctx, st),
                .rom_browse => |*st| try render_mod.renderRomBrowse(ctx, st),
                .system_settings => |*st| try render_mod.renderSystemSettings(ctx, st),
                .button_layout => |*st| try render_mod.renderButtonLayout(ctx, st),
                .theme_browser => |*st| try render_mod.renderThemeBrowser(ctx, st),
            }

            self.deps.art_worker.endArtFrame();
            art_frame_held = false;

            const chrome_surface = if (layered_frame) foreground_surface.? else target.surface;
            const chrome_pixels = if (layered_frame) foreground_pixels.? else pixels;
            const chrome_zctx = if (layered_frame) &foreground_zctx else &zctx;
            if (layered_frame) {
                chrome.drawTintOverlay(ctx, chrome_pixels, layout);
            } else {
                chrome.drawTints(ctx, target.surface, layout);
            }

            switch (ctx.screen) {
                .console_list => |*st| try render_mod.renderConsoleListBreadcrumb(ctx, st),
                .rom_browse => |*st| try render_mod.renderRomBrowseBreadcrumb(ctx, st),
                .system_settings => |*st| try render_mod.renderSystemSettingsBreadcrumb(ctx, st),
                .button_layout => |*st| try render_mod.renderButtonLayoutBreadcrumb(ctx, st),
                .theme_browser => |*st| try render_mod.renderThemeBrowserBreadcrumb(ctx, st),
            }

            try chrome.drawFooter(chrome_zctx, chrome_pixels, screen_width, render_mod.screenKind(ctx), ctx.theme, ctx.recents_roms.len > 0, ctx.button_layout, transition_offsets.footer_y, layout, ctx.latestAutosave() != null);
            chrome.drawBanner(ctx, chrome_pixels, screen_width, layout);

            self.updateStatus(ctx);
            const headphone_plugged = runner.headphoneState() orelse false;
            try chrome.drawBattery(chrome_zctx, ctx.theme.foreground, headphone_plugged, transition_offsets.header_y, layout);
            if (chrome.prepareOsdStrip(ctx, layout)) |strip| {
                var osd_layered = false;
                if (strip.legacy_tile and layered_frame and self.deps.osd_layer_cache != null and layered_plan.valid and
                    layered_plan.len < art_frame_plan.MAX_LAYER_OPS)
                {
                    const cache = self.deps.osd_layer_cache.?;
                    const source = cache.getSource(.{
                        .card_type = strip.card_type,
                        .level = strip.level,
                        .background = ctx.theme.background,
                        .foreground = ctx.theme.foreground,
                        .accent = ctx.theme.accent,
                    }, strip.pixels);
                    if (source) |osd_source| {
                        osd_layered = layered_plan.append(.{
                            .source = osd_source,
                            .logical_rect = .{
                                .x = @intCast(strip.x),
                                .y = @intCast(strip.y),
                                .width = strip.width,
                                .height = strip.height,
                            },
                            .source_orientation = .card_local,
                            .phase = .after_foreground,
                        });
                    }
                }
                if (!osd_layered) chrome.compositeOsdStrip(chrome_surface, strip);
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

            if (try self.processIdle(ctx)) return;

            const screen_kind = performanceScreenKind(ctx);
            const completion = try self.present(target, frame_start_ns, screen_kind, &layered_plan, layered_frame);
            if (self.launch.transitionState().phase == .leaving and transition_frame_complete) {
                self.art.resetAfterLaunch();
                if (self.deps.presenter) |presenter| {
                    presenter.waitForIdle();
                    self.drainPresenterCompletions();
                    self.deps.art_worker.setMmaSourceMode(false);
                    presenter.stop();
                }
                runner.synchronizeHeadphone(true);
                const outcome = try self.launch.executePending(screen_mod.getMonotonicNs());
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
                        if (presenter.enabled()) self.deps.art_worker.setMmaSourceMode(true);
                    }
                }
            } else if (self.launch.transitionState().phase == .returning and transition_frame_complete) {
                returning_frame_complete = true;
            }
            if (completion) |sample| self.accountPerformance(sample);

            const poll_timeout_ms = pollTimeoutMs(.{
                .now_ns = screen_mod.getMonotonicNs(),
                .frame_deadline_ns = if (ctx.animating or osd.osdShouldRender() or ctx.marquee_start_ns != 0) ctx.frame_deadline else null,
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
                .notified => runner.synchronizeHeadphone(true),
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
            self.advanceAnimation(ctx);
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
        if (osd.active_osd == .warning) osd.resetAnimState();
    }

    fn processIdle(self: *FrameLoop, ctx: *input_dispatch.Ctx) !bool {
        const idle_now = screen_mod.getMonotonicNs();
        const idle_action = idle.checkIdleTimerState(self.input.idleLastActivityNs(), self.idle_warning_active, self.idle_warning_started_ns, idle_now);
        switch (idle_action) {
            .noop => {},
            .enter_warning => {
                self.idle_warning_active = true;
                self.idle_warning_started_ns = idle_now;
                osd.triggerOsd(.warning, 10, 0, 10_000_000_000, idle_now);
                ctx.frame_deadline = idle_now;
            },
            .cancel_warning => {
                self.idle_warning_active = false;
                self.idle_warning_started_ns = 0;
                osd.startDismissal(idle_now);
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
    ) !?mi_gfx_presenter.Completion {
        const render_done_ns = screen_mod.getMonotonicNs();
        if (target.lease) |lease| {
            const presenter = self.deps.presenter.?;
            const info: mi_gfx_presenter.SubmitInfo = .{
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

        const raw_bytes = std.mem.sliceAsBytes(target.pixels);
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

    fn accountPerformance(self: *FrameLoop, sample: mi_gfx_presenter.Completion) void {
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

    fn advanceAnimation(self: *FrameLoop, ctx: *input_dispatch.Ctx) void {
        _ = self;
        if (ctx.animating) {
            if (ctx.anim_t >= 1.0) {
                ctx.current_pos = ctx.target_pos;
                ctx.animating = false;
            } else {
                const dt: f32 = @as(f32, @floatFromInt(FRAME_NS)) / 1_000_000_000.0;
                ctx.anim_t += dt / ANIM_DURATION;
                if (ctx.anim_t >= 1.0) {
                    ctx.current_pos = ctx.target_pos;
                    ctx.animating = false;
                } else {
                    const eased = 1.0 - std.math.pow(f32, 1.0 - ctx.anim_t, 3.0);
                    ctx.current_pos = ctx.anim_start_pos + (ctx.target_pos - ctx.anim_start_pos) * eased;
                }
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

test "game return restarts launcher idle time and clears a pending warning" {
    osd.resetAnimState();
    defer osd.resetAnimState();
    const returned_ns: i64 = 300_000_000_000;
    var input: input_runtime.InputRuntime = undefined;
    input.idle_last_activity_ns = 1_000_000_000;
    var loop: FrameLoop = undefined;
    loop.input = &input;
    loop.idle_warning_active = true;
    loop.idle_warning_started_ns = 121_000_000_000;
    osd.triggerOsd(.warning, 10, 0, 10_000_000_000, loop.idle_warning_started_ns);

    loop.resetIdleAfterReturn(returned_ns);

    try std.testing.expectEqual(returned_ns, input.idleLastActivityNs());
    try std.testing.expect(!loop.idle_warning_active);
    try std.testing.expectEqual(@as(i64, 0), loop.idle_warning_started_ns);
    try std.testing.expectEqual(osd.OsdType.none, osd.active_osd);
    try std.testing.expectEqual(idle.IdleAction.noop, idle.checkIdleTimerState(input.idleLastActivityNs(), loop.idle_warning_active, loop.idle_warning_started_ns, returned_ns + 119_000_000_000));
    try std.testing.expectEqual(idle.IdleAction.enter_warning, idle.checkIdleTimerState(input.idleLastActivityNs(), loop.idle_warning_active, loop.idle_warning_started_ns, returned_ns + 120_000_000_000));
}

test "game return preserves other OSD content" {
    osd.resetAnimState();
    defer osd.resetAnimState();
    var input: input_runtime.InputRuntime = undefined;
    input.idle_last_activity_ns = 1;
    var loop: FrameLoop = undefined;
    loop.input = &input;
    loop.idle_warning_active = false;
    loop.idle_warning_started_ns = 0;
    osd.triggerOsd(.volume, 50, 0, 1_000_000_000, 1);
    loop.resetIdleAfterReturn(2);
    try std.testing.expectEqual(osd.OsdType.volume, osd.active_osd);
}

test "runner shutdown requests poweroff only while the worker is running" {
    try std.testing.expect(shouldRequestRunnerPoweroff(.running));
    try std.testing.expect(!shouldRequestRunnerPoweroff(.poweroff_started));
}

test "poll timeout selects the earliest active deadline" {
    try std.testing.expectEqual(@as(i32, 5), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .frame_deadline_ns = 105_000_000,
        .repeat_deadline_ns = 120_000_000,
    }));
}

test "poll timeout defaults to two seconds when idle" {
    try std.testing.expectEqual(@as(i32, 2_000), pollTimeoutMs(.{ .now_ns = 0 }));
}

test "poll timeout clamps expired deadlines to zero" {
    try std.testing.expectEqual(@as(i32, 0), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .frame_deadline_ns = 99_000_000,
    }));
}

test "poll timeout includes the transition deadline" {
    try std.testing.expectEqual(@as(i32, 12), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .transition_deadline_ns = 112_000_000,
    }));
}

test "poll timeout keeps an active transition at frame cadence" {
    try std.testing.expectEqual(@as(i32, 16), pollTimeoutMs(.{
        .now_ns = 100_000_000,
        .transition_deadline_ns = 300_000_000,
    }));
}

test "pending artwork caps the poll timeout at the refresh interval" {
    try std.testing.expectEqual(@as(i32, 16), pollTimeoutMs(.{
        .now_ns = 0,
        .artwork_pending = true,
    }));
}

test "hardware target does not apply software rotation" {
    try std.testing.expect(!shouldApplySoftwareRotation(true));
    try std.testing.expect(shouldApplySoftwareRotation(false));
}

test "software fallback keeps the existing rotation" {
    try std.testing.expectEqual(.software, renderTargetOrientation(false));
    try std.testing.expectEqual(.hardware, renderTargetOrientation(true));
}

test "launcher screenshot orientation matches presentation target" {
    try std.testing.expectEqual(.framebuffer_rotated_180, screenshotOrientation(false));
    try std.testing.expectEqual(.logical, screenshotOrientation(true));
}

test "launch presenter lifecycle drains before execution and resumes only after return" {
    const source = @embedFile("frame_loop.zig");
    const wait = std.mem.indexOf(u8, source, "presenter.waitForIdle();") orelse return error.TestUnexpectedResult;
    const drain = std.mem.indexOfPos(u8, source, wait, "self.drainPresenterCompletions();") orelse return error.TestUnexpectedResult;
    const stop = std.mem.indexOfPos(u8, source, drain, "presenter.stop();") orelse return error.TestUnexpectedResult;
    const execute = std.mem.indexOfPos(u8, source, stop, "const outcome = try self.launch.executePending") orelse return error.TestUnexpectedResult;
    const returning = std.mem.indexOfPos(u8, source, execute, "if (outcome == .returning)") orelse return error.TestUnexpectedResult;
    const resume_pos = std.mem.indexOfPos(u8, source, returning, "presenter.@\"resume\"();") orelse return error.TestUnexpectedResult;

    try std.testing.expect(wait < drain);
    try std.testing.expect(drain < stop);
    try std.testing.expect(stop < execute);
    try std.testing.expect(execute < returning);
    try std.testing.expect(returning < resume_pos);
}

test "headphone synchronization covers frame, runner entry, and launcher return boundaries" {
    const source = @embedFile("frame_loop.zig");
    const entry_sync = std.mem.indexOf(u8, source, "runner.synchronizeHeadphone(true);") orelse return error.TestUnexpectedResult;
    const execute = std.mem.indexOf(u8, source, "const outcome = try self.launch.executePending") orelse return error.TestUnexpectedResult;
    const returning = std.mem.indexOfPos(u8, source, execute, "if (outcome == .returning)") orelse return error.TestUnexpectedResult;
    const return_sync = std.mem.indexOfPos(u8, source, returning, "runner.synchronizeHeadphone(true);") orelse return error.TestUnexpectedResult;
    try std.testing.expect(entry_sync < execute);
    try std.testing.expect(execute < return_sync);
    try std.testing.expect(std.mem.indexOf(u8, source, ".notified => runner.synchronizeHeadphone(true),") != null);
}

test "launcher development screenshots capture after OSD and before present" {
    const source = @embedFile("frame_loop.zig");
    const osd_pos = std.mem.indexOf(u8, source, "chrome.prepareOsdStrip(ctx, layout)") orelse return error.TestUnexpectedResult;
    const capture_pos = std.mem.indexOf(u8, source, "dev_screenshot.capture") orelse return error.TestUnexpectedResult;
    const present_pos = std.mem.indexOf(u8, source, "self.present(target") orelse return error.TestUnexpectedResult;

    try std.testing.expect(osd_pos < capture_pos);
    try std.testing.expect(capture_pos < present_pos);
}

test "launcher development screenshots handle capture errors as error unions" {
    const source = @embedFile("frame_loop.zig");
    const capture_call = "dev_screenshot.capture" ++ "(ctx.io, target.surface.*, screenshotOrientation(target.lease != null)) " ++ "catch";
    try std.testing.expect(std.mem.indexOf(u8, source, capture_call) != null);
}

test "quiet launcher status iterations do not discover controls" {
    backend.reset();
    tmpfs.resetControlDiscoveryReads();
    vol_brt.vol_pending_write = false;
    vol_brt.br_pending_write = false;

    for (0..120) |_| runSteadyStateControls(ControlIteration);
    try std.testing.expectEqual(@as(u32, 0), backend.volume.tmpfs_calls);
    try std.testing.expectEqual(@as(u32, 0), backend.brightness.tmpfs_calls);
    try std.testing.expectEqual(@as(u32, 0), backend.audio.calls);
    try std.testing.expectEqual(@as(u32, 0), tmpfs.controlDiscoveryReads());
}
