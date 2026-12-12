//! Starts the launcher process and loop.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");

const fb_mod = @import("fb");
const z2d = @import("z2d");
const dev_screenshot = @import("dev_screenshot");
const dev_recording = @import("dev_recording");
const argon_mod = @import("systems");
const browse = @import("browse");
const log = @import("log");
const runner = @import("runner");
const daemon = @import("daemon");
const atlas = @import("atlas");
const screen_mod = @import("screen");
const tmpfs = @import("tmpfs");
const game_launch = @import("game_launch");
const input_dispatch = @import("input_dispatch");
const charging_screen = @import("charging_screen");
const recents = @import("recents");
const render_frame = @import("render_frame");
const background_cache_mod = @import("background_cache");
const vol_brt = @import("vol_brt");
const art_worker = @import("art_worker");
const autosave = @import("autosave");
const launch_runtime = @import("launch_runtime");
const input_runtime = @import("input_runtime");
const art_schedule = @import("art_schedule");
const boot = @import("boot");
const frame_loop = @import("frame_loop");
const art_mod = @import("art");
const cover_pool = @import("cover_pool");
const device_notify = @import("device_notify");
const crash_report = @import("crash_report");

/// Prints faulting addresses and backtraces to stderr in release builds, which the supervisor logs.
pub const std_options: std.Options = .{ .enable_segfault_handler = true };

/// Adds the faulting mapping and code words ahead of the default crash trace.
pub const debug = struct {
    /// Writes the crash report, then runs the default handler.
    pub fn handleSegfault(addr: ?usize, name: []const u8, opt_ctx: ?std.debug.CpuContextPtr) noreturn {
        crash_report.report(addr, opt_ctx);
        std.debug.defaultHandleSegfault(addr, name, opt_ctx);
    }
};

comptime {
    device.output_contract.requireAll(
        device.Presenter,
        device.PresenterLease,
        device.PresenterSubmitInfo,
        device.PresenterCompletion,
        device.FramePresenter,
        device.AudioSink,
        device.DisplayMemory,
    );
}

const buf_size = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;

extern "c" fn mallopt(param: c_int, value: c_int) c_int;

/// Fixes glibc's mmap threshold so large frees unmap; the vendor kernel lacks madvise, so heap holes never shrink.
fn pinMallocThresholds() void {
    if (comptime @import("builtin").os.tag != .linux or !@import("builtin").abi.isGnu()) return;
    const m_trim_threshold: c_int = -1;
    const m_mmap_threshold: c_int = -3;
    _ = mallopt(m_mmap_threshold, 128 * 1024);
    _ = mallopt(m_trim_threshold, 256 * 1024);
}

fn backgroundCacheOptIn() bool {
    const value = std.c.getenv("ARGON_LAUNCHER_MI_GFX_BACKGROUND_CACHE") orelse return true;
    return !std.mem.eql(u8, std.mem.span(value), "0");
}

/// Initializes launcher resources, runs the frame loop, and propagates top-level failures.
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    pinMallocThresholds();

    try device_notify.install();

    const boot_start_ns = screen_mod.getMonotonicNs();
    var boot_log_buf: [96]u8 = undefined;

    var power_worker = daemon.PowerWorker.start() catch |err| switch (err) {
        error.AlreadyRunning => std.process.exit(75),
        else => return err,
    };
    var poweroff_waited = false;
    defer if (!poweroff_waited) power_worker.stopAndWait();

    vol_brt.loadVolumePersist();
    vol_brt.refreshVolumeTmpfs();
    vol_brt.loadBrightnessPersist();
    vol_brt.applyCurrentBrightness();
    vol_brt.refreshBrightnessTmpfs();

    log.open(device.logs_path ++ "/argon.log", .rotate);
    defer log.close();
    log.info("argon started");
    device.input.start() catch {
        log.err("input: merged device unavailable");
        return error.InputOpenFailed;
    };

    const perf_log_enabled: bool = if (std.c.getenv("ARGON_PERF_LOG")) |v| std.mem.len(v) > 0 else false;

    {
        const card_fd_raw = linux.open(device.alsa_card_dir ++ "/cards", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        const card_fd_i: isize = @bitCast(card_fd_raw);
        if (card_fd_i >= 0) {
            const card_fd: i32 = @intCast(card_fd_i);
            var card_buf: [512]u8 = undefined;
            const n_raw = linux.read(card_fd, &card_buf, card_buf.len);
            _ = linux.close(card_fd);
            const n: isize = @bitCast(n_raw);
            if (n > 0) {
                var line_start: usize = 0;
                while (line_start < @as(usize, @intCast(n))) {
                    const end = std.mem.indexOfScalarPos(u8, card_buf[0..@intCast(n)], line_start, '\n') orelse @as(usize, @intCast(n));
                    const line = std.mem.trim(u8, card_buf[line_start..end], " \t\r\n");
                    if (line.len > 0) log.info(line);
                    line_start = end + 1;
                }
            }
        }
    }

    runner.primeAudioAsync(48000);
    defer runner.joinAudioPrime();

    {
        const vol = tmpfs.readVolume();
        if (vol != 0) runner.setAudioVolumeLevel(vol);
    }
    {
        const ms = @divTrunc(screen_mod.getMonotonicNs() - boot_start_ns, 1_000_000);
        const msg = std.fmt.bufPrint(&boot_log_buf, "boot: audio prime spawned (async) +{d} ms", .{ms}) catch "boot: audio prime spawned (async)";
        log.info(msg);
    }

    const allocator = std.heap.c_allocator;

    if (comptime device.config.capabilities.speaker_amp) device.enableSpeakerAmp();

    runner.synchronizeHeadphone(true);

    var sfc = try z2d.Surface.init(
        .image_surface_argb,
        allocator,
        @intCast(device.config.screen_width),
        @intCast(device.config.screen_height),
    );
    defer sfc.deinit(allocator);

    const bg_pixels_buf = try allocator.alloc(z2d.pixel.ARGB, device.config.screen_width * device.config.screen_height);
    defer allocator.free(bg_pixels_buf);
    const bg_raw_buf = try allocator.alloc(z2d.pixel.ARGB, bg_pixels_buf.len);
    defer allocator.free(bg_raw_buf);

    std.debug.assert(bg_pixels_buf.len == sfc.image_surface_argb.buf.len);

    // display-owner-exception: debt: the launcher keeps one fb fd for the GPU presenter, vsync and page setup; move behind the display with the frame loop fd plumbing
    const fd = linux.open(device.config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd);
    if (fd_i < 0) {
        log.err("fb open failed");
        return error.OpenFailed;
    }
    const fd_int: i32 = @intCast(fd_i);
    defer _ = linux.close(fd_int);

    var db_var_info: fb_mod.FbVarScreenInfo = undefined;
    // The hardware presenter needs three pages; two pages still serve software paths, which alternate pages 0 and 1.
    // display-owner-exception: debt: three-page setup must precede openDisplay so it probes the multi-page layout
    const db_enabled: bool = fb_mod.setupMultiBuffer(fd_int, &db_var_info, 3) or fb_mod.setupDoubleBuffer(fd_int, &db_var_info);
    var db_page: u1 = 0;

    // Deferred before the display opens so it runs after display.close: hands the panel back to
    // fbdev for the console, charging and updater screens.
    defer device.closeDisplayScreen();
    device.useSharedScreen();
    // Opened after the page setup so it sees the multi-page layout the presenter set up.
    var display = device.openDisplay() catch {
        log.err("display open failed");
        return error.OpenFailed;
    };
    defer display.close();
    // Launcher drawing is upright and logical; the display or GPU presenter applies the panel turn.
    atlas.setPixelTarget(.hardware);

    const in_fd = linux.open(device.config.input_device, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const in_fd_i: isize = @bitCast(in_fd);
    if (in_fd_i < 0) {
        log.err("input open failed");
        return error.InputOpenFailed;
    }
    const in_fd_int: i32 = @intCast(in_fd_i);
    defer _ = linux.close(in_fd_int);
    {
        const ms = @divTrunc(screen_mod.getMonotonicNs() - boot_start_ns, 1_000_000);
        const msg = std.fmt.bufPrint(&boot_log_buf, "boot: fb+input ready +{d} ms", .{ms}) catch "boot: fb+input ready";
        log.info(msg);
    }

    if (dev_screenshot.devModeEnabled()) dev_recording.resumeAtStartup(io);
    const loaded_settings = boot.loadSettings(io, allocator);
    const launcher_layout = render_frame.Layout.init(device.config.screen_width, device.config.screen_height, loaded_settings.ui_scale, device.config.default_ui_scale);
    const launcher_metrics = render_frame.LauncherMetrics.init(launcher_layout);
    const saved_theme = loaded_settings.saved_theme;
    const view_mode = loaded_settings.view_mode;
    const button_layout = loaded_settings.button_layout;
    const current_theme_name = loaded_settings.current_theme_name;
    const theme = saved_theme;
    vol_brt.lights.setEnabled(loaded_settings.lights_enabled);
    vol_brt.lights.setAccent(theme.accent);

    const systems = boot.scanSystems(allocator, io, &sfc, &display) catch |e| return e;
    defer argon_mod.freeSystems(allocator, systems);

    var info_buf: [128]u8 = undefined;
    const info_msg = std.fmt.bufPrint(&info_buf, "found {d} systems", .{systems.len}) catch "found systems";
    log.info(info_msg);
    {
        const ms = @divTrunc(screen_mod.getMonotonicNs() - boot_start_ns, 1_000_000);
        const msg = std.fmt.bufPrint(&boot_log_buf, "boot: scanSystems done +{d} ms", .{ms}) catch "boot: scanSystems done";
        log.info(msg);
    }

    {
        const regular_36 = atlas.regular_36.header.pixel_offset + atlas.regular_36.pixels.len;
        const regular_32 = atlas.regular_32.header.pixel_offset + atlas.regular_32.pixels.len;
        const regular_28 = atlas.regular_28.header.pixel_offset + atlas.regular_28.pixels.len;
        const bold_36 = atlas.bold_36.header.pixel_offset + atlas.bold_36.pixels.len;
        const bold_32 = atlas.bold_32.header.pixel_offset + atlas.bold_32.pixels.len;
        const bold_28 = atlas.bold_28.header.pixel_offset + atlas.bold_28.pixels.len;
        const total = regular_36 + regular_32 + regular_28 + bold_36 + bold_32 + bold_28;
        var mem_buf: [256]u8 = undefined;
        const mem_msg = std.fmt.bufPrint(&mem_buf, "atlas memory: total={d} bytes (regular_36={d}, regular_32={d}, regular_28={d}, bold_36={d}, bold_32={d}, bold_28={d})", .{
            total,
            regular_36,
            regular_32,
            regular_28,
            bold_36,
            bold_32,
            bold_28,
        }) catch "atlas memory: (fmt err)";
        log.info(mem_msg);
    }

    const max_visible = launcher_metrics.list_capacity;

    const osd_last_read: u8 = vol_brt.currentVolumePercent();

    const brt_osd_last_read: u8 = vol_brt.currentBrightnessPercent();

    var ctx = input_dispatch.Ctx.init(.{
        .allocator = allocator,
        .io = io,
        .in_fd_int = in_fd_int,
        .systems = systems,
        .max_visible = max_visible,
        .ui_scale = launcher_layout.scale,
        .theme = theme,
        .current_theme_name = current_theme_name,
        .saved_theme = saved_theme,
        .button_layout = button_layout,
        .view_mode = view_mode,
        .osd_last_read = osd_last_read,
        .brt_osd_last_read = brt_osd_last_read,
        .recents_path = device.recents_path,
        .screen = boot.initialScreen(),
    });
    defer ctx.deinit();

    ctx.refreshLatestAutosave();

    ctx.recents_roms = recents.buildRecentsList(ctx.allocator, ctx.io, ctx.recents_path, ctx.systems) catch |err| recents_boot_blk: {
        var err_buf: [128]u8 = undefined;
        const err_msg = std.fmt.bufPrint(&err_buf, "recents boot resolve failed: {}", .{err}) catch @constCast("recents boot resolve failed");
        log.err(err_msg);
        break :recents_boot_blk ctx.allocator.dupe(browse.RomEntry, &.{}) catch &.{};
    };

    ctx.bg_raw_buf = bg_raw_buf;
    boot.reloadLatestBackground(&ctx, bg_pixels_buf);

    const charging_result = try charging_screen.run(ctx.allocator, ctx.io, &sfc, fd_int, ctx.in_fd_int, db_enabled, &db_page, &display, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, &power_worker, launcher_layout);
    if (charging_result == .poweroff_requested) {
        frame_loop.finishScreen(true);
        try power_worker.waitForPoweroff();
        poweroff_waited = true;
        return;
    }

    // Declared before the presenter so it is freed after the presenter releases every plan that references its slots.
    var pool: ?cover_pool.CoverPool = null;
    defer if (pool) |*p| p.deinit();
    var presenter = device.Presenter.init(
        allocator,
        io,
        fd_int,
        db_enabled,
        &db_var_info,
        &db_page,
    );
    defer presenter.deinit();

    art_worker.art_worker.max_ui_scale = device.config.default_ui_scale;
    if (!art_worker.art_worker.start(allocator, io)) log.err("art worker start failed");

    defer art_worker.art_worker.stop();

    var launch = launch_runtime.LaunchRuntime.init(&ctx, bg_pixels_buf);

    var resume_buffers = boot.ResumeBuffers{};
    const browse_state = boot.buildBrowseState(ctx.allocator, ctx.io, ctx.systems, &sfc, &display) catch |e| return e;
    const mode = browse_state.mode;
    const consoles = browse_state.consoles;
    const flat_roms = browse_state.flat_roms;
    ctx.screen = if (mode == .console_folder)
        .{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } }
    else
        .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = flat_roms,
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
        } };
    defer if (mode == .console_folder) browse.freeConsoleList(ctx.allocator, consoles);
    defer if (mode == .flat_list) browse.freeRomList(ctx.allocator, flat_roms);

    var resume_plan = if (boot.cancelResumeIfMenuHeld(ctx.in_fd_int)) boot.ResumePlan{} else boot.prepareResume(ctx.allocator, ctx.io, ctx.systems, mode, consoles, flat_roms, &resume_buffers);
    defer if (resume_plan.console_roms_owned) browse.freeRomList(ctx.allocator, resume_plan.console_roms);

    var did_resume = false;
    var resume_identity: ?autosave.Identity = null;
    if (resume_plan.marker) |marker| {
        if (game_launch.launchGame(ctx.allocator, ctx.io, ctx.systems, ctx.in_fd_int, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, ctx.button_layout, &ctx.banner_msg, .{ .from_marker = marker }, null)) |v| {
            did_resume = true;
            resume_identity = boot.canonicalResumeIdentity(ctx.allocator, ctx.io, ctx.systems, v, &resume_buffers.canonical_rom_buf);
        }
    }

    if (did_resume) switch (resume_plan.action) {
        .flat => |idx| {
            ctx.screen.rom_browse.selected = idx;
            ctx.screen.rom_browse.scroll = idx;
            ctx.settleTo(idx);
        },
        .console => |match| {
            ctx.screen = boot.consoleResumeScreen(consoles, match.console_index, resume_plan.console_roms, match.rom_index);
            ctx.settleTo(match.rom_index);
            resume_plan.console_roms_owned = false;
        },
        .clear_marker, .free_then_clear_marker, .noop => {},
    };

    if (resume_identity) |identity| {
        launch.beginResume(identity);
    }

    presenter.start();
    const cover_pool_slot_bytes: u32 = @intCast(art_mod.targetForScale(art_worker.art_worker.max_ui_scale).bytes_per_source);
    if (presenter.enabled()) pool = frame_loop.openCoverPool(cover_pool_slot_bytes);

    var background_cache: ?background_cache_mod.BackgroundCache = null;
    if (presenter.enabled() and backgroundCacheOptIn()) {
        background_cache = background_cache_mod.BackgroundCache.init(
            allocator,
            device.config.screen_width,
            device.config.screen_height,
            true,
        ) catch null;
    }
    defer if (background_cache) |*cache| cache.deinit();
    var raw_background_cache: ?background_cache_mod.BackgroundCache = null;
    if (background_cache != null) {
        raw_background_cache = background_cache_mod.BackgroundCache.init(
            allocator,
            device.config.screen_width,
            device.config.screen_height,
            true,
        ) catch null;
    }
    defer if (raw_background_cache) |*cache| cache.deinit();

    {
        const ms = @divTrunc(screen_mod.getMonotonicNs() - boot_start_ns, 1_000_000);
        const msg = std.fmt.bufPrint(&boot_log_buf, "boot: entering main loop +{d} ms", .{ms}) catch "boot: entering main loop";
        log.info(msg);
    }

    var input = input_runtime.InputRuntime.init(.{
        .ctx = &ctx,
        .bg_pixels_buf = bg_pixels_buf,
        .in_fd = in_fd_int,
        .launch = &launch,
        .art_worker = &art_worker.art_worker,
        .idle_last_activity_ns = screen_mod.getMonotonicNs(),
    });
    var art = art_schedule.ArtSchedule{};
    var loop = frame_loop.FrameLoop.init(.{
        .ctx = &ctx,
        .surface = &sfc,
        .bg_pixels_buf = bg_pixels_buf,
        .fd_int = fd_int,
        .display = &display,
        .db_enabled = db_enabled,
        .db_page = &db_page,
        .db_var_info = &db_var_info,
        .power_worker = &power_worker,
        .poweroff_waited = &poweroff_waited,
        .art_worker = &art_worker.art_worker,
        .perf_log_enabled = perf_log_enabled,
        .presenter = &presenter,
        .background_cache = if (background_cache != null) &background_cache.? else null,
        .raw_background_cache = if (raw_background_cache != null) &raw_background_cache.? else null,
        .cover_pool = &pool,
        .cover_pool_slot_bytes = cover_pool_slot_bytes,
    }, &input, &launch, &art);
    try loop.run();
}
