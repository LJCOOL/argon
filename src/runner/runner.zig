//! Coordinates runner lifecycle, cores, and services.
const std = @import("std");
const linux = std.os.linux;
const core_frame = @import("core_frame");

const libretro = @import("libretro.zig");
const rom_zip = @import("rom_zip.zig");
const video = @import("video.zig");
const settings_card = @import("settings_card.zig");
const settings_snapshot = @import("settings_snapshot.zig");
const display_effect = @import("display_effect");
const cpu_ctl = @import("cpu_ctl.zig");
const osd = @import("osd");
const savestate = @import("savestate.zig");
const signal_mod = @import("signal.zig");
const idle = @import("idle");
const audio = @import("audio.zig");
const input = @import("input.zig");
const ff = @import("ff.zig");
const argonrun_log = @import("log.zig");
const device = @import("device");
const toml = @import("toml");
const vol_brt = @import("vol_brt");
const tmpfs = @import("tmpfs");
const input_map = @import("input_map");
const settings_mod = @import("settings");
const frame_benchmark = @import("frame_benchmark.zig");
const audio_ctl = @import("audio_ctl.zig");
const device_notify = @import("device_notify");
const control_iteration = @import("control_iteration.zig");
const shutdown_lifecycle = @import("shutdown_lifecycle.zig");
const save_state_menu = @import("save_state_menu.zig");
const UiLayout = @import("ui_layout");

/// Starts asynchronous audio priming.
pub fn primeAudioAsync(sample_rate: u32) void {
    audio.primeAsync(sample_rate);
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

    scale_mode: osd.ScaleMode,
    /// Carries the shared Fit and Stretch filter.
    scaling_filter: osd.ScalingFilter = .nearest,

    /// Carries the selected per-system display effect.
    display_effect: display_effect.DisplayEffect,

    /// Carries the selected launcher face-button convention.
    button_layout: input_map.ButtonLayout,

    /// Enables the system's optional L2 touch-control mapping.
    touch_controls: bool = false,

    aspect_ratio_override: ?[]const u8,

    core_options: []const toml.CoreOption,

    requires_bios: bool,

    overlay_path: ?[:0]const u8 = null,

    overlay_enabled: bool = true,

    overlay_fit_paths: []const []const u8 = &.{},

    overlay_integer_paths: []const []const u8 = &.{},

    system_tag: []const u8,

    screenshot_path: [:0]const u8,

    theme_background: u32,

    theme_foreground: u32,

    theme_accent: u32,

    io: std.Io,
};

/// Reports whether the automatic savestate was written successfully.
pub const RunResult = struct {
    /// Indicates that the automatic savestate exists after shutdown.
    autosave_saved: bool = false,
    /// Supplies a static launcher message when archive loading fails.
    launch_error: ?[]const u8 = null,
};

fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn envEquals(name: [*:0]const u8, expected: []const u8) bool {
    const value = std.c.getenv(name) orelse return false;
    return std.mem.eql(u8, std.mem.span(value), expected);
}

fn invokeCore(retro_run: *const fn () callconv(.c) void, intent: libretro.AvIntent) void {
    libretro.setAvIntent(intent);
    retro_run();
}

var mute_sync_state = audio_ctl.MuteSyncState{};

fn reportMuteReadFailure() void {
    argonrun_log.warn("runner: headphone state read failed; retrying");
}

fn restoreMuteNotification() void {
    device_notify.rearm();
    device_notify.restore();
}

fn applyHeadphoneState(muted: bool, show_volume_osd: bool) bool {
    if (!audio.trySetInternalMute(muted)) return false;
    audio.setHeadphoneBoost(muted);
    vol_brt.setHeadphone(muted);

    const level = vol_brt.currentVolumePercent();
    audio.setVolumeLevel(level);
    if (show_volume_osd) video.notifyVolumeChange(level);
    return true;
}

/// Synchronizes headphone hardware and gain after a notification or lifecycle boundary.
pub fn synchronizeHeadphone(force: bool) void {
    _ = audio_ctl.consumeAndApply(
        &mute_sync_state,
        force,
        device_notify.consume,
        restoreMuteNotification,
        tmpfs.readMuteState,
        @as(i64, @intCast(monotonicNs())),
        reportMuteReadFailure,
        applyHeadphoneState,
    );
}

const PendingHeadphoneOps = struct {
    /// Reports whether the signal handler has queued a hardware change.
    pub fn pending() bool {
        return device_notify.pending();
    }

    /// Applies one queued hardware change.
    pub fn synchronize() void {
        synchronizeHeadphone(false);
    }
};

/// Returns the last successfully synchronized headphone state for launcher rendering.
pub fn headphoneState() ?bool {
    return mute_sync_state.last;
}

/// Publishes the latest control changes after a core call.
const ControlIteration = struct {
    /// Borrows the input state owned by the running game.
    input_state: *input.State,

    /// Applies one pending volume change from the input runtime.
    pub fn consumePendingVolume(self: ControlIteration) void {
        if (input.consumePendingVolume(self.input_state)) |level| {
            audio.setVolumeLevel(level);
            video.notifyVolumeChange(level);
        }
    }

    /// Applies one pending brightness change from the input runtime.
    pub fn consumePendingBrightness(self: ControlIteration) void {
        if (input.consumePendingBrightness(self.input_state)) |level| {
            video.notifyBrightnessChange(level);
        }
    }

    /// Checks debounced volume persistence after control updates.
    pub fn checkVolumePersist(_: ControlIteration) void {
        vol_brt.checkVolumePersist();
    }

    /// Checks debounced brightness persistence after control updates.
    pub fn checkBrightnessPersist(_: ControlIteration) void {
        vol_brt.checkBrightnessPersist();
    }
};

/// Binds the lifecycle seam to the existing video shutdown operations.
const ShutdownVideoOps = struct {
    /// Drains and stops the video worker before shutdown capture.
    pub fn stopMmaWorker() void {
        video.stopMmaWorker();
    }

    /// Writes the retained core frame or removes a stale preview.
    pub fn saveSaveStateFrame(path: [:0]const u8) void {
        argonrun_log.info("runner: saving per-game core frame");
        if (video.writeSaveStateFrame(path)) return;
        _ = linux.unlinkat(linux.AT.FDCWD, path.ptr, 0);
        argonrun_log.warn("runner: core frame unavailable; removed stale preview");
    }

    /// Removes the screenshot at the supplied path.
    pub fn removeScreenshot(path: [:0]const u8) void {
        _ = linux.unlinkat(linux.AT.FDCWD, path.ptr, 0);
    }

    /// Renders the video shutdown animation.
    pub fn renderCrtShutdown() void {
        argonrun_log.info("runner: rendering CRT power-off animation");
        video.renderCrtShutdown();
    }

    /// Releases hardware video buffers after shutdown presentation.
    pub fn releaseMmaBuffers() void {
        video.releaseMmaBuffers();
    }
};

/// Performs the non-video core teardown between the final screenshot and CRT animation.
const ShutdownMiddle = struct {
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    savestate_path: [:0]const u8,
    save_path: [:0]const u8,
    swap_after_one_frame: *bool,
    save_ok: *bool,

    /// Stops audio, persists state and SRAM, tears down the core, and synchronizes storage.
    pub fn run(self: *@This()) void {
        argonrun_log.info("runner: shutdown: stopping audio");
        audio.stopGame();

        argonrun_log.info("runner: saving state");
        argonrun_log.info(self.savestate_path);
        self.save_ok.* = savestate.saveAndDiscard(self.fns, self.allocator, self.savestate_path);
        if (!self.save_ok.*) argonrun_log.err("runner: savestate alloc or serialize failed");
        savestate.writeSram(self.fns, self.save_path);

        self.swap_after_one_frame.* = false;
        libretro.env_state.disk_control_callback = null;

        self.fns.retro_unload_game();
        self.fns.retro_deinit();

        argonrun_log.info("runner: sync");
        _ = linux.syscall0(.sync);
    }

    /// Reports whether shutdown state persistence succeeded.
    pub fn stateSaved(self: *const @This()) bool {
        return self.save_ok.*;
    }
};

fn checkBiosDir(bios_dir: [:0]const u8) void {
    const known_bios = [_][]const u8{
        "scph5500.bin",    "scph5501.bin", "scph5502.bin",
        "psxonpsp660.bin", "scph101.bin",  "scph7001.bin",
        "scph1001.bin",
    };
    const fd_raw = linux.open(bios_dir.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: PS1 BIOS directory not found: {s}", .{bios_dir}) catch "runner: PS1 BIOS directory not found";
        argonrun_log.warn(msg);
        return;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    var found = false;
    var dirent_buf: [2048]u8 align(8) = undefined;
    outer: while (true) {
        const ret = linux.syscall3(.getdents64, @intCast(fd), @intFromPtr(&dirent_buf), dirent_buf.len);
        const ret_i: isize = @bitCast(ret);
        if (ret_i <= 0) break;
        var offset: usize = 0;
        const valid_bytes = @as(usize, @intCast(ret_i));
        while (offset < valid_bytes) {
            if (offset + 20 > valid_bytes) break;
            const reclen = std.mem.readInt(u16, dirent_buf[offset + 16 ..][0..2], .little);

            if (reclen < 20 or offset + reclen > valid_bytes) break;
            const name_start = offset + 19;
            const name_slice = dirent_buf[name_start .. offset + reclen];
            const name_end = std.mem.indexOfScalar(u8, name_slice, 0) orelse name_slice.len;
            const name = name_slice[0..name_end];
            for (known_bios) |bios| {
                if (std.ascii.eqlIgnoreCase(name, bios)) {
                    found = true;
                    break :outer;
                }
            }
            offset += reclen;
        }
    }
    if (!found) {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: no PS1 BIOS file found in {s}", .{bios_dir}) catch "runner: no PS1 BIOS file found";
        argonrun_log.warn(msg);
    }
}

/// Runs one core session through shutdown and reports automatic-save success.
pub fn runGame(allocator: std.mem.Allocator, params: GameParams) RunResult {
    const run_start_ns = monotonicNs();

    argonrun_log.open(device.logs_path ++ "/argon.log");

    settings_card.setTheme(params.theme_background, params.theme_foreground, params.theme_accent);
    osd.setSettingsButtonLayout(params.button_layout);

    if (params.requires_bios) checkBiosDir(params.bios_dir);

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
    video.resetState();
    const settings_content = settings_mod.readFileAlloc(params.io, allocator, device.data_path ++ "/settings.toml");
    const requested_ui_scale: ?u8 = if (settings_content) |content| blk: {
        defer allocator.free(content);
        osd.setAnimationsEnabled(settings_mod.parseAnimations(content));
        const atlas = @import("atlas");
        atlas.setFont(atlas.fontFromName(settings_mod.parseFont(content)));
        break :blk settings_mod.parseUiScale(content);
    } else null;
    video.setUiScale(requested_ui_scale);
    const runner_ui_layout = UiLayout.init(device.config.screen_width, device.config.screen_height, requested_ui_scale, device.config.default_ui_scale);

    ff.resetState();
    signal_mod.resetShutdown();

    libretro.g_system_dir = params.bios_dir.ptr;
    libretro.g_save_dir = params.saves_dir.ptr;

    var core_options_z: []libretro.CoreOptionZ = &.{};
    if (params.core_options.len > 0) {
        core_options_z = allocator.alloc(libretro.CoreOptionZ, params.core_options.len) catch blk: {
            argonrun_log.warn("runner: OOM building core_options_z; using empty slice");
            break :blk &.{};
        };
        if (core_options_z.len > 0) {
            var i: usize = 0;
            while (i < params.core_options.len) : (i += 1) {
                core_options_z[i] = .{
                    .key = params.core_options[i].key,
                    .value_z = allocator.dupeZ(u8, params.core_options[i].value) catch blk: {
                        argonrun_log.warn("runner: OOM dupeZ core option value");
                        break :blk null;
                    },
                };
            }
        }
    }
    libretro.g_core_options = core_options_z;

    const dlerror_fn: *const fn () callconv(.c) ?[*:0]const u8 = @ptrCast(&std.c.dlerror);
    var core_lib = std.DynLib.open(params.core_so_path) catch |err| {
        var dl_buf: [512]u8 = undefined;
        const dl_msg: []const u8 = if (dlerror_fn()) |s| blk: {
            var i: usize = 0;
            while (s[i] != 0 and i < dl_buf.len - 1) : (i += 1) dl_buf[i] = s[i];
            break :blk dl_buf[0..i];
        } else "(no dlerror)";
        var buf: [512]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: DynLib.open failed: {s}: {s}", .{ @errorName(err), dl_msg }) catch "runner: DynLib.open failed";
        argonrun_log.err(msg);
        return .{};
    };
    defer core_lib.close();

    {
        const dlopen_ms = (monotonicNs() - run_start_ns) / 1_000_000;
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: core dlopen done +{d} ms", .{dlopen_ms}) catch "runner: core dlopen done";
        argonrun_log.info(msg);
    }

    const fns = libretro.resolveCore(&core_lib) catch |err| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: resolveCore failed: {s}", .{@errorName(err)}) catch "runner: resolveCore failed";
        argonrun_log.err(msg);
        return .{};
    };

    cpu_ctl.writePidFile(linux.getpid());
    defer cpu_ctl.removePidFile();

    signal_mod.install();

    var input_state: input.State = .{};
    input.init(&input_state, params.touch_controls) catch |err| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: input.init failed: {s}", .{@errorName(err)}) catch "runner: input.init failed";
        argonrun_log.err(msg);
    };
    input.bind(&input_state);
    defer {
        input.unbind();
        input.deinit(&input_state);
    }
    const control_ops: ControlIteration = .{ .input_state = &input_state };

    fns.retro_set_environment(libretro.environmentCallback);

    const effective_overlay: ?[:0]const u8 = if (params.overlay_enabled) params.overlay_path else null;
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

    {
        const init_ms = (monotonicNs() - run_start_ns) / 1_000_000;
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: retro_init done +{d} ms", .{init_ms}) catch "runner: retro_init done";
        argonrun_log.info(msg);
    }

    if (fns.retro_set_controller_port_device) |set_port| {
        set_port(0, libretro.RETRO_DEVICE_JOYPAD);
        for (1..4) |port| {
            set_port(@intCast(port), libretro.RETRO_DEVICE_NONE);
        }
        argonrun_log.info("runner: ports configured: 0=JOYPAD 1-3=NONE");
    } else {
        argonrun_log.warn("runner: core does not export retro_set_controller_port_device — port isolation skipped");
    }

    var sys_info: libretro.c.retro_system_info = undefined;
    fns.retro_get_system_info(&sys_info);

    var rom_data_opt: ?[]u8 = null;
    defer if (rom_data_opt) |d| allocator.free(d);

    var zip_content: ?rom_zip.Content = null;
    defer if (zip_content) |*content| content.deinit();
    const is_zip = std.ascii.eqlIgnoreCase(std.fs.path.extension(params.rom_path), ".zip");
    const core_extensions = if (sys_info.valid_extensions != null) std.mem.span(sys_info.valid_extensions) else "";
    if (is_zip and !rom_zip.useNativeZip(params.core_name, core_extensions)) {
        zip_content = rom_zip.load(allocator, params.io, params.rom_path, params.rom_extensions, sys_info.need_fullpath) catch |err| {
            var error_buf: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&error_buf, "runner: ZIP load failed: {s}", .{@errorName(err)}) catch "runner: ZIP load failed";
            argonrun_log.err(message);
            fns.retro_deinit();
            return .{ .launch_error = switch (err) {
                error.NoMatchingRom => "ZIP contains no ROM for this system",
                error.MultipleRoms => "ZIP contains multiple matching ROMs",
                error.InvalidRomSize => "ZIP ROM is empty or exceeds 256 MiB",
                error.CrcMismatch, error.SizeMismatch => "ZIP ROM is corrupt",
                error.OutOfMemory => "Not enough memory to load ZIP ROM",
                else => "Cannot load ZIP: invalid or unsupported archive",
            } };
        };
    }

    const game_info: libretro.c.retro_game_info = blk: {
        if (zip_content) |content| {
            break :blk .{
                .path = content.path.ptr,
                .data = if (content.data) |data| data.ptr else null,
                .size = if (content.data) |data| data.len else 0,
                .meta = null,
            };
        }
        if (sys_info.need_fullpath) {
            break :blk .{
                .path = params.rom_path.ptr,
                .data = null,
                .size = 0,
                .meta = null,
            };
        } else {
            const rom_fd_raw: isize = @bitCast(linux.open(params.rom_path.ptr, .{ .ACCMODE = .RDONLY }, 0));
            if (rom_fd_raw < 0) {
                argonrun_log.err("runner: RomOpenFailed");
                fns.retro_deinit();
                return .{};
            }
            const rom_fd: i32 = @intCast(rom_fd_raw);
            defer _ = linux.close(rom_fd);

            var rom_size_u64: u64 = 0;
            _ = linux.llseek(rom_fd, 0, &rom_size_u64, 2);
            var seek_result: u64 = 0;
            _ = linux.llseek(rom_fd, 0, &seek_result, 0);
            if (rom_size_u64 == 0 or rom_size_u64 > 0x1000_0000) {
                argonrun_log.err("runner: RomStatFailed");
                fns.retro_deinit();
                return .{};
            }
            const rom_size: usize = @intCast(rom_size_u64);
            const rom_data = allocator.alloc(u8, rom_size) catch {
                argonrun_log.err("runner: OutOfMemory");
                fns.retro_deinit();
                return .{};
            };
            var total: usize = 0;
            while (total < rom_size) {
                const n: isize = @bitCast(linux.pread(rom_fd, rom_data.ptr + total, rom_size - total, @intCast(total)));
                if (n <= 0) {
                    argonrun_log.err("runner: RomReadFailed");
                    allocator.free(rom_data);
                    fns.retro_deinit();
                    return .{};
                }
                total += @intCast(n);
            }
            rom_data_opt = rom_data;
            break :blk .{
                .path = params.rom_path.ptr,
                .data = rom_data.ptr,
                .size = rom_data.len,
                .meta = null,
            };
        }
    };

    const loaded = fns.retro_load_game(&game_info);
    if (!loaded) {
        argonrun_log.err("runner: retro_load_game returned false");
        fns.retro_deinit();
        return .{ .launch_error = if (is_zip) "Core could not load ZIP ROM" else null };
    }

    {
        const load_ms = (monotonicNs() - run_start_ns) / 1_000_000;
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: retro_load_game ok +{d} ms", .{load_ms}) catch "runner: retro_load_game ok";
        argonrun_log.info(msg);
    }

    var av_info: libretro.c.retro_system_av_info = undefined;
    fns.retro_get_system_av_info(&av_info);

    {
        var av_buf: [128]u8 = undefined;
        const av_msg = std.fmt.bufPrint(&av_buf, "runner: AV info: fps={d:.2} sample_rate={d}", .{ av_info.timing.fps, @as(u32, @intFromFloat(av_info.timing.sample_rate)) }) catch "runner: AV info: (format failed)";
        argonrun_log.info(av_msg);
    }

    video.setScaleParams(params.scale_mode, params.aspect_ratio_override, av_info.geometry);
    video.setDisplayEffect(params.display_effect);
    video.setScalingFilter(params.scaling_filter);
    settings_card.restoreDsLayout(&params, allocator);
    libretro.ds_native_present = if (std.mem.eql(u8, params.core_name, "dsperate")) video.presentNativeDs else null;
    defer libretro.ds_native_present = null;

    var ds_overclock = cpu_ctl.beginDsOverclock(params.core_name);
    if (ds_overclock == null) cpu_ctl.setCpuGovernorOndemand();
    defer if (ds_overclock) |*clock| clock.restore();

    {
        const prime_join_start_ns = monotonicNs();
        audio.startGame(@intFromFloat(av_info.timing.sample_rate));
        const prime_join_ms = (monotonicNs() - prime_join_start_ns) / 1_000_000;
        var pj_buf: [80]u8 = undefined;
        const pj_msg = std.fmt.bufPrint(&pj_buf, "runner: startGame (incl. prime join) +{d} ms total +{d} ms", .{ prime_join_ms, (monotonicNs() - run_start_ns) / 1_000_000 }) catch "runner: startGame done";
        argonrun_log.info(pj_msg);
    }

    synchronizeHeadphone(true);
    audio.setVolumeLevel(vol_brt.currentVolumePercent());

    savestate.loadSram(&fns, allocator, params.save_path);
    argonrun_log.info("runner: SRAM load attempted (no-op if file not found or core manages saves)");

    if (params.autoload) {
        if (savestate.load(&fns, allocator, params.savestate_path)) {
            const ss_ms = (monotonicNs() - run_start_ns) / 1_000_000;
            var ss_buf: [64]u8 = undefined;
            const ss_msg = std.fmt.bufPrint(&ss_buf, "runner: savestate loaded +{d} ms", .{ss_ms}) catch "runner: savestate loaded";
            argonrun_log.info(ss_msg);
        } else {
            argonrun_log.info("runner: savestate: file not found or failed to load");
        }
    } else {
        argonrun_log.info("runner: savestate write-only (fresh start)");
    }

    // Track the latest core frame for menus and shutdown. Native DS reuses owned staging; other paths retain pixels for duplicate null callbacks.
    video.requestSaveStateFrame(allocator);

    const frame_target_ns: u64 = if (av_info.timing.fps > 0.0)
        @intFromFloat(1_000_000_000.0 / av_info.timing.fps)
    else
        16_666_666;

    const ff_target_ns: u64 = frame_target_ns / ff.FF_FRAME_CAP;

    const ds_benchmark_enabled = std.mem.eql(u8, params.core_name, "dsperate") and
        envEquals("ARGON_DS_BENCHMARK", "1");
    var benchmark_window: frame_benchmark.Window = .{};
    var benchmark_audio_baseline: @TypeOf(audio.performanceStats()) = .{};
    var benchmark_raw_baseline: video.RawCaptureStats = .{ .count = 0, .total_ns = 0 };
    var benchmark_complete = false;

    var perf_work_ns: u64 = 0;
    var perf_max_ns: u64 = 0;
    var perf_over: u32 = 0;
    var perf_frames: u32 = 0;

    var perf_skips: u32 = 0;

    const SKIP_CAP: u32 = 1;
    var skip_count: u32 = 0;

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

    const perf_log_enabled: bool = perf_log_startup or video.blit_stage_timing_enabled;

    const SPIN_NS: u64 = 2_000_000;
    var window_start_ns: u64 = 0;
    var deadline_ns: u64 = monotonicNs() + frame_target_ns;

    var swap_after_one_frame: bool = false;

    var menu_hold_start_ns: u64 = 0;

    var chord_live_prev: bool = false;

    var ff_pace_prev: bool = false;

    var ff_prev_active: bool = false;

    var ff_last_present_ns: u64 = 0;
    var should_exit: bool = false;
    var active_save_state_menu: ?save_state_menu.Menu = null;
    var save_state_menu_canvas: ?[]u32 = null;
    defer {
        if (active_save_state_menu) |*menu| menu.deinit(allocator);
        if (save_state_menu_canvas) |pixels| allocator.free(pixels);
        input.setSaveStateMenuActive(&input_state, false);
        video.clearSaveStateFrame();
    }

    var idle_last_activity_ns: i64 = 0;
    var idle_warning_active = false;
    var idle_warning_started_ns: i64 = 0;

    idle_last_activity_ns = @as(i64, @intCast(monotonicNs()));

    while (!signal_mod.isShutdownRequested()) {
        const frame_start_ns = monotonicNs();
        if (window_start_ns == 0) window_start_ns = frame_start_ns;
        var benchmark_elapsed_ns: ?u64 = null;

        input.inputPollCallback();
        if (input.consumePendingScreenSwap(&input_state)) video.toggleDsScreens();

        if (active_save_state_menu == null and input.consumePendingSaveStateOpen(&input_state)) {
            input.setSaveStateMenuActive(&input_state, true);
            const pending_frame = video.saveStateFrameView();

            const menu_pixel_count = std.math.mul(usize, @as(usize, device.config.screen_width), @as(usize, device.config.screen_height)) catch 0;
            if (menu_pixel_count == 0) {
                argonrun_log.err("runner: save-state menu canvas size invalid");
                input.setSaveStateMenuActive(&input_state, false);
            } else if (allocator.alloc(u32, menu_pixel_count)) |pixels| {
                save_state_menu_canvas = pixels;
                active_save_state_menu = save_state_menu.Menu.open(allocator, params.io, params.savestate_slot_dir, pending_frame) catch |err| blk: {
                    var err_buf: [128]u8 = undefined;
                    const err_msg = std.fmt.bufPrint(&err_buf, "runner: save-state menu open failed: {s}", .{@errorName(err)}) catch "runner: save-state menu open failed";
                    argonrun_log.err(err_msg);
                    allocator.free(pixels);
                    save_state_menu_canvas = null;
                    input.setSaveStateMenuActive(&input_state, false);
                    break :blk null;
                };
                if (active_save_state_menu) |*menu| menu.ui_layout = runner_ui_layout;
            } else |err| {
                var err_buf: [128]u8 = undefined;
                const err_msg = std.fmt.bufPrint(&err_buf, "runner: save-state menu canvas allocation failed: {s}", .{@errorName(err)}) catch "runner: save-state menu canvas allocation failed";
                argonrun_log.err(err_msg);
                input.setSaveStateMenuActive(&input_state, false);
            }
        }

        if (active_save_state_menu) |*menu| {
            const menu_button_layout: save_state_menu.Menu.ButtonLayout = switch (params.button_layout) {
                .nintendo => .nintendo,
                .playstation => .playstation,
            };
            while (input.consumeSaveStateMenuEvent(&input_state)) |event| {
                _ = menu.handle(save_state_menu.eventForButtonLayout(event, menu_button_layout), &fns, allocator);
            }

            const now_i: i64 = @intCast(monotonicNs());
            menu.renderWithLayout(allocator, save_state_menu_canvas.?, now_i, .{
                .background = params.theme_background,
                .foreground = params.theme_foreground,
                .accent = params.theme_accent,
            }, menu_button_layout);
            video.presentUiFrame(save_state_menu_canvas.?);

            if (menu.transitionComplete(now_i)) {
                menu.deinit(allocator);
                active_save_state_menu = null;
                allocator.free(save_state_menu_canvas.?);
                save_state_menu_canvas = null;
                input.setSaveStateMenuActive(&input_state, false);
            }

            if (monotonicNs() < deadline_ns) {
                const remain_ns = deadline_ns -| monotonicNs();
                if (remain_ns > SPIN_NS) {
                    const sleep_ns = remain_ns - SPIN_NS;
                    const sleep_ts: linux.timespec = .{
                        .sec = @intCast(sleep_ns / 1_000_000_000),
                        .nsec = @intCast(sleep_ns % 1_000_000_000),
                    };
                    _ = linux.clock_nanosleep(.MONOTONIC, .{ .ABSTIME = false }, &sleep_ts, null);
                }
                while (monotonicNs() < deadline_ns) std.atomic.spinLoopHint();
            }
            deadline_ns += frame_target_ns;
            const menu_after_ns = monotonicNs();
            if (menu_after_ns > deadline_ns + frame_target_ns) deadline_ns = menu_after_ns + frame_target_ns;
            continue;
        }

        const settings_open_edge = input.consumePendingSettingsOpen(&input_state);
        if (settings_open_edge) menu_hold_start_ns = 0;
        const open_requested = !ds_benchmark_enabled and settings_open_edge and osd.get().active_osd != .settings;
        if (open_requested) {
            video.skip_frame = false;
            skip_count = 0;
        }

        const capture_outcome = settings_snapshot.runOneFrame(open_requested, &capture_ops);
        const core_ran_this_loop = capture_outcome != .not_requested;
        if (settings_snapshot.shouldOpen(capture_outcome)) {
            if (osd.get().active_osd == .hints) {
                osd.startDismissal(@as(i64, @intCast(monotonicNs())));
            }
            settings_card.initialize(&params, allocator);
            osd.triggerOsd(.settings, 0, 0, 0, @as(i64, @intCast(monotonicNs())));
        } else if (capture_outcome == .failed) {
            argonrun_log.warn("runner: settings snapshot failed; card remains closed");
        }

        if (osd.get().active_osd == .settings) {
            settings_card.handle(&params, allocator, &input_state);
        } else {
            if (!core_ran_this_loop) {
                if (ds_benchmark_enabled) {
                    if (benchmark_window.hashSlotForNextFrame()) |slot| video.requestBenchmarkFrameHash(slot);
                    const core_start_ns = monotonicNs();
                    invokeCore(fns.retro_run, .require_video);
                    control_iteration.runSteadyStateControls(control_ops, false);
                    benchmark_elapsed_ns = (monotonicNs() -| core_start_ns) -| video.takeBenchmarkHashCostNs();
                } else {
                    invokeCore(fns.retro_run, if (std.mem.eql(u8, params.core_name, "dsperate") and
                        (video.skip_frame or video.ff_suppress_present)) .suppress_video else .normal);
                    control_iteration.runSteadyStateControls(control_ops, false);
                }
            }
            video.renderOsdIfActive();

            video.renderDiscOsdIfActive();

            video.renderBrightnessOsdIfActive();

            control_iteration.runSteadyStateControls(control_ops, true);
            control_iteration.synchronizePendingHeadphone(PendingHeadphoneOps);

            {
                if (input_state.r_chord_live and !chord_live_prev and osd.get().active_osd == .hints) osd.startDismissal(@as(i64, @intCast(monotonicNs())));
                chord_live_prev = input_state.r_chord_live;

                if (input_state.menu_held) {
                    if (menu_hold_start_ns == 0) {
                        menu_hold_start_ns = monotonicNs();
                    } else if (monotonicNs() - menu_hold_start_ns >= 500_000_000) {
                        if (osd.get().active_osd == .none and !input_state.r_chord_live) {
                            video.notifyHintOsd();
                        }
                    }
                } else {
                    if (menu_hold_start_ns != 0) {
                        menu_hold_start_ns = 0;
                    }

                    if (osd.get().active_osd == .hints and
                        (osd.get().anim_state == .visible or osd.get().anim_state == .held_visible))
                    {
                        osd.startDismissal(@as(i64, @intCast(monotonicNs())));
                    }
                }
            }

            if (input.consumePendingDiscSwap(&input_state)) {
                if (!swap_after_one_frame) {
                    if (libretro.env_state.disk_control_callback) |*dcc| {
                        if (dcc.set_eject_state) |fn_ptr| _ = fn_ptr(true);
                        swap_after_one_frame = true;
                    }
                }
            }
            if (swap_after_one_frame) {
                if (libretro.env_state.disk_control_callback) |*dcc| {
                    swap_block: {
                        const get_num = dcc.get_num_images orelse {
                            argonrun_log.warn("disc: get_num_images null");
                            break :swap_block;
                        };
                        const get_idx = dcc.get_image_index orelse {
                            argonrun_log.warn("disc: get_image_index null");
                            break :swap_block;
                        };
                        const set_idx = dcc.set_image_index orelse {
                            argonrun_log.warn("disc: set_image_index null");
                            break :swap_block;
                        };
                        const set_eject = dcc.set_eject_state orelse {
                            argonrun_log.warn("disc: set_eject_state null");
                            break :swap_block;
                        };
                        const num_images = get_num();
                        const current_idx = get_idx();

                        const next_idx: c_uint = if (num_images == 0) 0 else (current_idx + 1) % num_images;
                        _ = set_idx(next_idx);
                        _ = set_eject(false);

                        const disc_display: u8 = if (next_idx + 1 > 255) 255 else @intCast(next_idx + 1);
                        video.notifyDiscSwap(disc_display);
                    }
                }
                swap_after_one_frame = false;
            }
        }

        const ff_toggle_edge = input.consumePendingFfToggle(&input_state);
        const ff_hold_edge = input.consumePendingFfHold(&input_state);
        if (ff.ff_momentary and !input_state.menu_held) ff.endHold();
        if (osd.get().active_osd != .settings) {
            if (ff_toggle_edge) ff.tapToggle();
            if (ff_hold_edge and input_state.r_chord_live) ff.engageHold();
        }

        const ff_pace_active = ff.ff_active and osd.get().active_osd != .settings;

        if (ff.ff_active != ff_prev_active) {
            if (ff.ff_active) {
                audio.setFastForwardMute(true);
                audio.ffRingFlush();
                video.skip_frame = false;
                skip_count = 0;
            } else {
                audio.ffRingFlush();
                audio.setFastForwardMute(false);
            }
            ff_prev_active = ff.ff_active;
        }

        if (ff_pace_active and ff_last_present_ns != 0 and monotonicNs() - ff_last_present_ns < 16_666_666) {
            video.ff_suppress_present = true;
        } else {
            video.ff_suppress_present = false;
            if (ff_pace_active) ff_last_present_ns = monotonicNs();
        }
        if (!ff_pace_active) ff_last_present_ns = 0;

        if (input.consumeAnyEventSeen(&input_state)) idle_last_activity_ns = @as(i64, @intCast(monotonicNs()));
        const idle_now_ns = @as(i64, @intCast(monotonicNs()));
        const idle_action = idle.checkIdleTimerState(idle_last_activity_ns, idle_warning_active, idle_warning_started_ns, idle_now_ns);
        switch (idle_action) {
            .noop => {},
            .enter_warning => {
                idle_warning_active = true;
                idle_warning_started_ns = idle_now_ns;
                if (osd.get().active_osd == .settings) {} else {
                    video.notifyIdleWarning();
                }
            },
            .cancel_warning => {
                idle_warning_active = false;
                idle_warning_started_ns = 0;
                video.dismissIdleWarning();
            },
            .power_off => signal_mod.markShutdownRequested(),
        }

        const work_end_ns = monotonicNs();
        const elapsed_ns = work_end_ns -| frame_start_ns;
        perf_work_ns += elapsed_ns;
        if (elapsed_ns > perf_max_ns) perf_max_ns = elapsed_ns;
        if (elapsed_ns > frame_target_ns) perf_over += 1;
        perf_frames += 1;

        if (video.skip_frame) {
            perf_skips += 1;
            if (monotonicNs() >= deadline_ns or skip_count >= SKIP_CAP) {
                video.skip_frame = false;
                skip_count = 0;
            } else {
                skip_count += 1;
            }
        } else {
            if (!ff_pace_active) {
                if (elapsed_ns > frame_target_ns) {
                    video.skip_frame = true;
                    skip_count = 1;
                }
            }
        }

        if (ds_benchmark_enabled) {
            if (benchmark_elapsed_ns) |elapsed| {
                switch (benchmark_window.record(elapsed, frame_target_ns)) {
                    .none => {},
                    .warmup_complete => {
                        benchmark_audio_baseline = audio.performanceStats();
                        benchmark_raw_baseline = video.rawCaptureStats();
                    },
                    .complete => |summary| {
                        const audio_delta = audio.performanceStats().subtract(benchmark_audio_baseline);
                        const raw_delta = video.rawCaptureStats().subtract(benchmark_raw_baseline);
                        const label = if (std.c.getenv("ARGON_DS_BENCHMARK_LABEL")) |value| std.mem.span(value) else "unlabelled";
                        var bench_buf: [768]u8 = undefined;
                        const bench_line = frame_benchmark.formatLog(&bench_buf, label, frame_target_ns, summary, .{
                            .hashes = video.benchmarkFrameHashes(),
                            .audio_dropped_frames = audio_delta.dropped_frames,
                            .audio_underrun_periods = audio_delta.underrun_periods,
                            .audio_send_failures = audio_delta.send_failures,
                            .raw_captures = raw_delta.count,
                            .raw_capture_ns = raw_delta.total_ns,
                        });
                        argonrun_log.info(bench_line);
                        benchmark_complete = true;
                    },
                }
            }
        }

        if (perf_frames == 600) {
            video.samplePanStats();
            if (perf_log_enabled) {
                const blit_avg_us: u64 = if (video.blit_frames > 0)
                    video.blit_ns_total / video.blit_frames / 1000
                else
                    0;
                const scale_avg_us: u64 = if (video.scale_frames > 0)
                    video.scale_ns_total / video.scale_frames / 1000
                else
                    0;
                const pan_avg_us: u64 = if (video.pan_frames > 0)
                    video.pan_ns_total / video.pan_frames / 1000
                else
                    0;
                const period_avg_us: u64 = (work_end_ns -| window_start_ns) / 600 / 1000;
                const raw_capture_avg_us: u64 = if (video.raw_capture_count > 0)
                    video.raw_capture_ns_total / video.raw_capture_count / 1000
                else
                    0;
                var pb: [512]u8 = undefined;
                const pm = if (video.blit_stage_timing_enabled) blk: {
                    const stage_frames = video.scale_frames;
                    const submission_avg_us: u64 = if (stage_frames > 0) video.submission_ns_total / stage_frames / 1000 else 0;
                    break :blk video.formatFramePerformanceLog(&pb, .{
                        .avg_us = perf_work_ns / 600 / 1000,
                        .max_us = perf_max_ns / 1000,
                        .budget_us = frame_target_ns / 1000,
                        .over_budget = perf_over,
                        .skip_frames = perf_skips,
                        .blit_avg_us = blit_avg_us,
                        .scale_avg_us = scale_avg_us,
                        .pan_avg_us = pan_avg_us,
                        .pan_frames = video.pan_frames,
                        .period_avg_us = period_avg_us,
                        .profile_enabled = true,
                        .raw_captures = video.raw_capture_count,
                        .raw_capture_avg_us = raw_capture_avg_us,
                        .submission_avg_us = submission_avg_us,
                    });
                } else video.formatFramePerformanceLog(&pb, .{
                    .avg_us = perf_work_ns / 600 / 1000,
                    .max_us = perf_max_ns / 1000,
                    .budget_us = frame_target_ns / 1000,
                    .over_budget = perf_over,
                    .skip_frames = perf_skips,
                    .blit_avg_us = blit_avg_us,
                    .scale_avg_us = scale_avg_us,
                    .pan_avg_us = pan_avg_us,
                    .pan_frames = video.pan_frames,
                    .period_avg_us = period_avg_us,
                    .profile_enabled = false,
                    .raw_captures = video.raw_capture_count,
                    .raw_capture_avg_us = raw_capture_avg_us,
                });
                argonrun_log.info(pm);
            }
            perf_work_ns = 0;
            perf_max_ns = 0;
            perf_over = 0;
            perf_skips = 0;
            perf_frames = 0;
            video.blit_ns_total = 0;
            video.blit_frames = 0;
            video.scale_ns_total = 0;
            video.scale_frames = 0;
            video.resetRawCaptureWindow();
            video.submission_ns_total = 0;
            window_start_ns = 0;
        }

        if (benchmark_complete) break;

        const pace_target_ns: u64 = if (ff_pace_active) ff_target_ns else frame_target_ns;
        if (ff_pace_active != ff_pace_prev) {
            deadline_ns = monotonicNs() + pace_target_ns;
            ff_pace_prev = ff_pace_active;
        } else {
            if (monotonicNs() < deadline_ns) {
                const remain_ns = deadline_ns -| monotonicNs();
                if (remain_ns > SPIN_NS) {
                    const sleep_ns = remain_ns - SPIN_NS;
                    const sleep_ts: linux.timespec = .{
                        .sec = @intCast(sleep_ns / 1_000_000_000),
                        .nsec = @intCast(sleep_ns % 1_000_000_000),
                    };
                    _ = linux.clock_nanosleep(.MONOTONIC, .{ .ABSTIME = false }, &sleep_ts, null);
                }
                while (monotonicNs() < deadline_ns) {
                    std.atomic.spinLoopHint();
                }
            }
            deadline_ns += pace_target_ns;

            const after_ns = monotonicNs();
            if (after_ns > deadline_ns + pace_target_ns) {
                deadline_ns = after_ns + pace_target_ns;
            }
        }

        if (input.consumeMenuReleased(&input_state)) {
            const hold_us = (@as(i64, input_state.menu_up_ts_sec) - @as(i64, input_state.menu_down_ts_sec)) * 1_000_000 +
                (@as(i64, input_state.menu_up_ts_usec) - @as(i64, input_state.menu_down_ts_usec));
            const exit_ok = !input.saveStateMenuIsActive(&input_state) and !input_state.menu_screen_swap_used and input.menuExitHolds(hold_us, input_state.menu_down_seen, input_state.menu_vol_used, input_state.menu_disc_used, input_state.menu_ff_used, input_state.menu_screenshot_used, input_state.menu_save_state_used) and
                osd.get().active_osd != .settings;
            input_state.menu_down_seen = false;
            input_state.menu_vol_used = false;
            input_state.menu_disc_used = false;
            input_state.menu_ff_used = false;
            input_state.menu_screenshot_used = false;
            input_state.menu_save_state_used = false;
            input_state.menu_screen_swap_used = false;
            if (exit_ok) {
                should_exit = true;
                break;
            }
        }
    }

    if (signal_mod.isShutdownRequested()) {
        if (!tmpfs.writeShutdownRequested(false)) argonrun_log.err("runner: failed to publish shutdown request");
    }

    if (should_exit or signal_mod.isShutdownRequested()) {
        video.requestSaveStateFrame(allocator);
        video.skip_frame = false;
        for (0..6) |_| {
            invokeCore(fns.retro_run, .require_video);
            if (video.saveStateFrameView() != null) break;
        }
    } else {
        video.clearSaveStateFrame();
    }

    var save_ok = false;
    var shutdown_middle = ShutdownMiddle{
        .fns = &fns,
        .allocator = allocator,
        .savestate_path = params.savestate_path,
        .save_path = params.save_path,
        .swap_after_one_frame = &swap_after_one_frame,
        .save_ok = &save_ok,
    };
    shutdown_lifecycle.runShutdownVideoLifecycle(
        ShutdownVideoOps,
        should_exit,
        signal_mod.isShutdownRequested(),
        params.screenshot_path,
        &shutdown_middle,
    );

    if (ds_overclock) |*clock| clock.restore() else cpu_ctl.restoreCpuGovernor();

    if (signal_mod.isShutdownRequested()) {
        if (!tmpfs.writeShutdownRequested(true)) argonrun_log.err("runner: failed to publish shutdown request");
    }

    libretro.g_core_options = &.{};
    if (core_options_z.len > 0) {
        for (core_options_z) |opt| {
            if (opt.value_z) |vz| {
                const val_slice: [:0]const u8 = std.mem.span(vz);
                allocator.free(val_slice);
            }
        }
        allocator.free(core_options_z);
    }

    argonrun_log.info("runner: game session complete");
    return .{ .autosave_saved = save_ok };
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const control_iteration = ModuleTestOwner.control_iteration;
} else struct {};
