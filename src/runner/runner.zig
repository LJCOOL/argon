//! Coordinates runner lifecycle, cores, and services.
const std = @import("std");
const linux = std.os.linux;
const core_frame = @import("core_frame");

const libretro = @import("libretro");
const rom_subsystem = @import("rom/root.zig");
const video = @import("video/root.zig");
const settings_card = @import("menu/root.zig").settings_card;
const settings_snapshot = @import("menu/root.zig").settings_snapshot;
const cpu_ctl = @import("cpu_ctl.zig");
const osd = @import("osd");
const savestate = @import("savestate/root.zig");
const signal_mod = @import("signal.zig");
const audio = @import("audio/root.zig");
const input = @import("runner_input");
const ff = @import("runner_ff");
const dev_recording = @import("dev_recording");
const argonrun_log = @import("runner_log");
const device = @import("device");
const toml = @import("toml");
const vol_brt = @import("vol_brt");
const input_map = @import("input_map");
const core_subsystem = @import("core/root.zig");
const console_settings = @import("console_settings");
const monotonicNs = @import("clock").monotonicNs;
const control_iteration = @import("menu/root.zig").control_iteration;
const frame_perf_mod = @import("frame_perf.zig");
const ds_benchmark = @import("ds_benchmark.zig");
const invokeCore = libretro.invokeCore;
const ff_pacing = @import("ff_pacing.zig");
const frame_pacing = @import("frame_pacing.zig");
const idle_watch = @import("idle_watch.zig");
const menu = @import("menu/root.zig");
const shutdown_session = @import("shutdown_session.zig");
const sleep_session = @import("sleep_session.zig");
const SleepOps = @import("sleep_ops.zig").SleepOps;
const cheats = @import("cheats/root.zig");
const cheat_overlay = @import("cheats/cheat_overlay.zig");
const ControlIteration = @import("menu/root.zig").ControlIteration;
const UiLayout = @import("ui_layout");

/// Retargets audio when the core reports a new sample rate; rejects implausible values.
fn applyCoreSampleRate(rate: f64) void {
    var buf: [64]u8 = undefined;
    argonrun_log.info(std.fmt.bufPrint(&buf, "audio: core sample rate -> {d:.2}", .{rate}) catch "audio: core sample rate changed");
    if (!(rate > 0 and rate < 1_000_000)) return;
    audio.setSourceRate(@intFromFloat(rate));
}

/// Starts asynchronous audio priming.
pub fn primeAudioAsync(sample_rate: u32) void {
    audio.primeAsync(sample_rate);
}

/// Joins audio priming; safe to call when none is pending.
pub fn joinAudioPrime() void {
    _ = audio.ensurePrimed();
}

/// Applies the runner audio volume level.
pub fn setAudioVolumeLevel(level: u8) void {
    audio.setVolumeLevel(level);
}

/// Persists runner audio mute state.
pub fn setInternalAudioMute(muted: bool) void {
    audio.setInternalMute(muted);
}

/// Reports whether shutdown was requested.
pub fn wasShutdownRequested() bool {
    return signal_mod.isShutdownRequested();
}

/// Shares the preview compositor settings type with launcher background composition.
pub const CorePreviewSettings = video.CorePreviewSettings;

/// Describes a runner-video preview destination rectangle.
pub const PreviewRect = video.PreviewRect;

/// Composes a retained raw frame using temporary settings, preserving live video state.
pub fn renderCorePreviewWithSettings(
    allocator: std.mem.Allocator,
    destination: []u32,
    rect: PreviewRect,
    frame: core_frame.FrameView,
    settings: CorePreviewSettings,
) bool {
    return video.renderCorePreviewWithSettings(allocator, destination, rect, frame, settings);
}

/// Copies the current autosave into the Restore slot.
pub fn saveRestoreSlot(
    allocator: std.mem.Allocator,
    src_auto_path: [:0]const u8,
    src_ss_path: [:0]const u8,
    slot_dir_path: [:0]const u8,
) bool {
    return savestate.copyToRestoreSlot(allocator, src_auto_path, src_ss_path, slot_dir_path);
}

/// Prefetches a core and ROM off the main thread during launcher transitions.
pub const launch_prefetch = rom_subsystem.launch_prefetch;

/// Carries paths, options, and runtime configuration.
pub const GameParams = struct {
    core_name: [:0]const u8,

    rom_path: [:0]const u8,

    /// Selects compatible ROM entries inside cartridge ZIPs.
    rom_extensions: []const []const u8 = &.{},

    core_so_path: [:0]const u8,

    save_path: [:0]const u8,

    saves_dir: [:0]const u8,

    bios_dir: [:0]const u8,

    savestate_path: [:0]const u8,

    /// Carries the per-game Restore and manual-slot directory.
    savestate_slot_dir: [:0]const u8,

    autoload: bool,

    /// Carries the console's persisted scale, overlay, effect, and DS layout.
    console: console_settings.ConsoleOverrides,

    /// Carries the requested UI scale, or null for the device default.
    ui_scale: ?u8,

    /// Carries the selected launcher face-button convention.
    button_layout: input_map.ButtonLayout,

    /// Enables the system's optional L2 touch-control mapping.
    touch_controls: bool = false,

    /// Enables the system's N64 L2 layout switch and R2 C-button shift.
    n64_control_layouts: bool = false,

    /// Gives the core analog stick positions when the device has sticks.
    analog_sticks: bool = false,

    aspect_ratio_override: ?[]const u8,

    core_options: []const toml.CoreOption,

    requires_bios: bool,

    /// Carries the absolute fit-mode overlay, or null when the system has none.
    overlay_fit_path: ?[:0]const u8 = null,

    /// Carries the absolute integer-mode overlay, or null when the system has none.
    overlay_integer_path: ?[:0]const u8 = null,

    /// Carries the absolute overscale-mode overlay, or null when the system has none.
    overlay_overscale_path: ?[:0]const u8 = null,

    /// Offers Overscale in the settings card for this system and resolution.
    overscale_allowed: bool = false,

    /// Offers Integer in the settings card for this system.
    integer_allowed: bool = true,

    /// Names the effect the settings card offers for this system.
    native_display_effect: osd.DisplayEffect = .off,

    system_tag: []const u8,

    screenshot_path: [:0]const u8,

    theme_background: u32,

    theme_foreground: u32,

    theme_accent: u32,

    io: std.Io,

    /// Supplies a core and ROM prefetched with the same allocator; runGame takes ownership.
    prefetched: ?launch_prefetch.Claimed = null,
};

/// Reports whether the automatic savestate was written successfully.
pub const RunResult = struct {
    /// Indicates that the automatic savestate exists after shutdown.
    autosave_saved: bool = false,
    /// Supplies a static launcher message when archive loading fails.
    launch_error: ?[]const u8 = null,
};

/// Synchronizes headphone hardware and gain after a notification or lifecycle boundary.
pub fn synchronizeHeadphone(force: bool) void {
    audio.synchronizeHeadphone(force);
}

/// Returns the last successfully synchronized headphone state for launcher rendering.
pub fn headphoneState() ?bool {
    return audio.headphoneState();
}

/// Opens input through `Ops`, logs the error name on failure, and returns a launcher message.
fn startInput(comptime Ops: type, state: *input.State, mode: input.Mode) ?[]const u8 {
    Ops.init(state, mode) catch |err| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: input.init failed, refusing launch: {s}", .{@errorName(err)}) catch "runner: input.init failed, refusing launch";
        argonrun_log.err(msg);
        return "Input device unavailable";
    };
    return null;
}

/// Runs one core session through shutdown and reports automatic-save success.
pub fn runGame(allocator: std.mem.Allocator, params: GameParams) RunResult {
    const run_start_ns = monotonicNs();
    // Bind before any setup that touches video state, such as the OSD theme.
    var video_state: video.State = .{};
    video.bind(&video_state);
    defer video.unbind();

    argonrun_log.open(device.logs_path ++ "/argon.log", .append);

    settings_card.resetSession();
    settings_card.setTheme(params.theme_background, params.theme_foreground, params.theme_accent);
    osd.setSettingsButtonLayout(params.button_layout);

    if (params.requires_bios) rom_subsystem.checkBios(params.bios_dir);

    const perf_log_startup: bool = if (std.c.getenv("ARGON_PERF_LOG")) |v| std.mem.len(v) > 0 else false;

    {
        var start_buf: [512]u8 = undefined;
        const start_msg = std.fmt.bufPrint(&start_buf, "runner: started core={s} path={s} rom={s}", .{ params.core_name, params.core_so_path, params.rom_path }) catch "runner: started";
        argonrun_log.info(start_msg);
    }

    libretro.setAvIntent(.normal);
    defer libretro.setAvIntent(.normal);
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_0RGB1555;

    libretro.env_state.disk_control_callback = null;
    libretro.env_state.serialization_quirks = 0;
    video.resetState();
    const requested_ui_scale = params.ui_scale;
    video.setUiScale(requested_ui_scale);
    const runner_ui_layout = UiLayout.init(device.config.screen_width, device.config.screen_height, requested_ui_scale, device.config.default_ui_scale);

    ff.resetState();
    signal_mod.resetShutdown();

    libretro.g_system_dir = params.bios_dir.ptr;
    libretro.g_save_dir = params.saves_dir.ptr;

    const core_options_z = core_subsystem.buildCoreOptions(allocator, params.core_options);
    libretro.g_core_options = core_options_z;
    defer {
        libretro.g_core_options = &.{};
        core_subsystem.releaseCoreOptions(allocator, core_options_z);
    }

    var prefetched_rom: ?rom_subsystem.LoadedRom = if (params.prefetched) |claimed| claimed.rom else null;
    defer if (prefetched_rom) |*unused| unused.deinit(allocator);
    var core_lib = if (params.prefetched) |claimed| claimed.lib else core_subsystem.openCoreLibrary(params.core_so_path) orelse return .{};
    defer {
        core_lib.close();
        core_subsystem.trimHeap();
        core_subsystem.logCoreMemory("runner: memory after core close");
    }

    if (params.prefetched != null) {
        core_subsystem.logSince("runner: core dlopen done (prefetched)", run_start_ns);
    } else {
        core_subsystem.logSince("runner: core dlopen done", run_start_ns);
    }

    const fns = libretro.resolveCore(&core_lib) catch |err| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: resolveCore failed: {s}", .{@errorName(err)}) catch "runner: resolveCore failed";
        argonrun_log.err(msg);
        return .{};
    };

    // Handler outlives the pid file, so the daemon never sees default SIGTERM.
    signal_mod.install();
    defer signal_mod.restore();

    cpu_ctl.writePidFile(linux.getpid());
    defer cpu_ctl.removePidFile();

    var input_state: input.State = .{};
    if (startInput(input, &input_state, .{ .touch_controls = params.touch_controls, .n64_control_layouts = params.n64_control_layouts, .analog_sticks = params.analog_sticks })) |message| return .{ .launch_error = message };
    input.setButtonLayout(&input_state, params.button_layout);
    input.bind(&input_state);
    defer {
        input.unbind();
        input.deinit(&input_state);
    }
    var audio_state: audio.State = .{};
    audio.bind(&audio_state);
    defer audio.unbind();
    const control_ops: ControlIteration = .{ .input_state = &input_state };

    fns.retro_set_environment(libretro.environmentCallback);

    const effective_overlay = osd.overlayForMode(params.console.scale_mode, params.console.overlay, params.overlay_fit_path, params.overlay_integer_path, params.overlay_overscale_path);
    video.init(params.io, allocator, effective_overlay) catch |err| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: video.init failed: {s}", .{@errorName(err)}) catch "runner: video.init failed";
        argonrun_log.err(msg);
        return .{};
    };
    defer video.deinit();

    fns.retro_set_video_refresh(video.videoRefreshCallback);
    fns.retro_set_audio_sample(audio.audioSampleCallback);
    fns.retro_set_audio_sample_batch(audio.audioSampleBatchCallback);
    fns.retro_set_input_poll(input.inputPollCallback);
    fns.retro_set_input_state(input.inputStateCallback);

    fns.retro_init();

    core_subsystem.logSince("runner: retro_init done", run_start_ns);

    core_subsystem.configurePorts(&fns);

    var sys_info: libretro.c.retro_system_info = undefined;
    fns.retro_get_system_info(&sys_info);
    var rom = if (prefetched_rom) |claimed_rom| blk: {
        prefetched_rom = null;
        break :blk claimed_rom;
    } else switch (rom_subsystem.loadRom(allocator, params.io, params.core_name, params.rom_path, params.rom_extensions, &fns, sys_info)) {
        .loaded => |loaded_rom| loaded_rom,
        .failed => |launch_error| return .{ .launch_error = launch_error },
    };
    defer rom.deinit(allocator);
    const game_info = rom.game_info;
    const is_zip = rom.is_zip;

    const loaded = libretro.loadGame(&fns, &game_info, input_state.analog_sticks);
    if (!loaded) {
        argonrun_log.err("runner: retro_load_game returned false");
        fns.retro_deinit();
        return .{ .launch_error = if (is_zip) "Core could not load ZIP ROM" else null };
    }

    if (params.prefetched != null) {
        core_subsystem.logSince("runner: retro_load_game ok (prefetched)", run_start_ns);
    } else {
        core_subsystem.logSince("runner: retro_load_game ok", run_start_ns);
    }
    if (input_state.analog_sticks) argonrun_log.info("runner: port 0 switched to DUALSHOCK");
    rom_subsystem.refreshDiscHint();

    // Outlives the overlay, sleep and shutdown users: its deinit defer runs after the final save.
    var cheat_session = cheats.Session.init(allocator, params.io, &fns, params.core_name, params.rom_path, params.savestate_slot_dir);
    defer cheat_session.deinit();
    input.setCheatsAvailable(&input_state, cheat_session.available());
    {
        var cheats_buf: [64]u8 = undefined;
        argonrun_log.info(if (cheat_session.available())
            std.fmt.bufPrint(&cheats_buf, "runner: cheats loaded: {d}", .{cheat_session.count()}) catch "runner: cheats loaded"
        else if (fns.retro_cheat_reset == null or fns.retro_cheat_set == null)
            "runner: cheats unavailable: core has no cheat entry points"
        else
            "runner: cheats unavailable: no usable cheat file");
    }
    osd.setHintsShowCheats(cheat_session.available());

    var av_info: libretro.c.retro_system_av_info = undefined;
    fns.retro_get_system_av_info(&av_info);

    core_subsystem.logAvInfo(av_info);

    video.setScaleParams(params.console.scale_mode, params.aspect_ratio_override, av_info.geometry);
    video.setCoreFps(if (av_info.timing.fps > 0.0) av_info.timing.fps else 60.0);
    video.setDisplayEffect(params.console.display_effect);
    settings_card.applyDsLayout(params.console.ds_layout);
    libretro.ds_native_present = if (std.mem.eql(u8, params.core_name, "dsperate")) video.presentNativeDs else null;
    defer libretro.ds_native_present = null;

    var ds_overclock = cpu_ctl.beginDsOverclock(params.core_name);
    if (ds_overclock == null) cpu_ctl.setCpuGovernorOndemand();

    core_subsystem.startAudio(&audio_state, av_info.timing.sample_rate, run_start_ns);
    libretro.sample_rate_changed = applyCoreSampleRate;
    defer libretro.sample_rate_changed = null;
    libretro.fps_changed = video.setCoreFps;
    defer libretro.fps_changed = null;

    audio.synchronizeHeadphone(true);
    audio.setVolumeLevel(vol_brt.currentVolumePercent());

    savestate.loadSram(&fns, allocator, params.save_path);
    argonrun_log.info("runner: SRAM load attempted (no-op if file not found or core manages saves)");

    var autoloaded = false;
    if (params.autoload) {
        // Cores that need an initialized emulator reject states until one frame has run.
        if (libretro.loadNeedsFirstFrame()) invokeCore(fns.retro_run, .suppress_video);
        if (savestate.load(&fns, allocator, params.savestate_path)) {
            autoloaded = true;
            core_subsystem.logSince("runner: savestate loaded", run_start_ns);
        } else {
            argonrun_log.info("runner: savestate: file not found or failed to load");
        }
    } else {
        argonrun_log.info("runner: savestate write-only (fresh start)");
    }
    startCheats(cheats.Session, &cheat_session, autoloaded, params.savestate_path);
    var rewind = savestate.RewindRecorder.init(allocator, &fns, params.savestate_slot_dir);
    defer rewind.deinit();

    // Track the latest core frame for menus and shutdown. Native DS reuses owned staging; other paths retain pixels for duplicate null callbacks.
    video.requestSaveStateFrame(allocator);

    const frame_target_ns: u64 = if (av_info.timing.fps > 0.0)
        @intFromFloat(1_000_000_000.0 / av_info.timing.fps)
    else
        16_666_666;

    var bench = ds_benchmark.Benchmark.init(params.core_name);

    const CaptureOps = struct {
        fns: *const @TypeOf(fns),
        control_ops: ControlIteration,

        /// Requests retention of the next valid core frame.
        pub fn request(self: *@This()) void {
            _ = self;
            video.requestRawSnapshot();
        }

        /// Runs the loaded core for exactly one frame.
        pub fn runCore(self: *@This()) void {
            const frame_limit: u8 = 6;
            for (0..frame_limit) |_| {
                invokeCore(self.fns.retro_run, .require_video);
                if (video.rawSnapshotReady()) break;
            }
            control_iteration.runSteadyStateControls(self.control_ops, false);
        }

        /// Reports whether the core frame was retained successfully.
        pub fn ready(self: *@This()) bool {
            _ = self;
            return video.rawSnapshotReady();
        }

        /// Cancels a pending snapshot after a frame without a valid result.
        pub fn cancel(self: *@This()) void {
            _ = self;
            video.cancelRawSnapshot();
        }
    };
    var capture_ops = CaptureOps{ .fns = &fns, .control_ops = control_ops };

    var frame_perf = frame_perf_mod.FramePerf{ .log_enabled = perf_log_startup or video_state.perf.blit_stage_timing_enabled };

    var deadline_ns: u64 = monotonicNs() + frame_target_ns;

    var swap_after_one_frame: bool = false;

    var menu_button_state: menu.MenuButton = .{};

    var ff_pacing_state: ff_pacing.FfPacing = .{};
    var should_exit: bool = false;
    var save_overlay: savestate.Overlay = .{};
    var overlay_config: savestate.Config = .{
        .io = params.io,
        .slot_dir = params.savestate_slot_dir,
        .ui_layout = runner_ui_layout,
        .button_layout = params.button_layout,
        .background = params.theme_background,
        .foreground = params.theme_foreground,
        .accent = params.theme_accent,
        .cheats = &cheat_session,
    };
    defer {
        save_overlay.deinit(allocator);
        input.setSaveStateMenuActive(&input_state, false);
        video.clearSaveStateFrame();
    }

    var cheats_card: cheat_overlay.Overlay = .{};
    const cheats_config: cheat_overlay.Config = .{
        .io = params.io,
        .slot_dir = params.savestate_slot_dir,
        .ui_layout = runner_ui_layout,
        .button_layout = params.button_layout,
        .background = params.theme_background,
        .foreground = params.theme_foreground,
        .accent = params.theme_accent,
        .session = &cheat_session,
    };
    defer {
        cheats_card.deinit(allocator);
        input.setCheatMenuActive(&input_state, false);
    }

    var idle_state = idle_watch.IdleWatch.init();

    var sleep_ops = SleepOps{
        .fns = &fns,
        .allocator = allocator,
        .savestate_path = params.savestate_path,
        .save_path = params.save_path,
        .screenshot_path = params.screenshot_path,
        .audio_state = &audio_state,
        .cheats = &cheat_session,
        .rewind = &rewind,
    };

    const is_dsperate = std.mem.eql(u8, params.core_name, "dsperate");
    while (!signal_mod.isShutdownRequested()) {
        if (device.config.capabilities.suspend_to_ram) switch (signal_mod.takeSleepRequest()) {
            .none => {},
            .missed => argonrun_log.warn("runner: sleep: device slept before the runner could save"),
            .sleep => {
                sleep_session.run(SleepOps, &sleep_ops);
                if (signal_mod.isShutdownRequested()) break;
                deadline_ns = monotonicNs() + frame_target_ns;
            },
        };
        const frame_start_ns = monotonicNs();
        frame_perf.beginFrame(frame_start_ns);
        var benchmark_elapsed_ns: ?u64 = null;

        input.setSettingsOpen(&input_state, osd.get().active_osd == .settings);
        input.inputPollCallback();
        if (input.consumePendingRecordToggle(&input_state)) {
            toggleRecording(params.io);
            if (dev_recording.active()) frame_perf.clearSkip(&video_state);
        }
        if (input.consumePendingScreenSwap(&input_state)) video.toggleDsScreens();

        overlay_config.play_ms = rewind.playMs();
        save_overlay.openIfRequested(allocator, &input_state, overlay_config);
        // Consumed every frame; dropped while Save States is showing.
        cheats_card.openIfRequested(allocator, &input_state, cheats_config, save_overlay.menu != null);
        if (cheats_card.runFrame(allocator, &input_state, &fns, cheats_config)) {
            rewind.pause();
            frame_pacing.pace(&deadline_ns, frame_target_ns);
            continue;
        }
        // Recorded menu frames advance UI time by one fixed 60 Hz step each.
        video.stepMenuRecordClock(dev_recording.active() and
            (input.saveStateMenuIsActive(&input_state) or osd.get().active_osd == .settings));
        if (save_overlay.runFrame(allocator, &input_state, &fns, overlay_config)) {
            rewind.pause();
            if (save_overlay.consumeLoaded()) rewind.restartInterval();
            frame_pacing.pace(&deadline_ns, frame_target_ns);
            continue;
        }

        const settings_open_edge = input.consumePendingSettingsOpen(&input_state);
        if (settings_open_edge) menu_button_state.hold_start_ns = 0;
        const open_requested = !bench.enabled and settings_open_edge and osd.get().active_osd != .settings;
        if (open_requested) {
            frame_perf.clearSkip(&video_state);
        }

        const capture_outcome = settings_snapshot.runOneFrame(open_requested, &capture_ops);
        const core_ran_this_loop = capture_outcome != .not_requested;
        if (settings_snapshot.shouldOpen(capture_outcome)) {
            if (osd.get().active_osd == .hints) {
                osd.startDismissal(@as(i64, @intCast(monotonicNs())));
            }
            settings_card.initialize(&params, allocator);
            osd.triggerOsd(.settings, 0, 0, 0, @as(i64, @intCast(video.uiNowNs())));
        } else if (capture_outcome == .failed) {
            argonrun_log.warn("runner: settings snapshot failed; card remains closed");
        }

        const settings_frame = osd.get().active_osd == .settings;
        if (settings_frame) {
            rewind.pause();
            settings_card.handle(&params, allocator, &input_state);
        } else {
            if (!core_ran_this_loop) {
                if (bench.enabled) {
                    benchmark_elapsed_ns = bench.runFrame(fns.retro_run, control_ops);
                } else {
                    invokeCore(fns.retro_run, steadyCoreAvIntent(
                        is_dsperate,
                        video_state.flags.skip_frame or video_state.flags.ff_suppress_present,
                        dev_recording.active(),
                    ));
                    control_iteration.runSteadyStateControls(control_ops, false);
                }
            }
            video.renderOsdIfActive();

            video.renderDiscOsdIfActive();

            video.renderBrightnessOsdIfActive();

            control_iteration.runSteadyStateControls(control_ops, true);
            control_iteration.synchronizePendingHeadphone(audio.PendingHeadphoneOps);

            menu_button_state.updateHints(&input_state);

            rom_subsystem.stepDiscSwap(&input_state, &swap_after_one_frame);
            if (input.consumePendingControlLayoutChange(&input_state)) video.notifyControlLayout(input_state.n64_stick_layout);

            // Inside the frame's measured work, so a slow snapshot skips a frame instead of drifting.
            if (!bench.enabled and rewind.tick(monotonicNs())) {
                rewind.capture(video.saveStateFrameView(), cheat_session.sidecarBytes(allocator));
            }
        }

        const ff_pace_active = ff_pacing_state.update(&input_state, &frame_perf, &video_state);

        idle_state.update(&input_state);

        const work_end_ns = frame_perf.endFrame(&video_state, frame_start_ns, frame_target_ns, deadline_ns, ff_pace_active, dev_recording.active());

        bench.record(benchmark_elapsed_ns, frame_target_ns);

        frame_perf.flushWindow(&video_state, work_end_ns, frame_target_ns);

        if (bench.complete) break;

        ff_pacing_state.pace(&deadline_ns, ff_pace_active, frame_target_ns);

        if (menu.MenuButton.consumeExit(&input_state)) {
            should_exit = true;
            break;
        }
    }

    // Finished and freed before the autosave needs the card and its own state buffer.
    rewind.finish();
    rewind.deinit();

    const shutdown_sidecar = cheat_session.sidecarBytes(allocator);
    defer if (shutdown_sidecar) |bytes| allocator.free(bytes);
    const save_ok = shutdown_session.run(allocator, &fns, .{
        .savestate_path = params.savestate_path,
        .save_path = params.save_path,
        .screenshot_path = params.screenshot_path,
        .cheat_sidecar = shutdown_sidecar,
    }, should_exit, &swap_after_one_frame, &ds_overclock, &audio_state, &video_state);

    argonrun_log.info("runner: game session complete");
    return .{ .autosave_saved = save_ok };
}

/// Adopts the autoloaded state's cheat sidecar, or applies the persisted set on a fresh start or failed autoload.
fn startCheats(comptime Session: type, session: *Session, autoloaded: bool, savestate_path: [:0]const u8) void {
    if (autoloaded) session.adoptFromSidecar(savestate_path) else session.applyStartup();
}

/// Chooses the core's AV intent for a steady-state frame. dsperate may skip video on a
/// skipped or fast-forwarded frame, except while recording, when every tick must present.
fn steadyCoreAvIntent(is_dsperate: bool, skip_video: bool, recording: bool) libretro.AvIntent {
    return if (is_dsperate and skip_video and !recording) .suppress_video else .normal;
}

/// Starts or stops a recording take; starting drops any fast-forward.
fn toggleRecording(io: std.Io) void {
    dev_recording.toggle(io);
    if (dev_recording.active()) ff.resetState();
}

const ModuleTestOwner = @This();

const runner_startInput = startInput;

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const control_iteration = ModuleTestOwner.control_iteration;
    /// Provides the input startup gate for regression tests.
    pub const startInput = runner_startInput;
    /// Provides the input state type for regression tests.
    pub const InputState = input.State;
    /// Provides the original declaration for regression tests.
    pub const InputMode = input.Mode;
    /// Provides the steady-state AV intent choice for regression tests.
    pub const steadyCoreAvIntent = ModuleTestOwner.steadyCoreAvIntent;
    /// Provides the AV intent type for regression tests.
    pub const AvIntent = libretro.AvIntent;
    /// Provides the cheat startup choice for regression tests.
    pub const startCheats = ModuleTestOwner.startCheats;
    /// Provides the frame-skip start rule for regression tests.
    pub const startsSkip = frame_perf_mod.startsSkip;
} else struct {};
