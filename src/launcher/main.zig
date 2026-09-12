//! Starts the launcher process and loop.

const std = @import("std");
const math = std.math;
const linux = std.os.linux;
const device = @import("device");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const argon_mod = @import("argon");
const browse = @import("browse");
const log = @import("log");
const runner = @import("runner");
const coverflow_mod = @import("coverflow");
const daemon = @import("daemon");
const footer = @import("footer");
const blur = @import("blur");
const osd = @import("osd");
const update = @import("update");
const atlas = @import("atlas");
const screen_mod = @import("screen");
const tmpfs = @import("tmpfs");
const input_mod = @import("input");
const marquee = @import("marquee");
const fast_scroll = @import("fast_scroll");
const scheduler = @import("scheduler");
const screenshot = @import("screenshot");
const game_launch = @import("game_launch");
const input_dispatch = @import("input_dispatch");
const console_settings = @import("console_settings");
const charging_screen = @import("charging_screen");
const recents = @import("recents");
const render_mod = @import("render_mod");
const render_frame = @import("render_frame");
const chrome = @import("chrome");
const idle = @import("idle");
const vol_brt = @import("vol_brt");
const art_worker = @import("art_worker");
const autosave = @import("autosave");
const launch_runtime_mod = @import("launch_runtime");
const input_runtime_mod = @import("input_runtime");
const input_map = @import("input_map");
const boot = @import("boot");

comptime {
    if (!@hasDecl(@This(), "waitForPoweroffWithError")) {
        @compileError("main must propagate poweroff wait errors");
    }
    if (!@hasDecl(@This(), "pollPoweroffWithError")) {
        @compileError("main must poll retained power worker before frame work");
    }
}

fn identityHash(parts: []const []const u8) u64 {
    var hash: u64 = 14695981039346656037;
    for (parts) |part| {
        for (part) |byte| {
            hash ^= byte;
            hash *%= 1099511628211;
        }
        hash ^= 0xff;
        hash *%= 1099511628211;
    }
    return hash;
}

fn artWindowHasPixels(cache: anytype, roms: []const browse.RomEntry, selected: usize) bool {
    if (roms.len == 0 or selected >= roms.len) return false;
    const start: usize = if (selected >= 1) selected - 1 else 0;
    const end: usize = @min(selected + 2, roms.len);
    var idx = start;
    while (idx < end) : (idx += 1) {
        if (cache.getPixels(idx, roms[idx].file_path) == null) return false;
    }
    return true;
}

const buf_size = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;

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

test "runner shutdown requests poweroff only while the worker is running" {
    try std.testing.expect(shouldRequestRunnerPoweroff(.running));
    try std.testing.expect(!shouldRequestRunnerPoweroff(.poweroff_started));
}

/// Initializes launcher resources, runs the frame loop, and propagates top-level failures.
pub fn main(init: std.process.Init) !void {
    const io = init.io;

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

    log.open();
    defer log.close();
    log.info("argon started");

    const perf_log_enabled: bool = if (std.c.getenv("ARGON_PERF_LOG")) |v| std.mem.len(v) > 0 else false;

    {
        const card_fd_raw = linux.open("/proc/asound/cards", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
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

    {
        const dir_path: [*:0]const u8 = "/sys/class/gpio/gpio44/direction";
        const d_r = linux.open(dir_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(d_r)) < 0) {
            const exp_path: [*:0]const u8 = "/sys/class/gpio/export";
            const xr = linux.open(exp_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
            if (@as(isize, @bitCast(xr)) >= 0) {
                const xf: i32 = @intCast(xr);
                _ = linux.write(xf, "44", 2);
                _ = linux.close(xf);
            }
        } else {
            _ = linux.close(@as(i32, @intCast(d_r)));
        }
        const dw = linux.open(dir_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(dw)) >= 0) {
            const df: i32 = @intCast(dw);
            _ = linux.write(df, "out", 3);
            _ = linux.close(df);
        }
        const val_path: [*:0]const u8 = "/sys/class/gpio/gpio44/value";
        const vr = linux.open(val_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(vr)) >= 0) {
            const vf: i32 = @intCast(vr);
            _ = linux.write(vf, "1", 1);
            _ = linux.close(vf);
        }
    }

    var sfc = try z2d.Surface.init(
        .image_surface_argb,
        allocator,
        @intCast(device.config.screen_width),
        @intCast(device.config.screen_height),
    );
    defer sfc.deinit(allocator);

    const bg_pixels_buf = try allocator.alloc(z2d.pixel.ARGB, device.config.screen_width * device.config.screen_height);
    defer allocator.free(bg_pixels_buf);

    std.debug.assert(bg_pixels_buf.len == sfc.image_surface_argb.buf.len);

    const fd = linux.open(device.config.fb_device, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd);
    if (fd_i < 0) {
        log.err("fb open failed");
        return error.OpenFailed;
    }
    const fd_int: i32 = @intCast(fd_i);
    defer _ = linux.close(fd_int);

    var db_var_info: fb_mod.FbVarScreenInfo = undefined;
    const db_enabled: bool = fb_mod.setupDoubleBuffer(fd_int, &db_var_info);
    var db_page: u1 = 0;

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

    const line_height = render_frame.LIST_PITCH;

    var loaded_settings = boot.loadSettings(io, allocator);
    defer loaded_settings.deinit(allocator);
    const saved_theme = loaded_settings.saved_theme;
    const show_art = loaded_settings.show_art;
    const button_layout = loaded_settings.button_layout;
    var current_theme_name = loaded_settings.takeThemeName();
    const theme = saved_theme;

    const systems = boot.scanSystems(allocator, io, &sfc, fd_int) catch |e| return e;
    defer argon_mod.freeSystems(allocator, systems);

    var info_buf: [128]u8 = undefined;
    const info_msg = std.fmt.bufPrint(&info_buf, "found {d} systems at {s}", .{ systems.len, device.systems_path }) catch "found systems";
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

    const max_visible = (device.config.screen_height - 65 - footer.FOOTER_HEIGHT) / line_height;

    const FRAME_NS: i64 = 16_666_667;
    const ANIM_DURATION: f32 = 0.12;

    const osd_last_read: u8 = tmpfs.readVolume();

    const brt_osd_last_read: u8 = tmpfs.readBrightness();

    var ctx = input_dispatch.Ctx.init(.{
        .allocator = allocator,
        .io = io,
        .in_fd_int = in_fd_int,
        .systems = systems,
        .max_visible = max_visible,
        .theme = theme,
        .current_theme_name = current_theme_name,
        .saved_theme = saved_theme,
        .button_layout = button_layout,
        .show_art = show_art,
        .osd_last_read = osd_last_read,
        .brt_osd_last_read = brt_osd_last_read,
        .recents_path = device.recents_path,
        .screen = boot.initialScreen(),
    });
    defer ctx.deinit();

    var launch_runtime = launch_runtime_mod.LaunchRuntime.init(&ctx, bg_pixels_buf);

    ctx.refreshLatestAutosave();

    current_theme_name = null;
    defer if (ctx.current_theme_name) |name| ctx.allocator.free(name);

    ctx.recents_roms = recents.buildRecentsList(ctx.allocator, ctx.io, ctx.recents_path, ctx.systems) catch |err| recents_boot_blk: {
        var err_buf: [128]u8 = undefined;
        const err_msg = std.fmt.bufPrint(&err_buf, "recents boot resolve failed: {}", .{err}) catch @constCast("recents boot resolve failed");
        log.err(err_msg);
        break :recents_boot_blk ctx.allocator.dupe(browse.RomEntry, &.{}) catch &.{};
    };

    boot.reloadLatestBackground(&ctx, bg_pixels_buf);

    const charging_result = try charging_screen.run(ctx.allocator, ctx.io, &sfc, fd_int, ctx.in_fd_int, db_enabled, &db_page, &db_var_info, ctx.theme.background, ctx.theme.foreground, buf_size, &power_worker);
    if (charging_result == .poweroff_requested) {
        try waitForPoweroffWithError(&power_worker);
        poweroff_waited = true;
        return;
    }

    if (!art_worker.art_worker.start(allocator, io)) log.err("art worker start failed");

    defer art_worker.art_worker.stop();

    var resume_buffers = boot.ResumeBuffers{};
    const browse_state = boot.buildBrowseState(ctx.allocator, ctx.io, ctx.systems, &sfc, fd_int) catch |e| return e;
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

    var resume_plan = boot.prepareResume(ctx.allocator, ctx.io, ctx.systems, mode, consoles, flat_roms, &resume_buffers);
    defer if (resume_plan.console_roms_owned) browse.freeRomList(ctx.allocator, resume_plan.console_roms);

    var did_resume = false;
    var resume_identity: ?autosave.Identity = null;
    if (resume_plan.marker) |marker| {
        if (game_launch.launchGame(ctx.allocator, ctx.io, ctx.systems, ctx.in_fd_int, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, ctx.button_layout, &ctx.banner_msg, .{ .from_marker = marker })) |v| {
            did_resume = true;
            resume_identity = boot.canonicalResumeIdentity(ctx.allocator, ctx.io, ctx.systems, v, &resume_buffers.canonical_rom_buf);
        }
    }

    if (did_resume) switch (resume_plan.action) {
        .flat => |idx| {
            ctx.screen.rom_browse.selected = idx;
            ctx.screen.rom_browse.scroll = idx;
            ctx.current_pos = @floatFromInt(idx);
            ctx.target_pos = @floatFromInt(idx);
            ctx.animating = false;
        },
        .console => |match| {
            ctx.screen = boot.consoleResumeScreen(consoles, match.console_index, resume_plan.console_roms, match.rom_index);
            resume_plan.console_roms_owned = false;
        },
        .clear_marker, .free_then_clear_marker, .noop => {},
    };

    if (resume_identity) |identity| {
        launch_runtime.beginResume(identity, screen_mod.getMonotonicNs());
    }

    {
        if (std.c.getenv("ARGON_UPDATE_PENDING")) |pending| {
            if (std.mem.len(pending) > 0 and !update.acknowledgeBoot(io)) {
                log.err("update boot acknowledgement failed");
            }
        }
        const ms = @divTrunc(screen_mod.getMonotonicNs() - boot_start_ns, 1_000_000);
        const msg = std.fmt.bufPrint(&boot_log_buf, "boot: entering main loop +{d} ms", .{ms}) catch "boot: entering main loop";
        log.info(msg);
    }

    const PERF_WINDOW: u32 = 60;
    var perf_frame_count: u32 = 0;
    var perf_total_ns: u64 = 0;
    var perf_screen_kind: ?[]const u8 = null;

    var idle_warning_active = false;
    var idle_warning_started_ns: i64 = 0;
    var input_runtime = input_runtime_mod.InputRuntime.init(.{
        .ctx = &ctx,
        .bg_pixels_buf = bg_pixels_buf,
        .in_fd = in_fd_int,
        .launch = &launch_runtime,
        .art_worker = &art_worker.art_worker,
        .idle_last_activity_ns = screen_mod.getMonotonicNs(),
    });
    const fast = input_runtime.fastState();

    var art_refresh = scheduler.ArtRefreshState{};

    var last_ss_posted: bool = false;
    var last_ss_tag_buf: [128]u8 = undefined;
    var last_ss_tag_len: usize = 0;
    var last_ss_stem_buf: [256]u8 = undefined;
    var last_ss_stem_len: usize = 0;
    var last_ss_selected: usize = std.math.maxInt(usize);
    var last_ss_occ: u64 = std.math.maxInt(u64);
    var last_ss_epoch: u64 = std.math.maxInt(u64);

    var last_rendered_theme = ctx.theme;

    var frame_ss_tag: []const u8 = "";
    var frame_ss_stem: []const u8 = "";
    var next_request_id: u64 = 0;
    var current_art_identity: art_worker.ArtIdentity = .{};
    var current_ss_identity: art_worker.ScreenshotIdentity = .{};

    var art_settle_grace = false;

    while (true) {
        if (try pollPoweroffWithError(&power_worker)) {
            poweroff_waited = true;
            return;
        }

        const frame_start_ns = screen_mod.getMonotonicNs();

        if (fast.settle(frame_start_ns)) {
            switch (ctx.screen) {
                .rom_browse => |state| ctx.settleTo(state.selected),
                .save_browser => |state| ctx.settleTo(state.selected_slot),
                else => {},
            }
            art_settle_grace = true;
            art_refresh.last_roms_ptr = 0;
            art_refresh.last_selected = std.math.maxInt(usize);
            last_ss_posted = false;
            last_ss_selected = std.math.maxInt(usize);
            last_ss_occ = std.math.maxInt(u64);
            last_ss_epoch = std.math.maxInt(u64);
            input_runtime.markReleaseEdgePending();
        }
        art_worker.art_worker.setArtLoadingEnabled(!fast.active);

        if (runner.wasShutdownRequested()) {
            try ensureRunnerPoweroff(&power_worker);
            poweroff_waited = true;
            return;
        }

        const now_ns = screen_mod.getMonotonicNs();
        const transition_offsets = launch_runtime.transitionState().offsets(now_ns, render_mod.transitionLayout(&ctx));
        const transition_frame_complete = launch_runtime.transitionState().isComplete(now_ns);
        var returning_frame_complete = false;

        var zctx = z2d.Context.init(ctx.io, ctx.allocator, &sfc);
        defer zctx.deinit();
        zctx.translate(
            @as(f64, @floatFromInt(device.config.screen_width)),
            @as(f64, @floatFromInt(device.config.screen_height)),
        );
        zctx.rotate(std.math.pi);

        const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(sfc.image_surface_argb.buf));
        const screen_width = device.config.screen_width;

        if (ctx.theme.background != last_rendered_theme.background or
            ctx.theme.foreground != last_rendered_theme.foreground or
            ctx.theme.accent != last_rendered_theme.accent)
        {
            boot.reloadLatestBackground(&ctx, bg_pixels_buf);
            last_rendered_theme = ctx.theme;
        }

        switch (ctx.screen) {
            .console_list, .system_settings, .theme_browser, .button_layout => {},
            .rom_browse => |state| {
                if (state.roms.len > 0) {
                    const roms_ptr: usize = @intFromPtr(state.roms.ptr);
                    const cached = artWindowHasPixels(art_worker.art_worker.frontWindow(), state.roms, state.selected);
                    if (fast_scroll.shouldRequestArt(
                        fast.*,
                        cached,
                        roms_ptr,
                        state.selected,
                        art_refresh.last_roms_ptr,
                        art_refresh.last_selected,
                    )) {
                        art_refresh.last_roms_ptr = roms_ptr;
                        art_refresh.last_selected = state.selected;
                        next_request_id +%= 1;
                        var neighborhood_hash: u64 = 14695981039346656037;
                        const start: usize = if (state.selected >= 1) state.selected - 1 else 0;
                        const end: usize = @min(state.selected + 2, state.roms.len);
                        var hash_idx = start;
                        while (hash_idx < end) : (hash_idx += 1) {
                            neighborhood_hash = neighborhood_hash *% 1099511628211 ^ identityHash(&.{state.roms[hash_idx].file_path});
                            neighborhood_hash +%= hash_idx;
                        }
                        current_art_identity = .{ .request_id = next_request_id, .caller_id = roms_ptr, .selected = state.selected, .neighborhood_id = neighborhood_hash };
                        var req: art_worker.Request = .{
                            .art = .{
                                .selected = state.selected,
                                .entries = std.mem.zeroes([3]art_worker.ArtSlotReq),
                                .identity = current_art_identity,
                            },
                        };
                        var slot: usize = 0;
                        var idx = start;
                        while (idx < end and slot < 3) : (idx += 1) {
                            const fp = state.roms[idx].file_path;
                            const n = @min(fp.len, 511);
                            @memcpy(req.art.entries[slot].path[0..n], fp[0..n]);
                            req.art.entries[slot].path[n] = 0;
                            req.art.entries[slot].rom_index = idx;
                            req.art.entries[slot].valid = true;
                            slot += 1;
                        }
                        art_worker.art_worker.post(req);
                        art_refresh.pending = true;
                    }
                } else {
                    art_refresh.reset();
                }
            },
            .save_browser => |state| {
                var caller_system_tag: []const u8 = "";
                var caller_stem: []const u8 = "";
                switch (state.caller.screen) {
                    .rom_browse => {
                        if (state.caller.roms.len > 0 and state.caller.selected < state.caller.roms.len) {
                            const rom_entry = state.caller.roms[state.caller.selected];
                            caller_system_tag = rom_entry.system.tag;
                            caller_stem = screenshot.romStem(std.fs.path.basename(rom_entry.file_path));
                        }
                    },
                    else => {},
                }

                frame_ss_tag = caller_system_tag;
                frame_ss_stem = caller_stem;
                if (caller_system_tag.len > 0 and state.slots.len > 0 and state.selected_slot < state.slots.len) {
                    var occ: u64 = 0;
                    for (state.slots, 0..) |s, i| {
                        if (i < 64 and s.is_occupied) occ |= @as(u64, 1) << @intCast(i);
                    }
                    const tag_ok = last_ss_posted and
                        last_ss_tag_len == caller_system_tag.len and
                        std.mem.eql(u8, last_ss_tag_buf[0..last_ss_tag_len], caller_system_tag);
                    const stem_ok = last_ss_posted and
                        last_ss_stem_len == caller_stem.len and
                        std.mem.eql(u8, last_ss_stem_buf[0..last_ss_stem_len], caller_stem);
                    const epoch = screenshot.save_epoch;
                    const tuple_changed = !tag_ok or !stem_ok or
                        state.selected_slot != last_ss_selected or
                        occ != last_ss_occ or
                        epoch != last_ss_epoch;
                    if (tuple_changed) {
                        const tag_n = @min(caller_system_tag.len, 128);
                        const stem_n = @min(caller_stem.len, 256);
                        next_request_id +%= 1;
                        var neighborhood_hash: u64 = occ ^ (@as(u64, state.selected_slot) *% 1099511628211);
                        for (state.slots) |slot_entry| {
                            neighborhood_hash = neighborhood_hash *% 1099511628211 +% slot_entry.slot_number;
                            if (slot_entry.is_occupied) neighborhood_hash +%= 1;
                        }
                        current_ss_identity = .{
                            .request_id = next_request_id,
                            .caller_id = identityHash(&.{ caller_system_tag, caller_stem }),
                            .selected_slot = state.selected_slot,
                            .neighborhood_id = neighborhood_hash,
                            .save_generation = @truncate(epoch),
                        };
                        @memcpy(last_ss_tag_buf[0..tag_n], caller_system_tag[0..tag_n]);
                        last_ss_tag_len = tag_n;
                        @memcpy(last_ss_stem_buf[0..stem_n], caller_stem[0..stem_n]);
                        last_ss_stem_len = stem_n;
                        last_ss_selected = state.selected_slot;
                        last_ss_occ = occ;
                        last_ss_epoch = epoch;
                        last_ss_posted = !fast.active;
                        if (!fast.active) {
                            var req: art_worker.Request = .{
                                .screenshot = .{
                                    .caller_tag = std.mem.zeroes([128]u8),
                                    .tag_len = @intCast(tag_n),
                                    .caller_stem = std.mem.zeroes([256]u8),
                                    .stem_len = @intCast(stem_n),
                                    .selected_slot = state.selected_slot,
                                    .slots = std.mem.zeroes([3]art_worker.SsSlotReq),
                                    .save_generation = @truncate(epoch),
                                    .identity = current_ss_identity,
                                },
                            };
                            @memcpy(req.screenshot.caller_tag[0..tag_n], caller_system_tag[0..tag_n]);
                            @memcpy(req.screenshot.caller_stem[0..stem_n], caller_stem[0..stem_n]);
                            const start: usize = if (state.selected_slot >= 1) state.selected_slot - 1 else 0;
                            const end: usize = @min(state.selected_slot + 2, state.slots.len);
                            var slot: usize = 0;
                            var idx = start;
                            while (idx < end and slot < 3) : (idx += 1) {
                                req.screenshot.slots[slot] = .{
                                    .slot_index = idx,
                                    .slot_number = state.slots[idx].slot_number,
                                    .is_occupied = state.slots[idx].is_occupied,
                                    .valid = true,
                                };
                                slot += 1;
                            }
                            art_worker.art_worker.post(req);
                        }
                    }
                }
            },
        }

        if (ctx.screen != .rom_browse) {
            art_settle_grace = false;
            art_refresh.reset();
        }

        if (ctx.screen != .save_browser) {
            last_ss_posted = false;
            last_ss_selected = std.math.maxInt(usize);

            input_runtime.clearReleaseEdge();
        }

        const art_snap = art_worker.art_worker.frontWindow();
        const art_snapshot_identity = art_worker.art_worker.frontArtIdentity();
        if (art_refresh.pending and art_snapshot_identity.eql(current_art_identity)) {
            art_refresh.pending = false;
        }
        if (art_settle_grace and art_snapshot_identity.eql(current_art_identity)) {
            art_settle_grace = false;
        }

        const ss_snap = art_worker.art_worker.screenshotFrontWindow();

        const bg_argb: z2d.pixel.ARGB = .{
            .b = @truncate(ctx.theme.background),
            .g = @truncate(ctx.theme.background >> 8),
            .r = @truncate(ctx.theme.background >> 16),
            .a = @truncate(ctx.theme.background >> 24),
        };
        if (ctx.bg_pixels) |px| {
            @memcpy(sfc.image_surface_argb.buf, px);
        } else {
            @memset(sfc.image_surface_argb.buf, @bitCast(bg_argb));
        }

        render_mod.frame.* = .{
            .zctx = &zctx,
            .sfc = &sfc,
            .pixels = pixels,
            .screen_width = screen_width,
            .line_height = line_height,
            .art_snap = art_snap,
            .ss_snap = ss_snap,
            .art_snap_valid = art_worker.art_worker.frontWindow() == art_snap,
            .ss_snap_valid = art_worker.art_worker.screenshotFrontWindow() == ss_snap,
            .ss_caller_tag = frame_ss_tag,
            .ss_caller_stem = frame_ss_stem,
            .fast_mode = fast.active,
            .art_settle_grace = art_settle_grace,
            .art_identity = current_art_identity,
            .ss_identity = current_ss_identity,
            .art_snapshot_identity = art_snapshot_identity,
            .ss_snapshot_identity = art_worker.art_worker.frontScreenshotIdentity(),
            .transition = transition_offsets,
        };

        switch (ctx.screen) {
            .console_list => |*st| try render_mod.renderConsoleList(&ctx, st),
            .rom_browse => |*st| try render_mod.renderRomBrowse(&ctx, st),
            .system_settings => |*st| try render_mod.renderSystemSettings(&ctx, st),
            .button_layout => |*st| try render_mod.renderButtonLayout(&ctx, st),
            .theme_browser => |*st| try render_mod.renderThemeBrowser(&ctx, st),
            .save_browser => |*st| try render_mod.renderSaveBrowser(&ctx, st),
        }

        chrome.drawTints(&ctx, &sfc);

        switch (ctx.screen) {
            .console_list => |*st| try render_mod.renderConsoleListBreadcrumb(&ctx, st),
            .rom_browse => |*st| try render_mod.renderRomBrowseBreadcrumb(&ctx, st),
            .system_settings => |*st| try render_mod.renderSystemSettingsBreadcrumb(&ctx, st),
            .button_layout => |*st| try render_mod.renderButtonLayoutBreadcrumb(&ctx, st),
            .theme_browser => |*st| try render_mod.renderThemeBrowserBreadcrumb(&ctx, st),
            .save_browser => |*st| try render_mod.renderSaveBrowserBreadcrumb(&ctx, st),
        }

        try chrome.drawFooter(&zctx, pixels, screen_width, render_mod.screenKind(&ctx), ctx.theme, ctx.recents_roms.len > 0, ctx.button_layout, transition_offsets.footer_y);

        chrome.drawBanner(&ctx, pixels, screen_width);

        {
            const vol_now = tmpfs.readVolume();
            if (vol_now != ctx.osd_last_read) {
                ctx.osd_last_read = vol_now;
                osd.triggerOsd(.volume, vol_now, 0, 1_000_000_000, screen_mod.getMonotonicNs());
                ctx.frame_deadline = screen_mod.getMonotonicNs();
            }
        }

        {
            const brt_now = tmpfs.readBrightness();
            if (brt_now != ctx.brt_osd_last_read) {
                ctx.brt_osd_last_read = brt_now;
                osd.triggerOsd(.brightness, brt_now, 0, 1_000_000_000, screen_mod.getMonotonicNs());
                ctx.frame_deadline = screen_mod.getMonotonicNs();
            }
        }

        vol_brt.checkVolumePersist();
        vol_brt.checkBrightnessPersist();

        var headphone_plugged: bool = false;
        {
            headphone_plugged = tmpfs.readMute();
            runner.setInternalAudioMute(headphone_plugged);
        }

        vol_brt.setHeadphone(headphone_plugged);

        try chrome.drawBattery(&zctx, ctx.theme.foreground, headphone_plugged, transition_offsets.header_y);

        chrome.drawOsd(&ctx, &sfc);

        {
            const idle_now = screen_mod.getMonotonicNs();
            const idle_action = idle.checkIdleTimerState(input_runtime.idleLastActivityNs(), idle_warning_active, idle_warning_started_ns, idle_now);
            switch (idle_action) {
                .noop => {},
                .enter_warning => {
                    idle_warning_active = true;
                    idle_warning_started_ns = idle_now;

                    osd.triggerOsd(.warning, 10, 0, 10_000_000_000, idle_now);
                    ctx.frame_deadline = idle_now;
                },
                .cancel_warning => {
                    idle_warning_active = false;
                    idle_warning_started_ns = 0;
                    osd.startDismissal(idle_now);
                },
                .power_off => {
                    try daemon.requestPowerOff();
                    try waitForPoweroffWithError(&power_worker);
                    poweroff_waited = true;
                    return;
                },
            }
        }

        const raw_bytes = std.mem.sliceAsBytes(sfc.image_surface_argb.buf);
        const back: u1 = if (db_enabled) db_page ^ 1 else 0;
        const page_offset: u64 = @as(u64, back) * @as(u64, buf_size);
        if (!db_enabled) input_mod.waitForVsync(fd_int);
        const written = write_loop: while (true) {
            const w = linux.pwrite(fd_int, raw_bytes.ptr, buf_size, @intCast(page_offset));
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
        if (db_enabled) {
            fb_mod.panToPage(fd_int, &db_var_info, back);
            db_page = back;
        }

        const frame_end_ns = screen_mod.getMonotonicNs();
        if (launch_runtime.transitionState().phase == .leaving and transition_frame_complete) {
            art_refresh.reset();
            const outcome = try launch_runtime.executePending(screen_mod.getMonotonicNs());
            if (outcome == .poweroff_requested) {
                try ensureRunnerPoweroff(&power_worker);
                poweroff_waited = true;
                return;
            }
        } else if (launch_runtime.transitionState().phase == .returning and transition_frame_complete) {
            returning_frame_complete = true;
        }
        const frame_elapsed_ns = frame_end_ns -| frame_start_ns;
        const screen_kind: ?[]const u8 = switch (ctx.screen) {
            .rom_browse => "rom_browse",
            .save_browser => "save_browser",
            else => null,
        };
        if (screen_kind) |kind| {
            if (perf_screen_kind == null or !std.mem.eql(u8, perf_screen_kind.?, kind)) {
                perf_screen_kind = kind;
                perf_frame_count = 0;
                perf_total_ns = 0;
            }
            perf_total_ns += @intCast(frame_elapsed_ns);
            perf_frame_count += 1;
            if (perf_log_enabled and perf_frame_count == PERF_WINDOW) {
                const avg_us = perf_total_ns / PERF_WINDOW / 1000;
                var pb: [128]u8 = undefined;
                const pm = std.fmt.bufPrint(&pb, "launcher frame: screen={s} avg_us={d} samples={d}", .{ kind, avg_us, PERF_WINDOW }) catch "launcher frame: stats";
                log.info(pm);
                perf_frame_count = 0;
                perf_total_ns = 0;
            }
        } else {
            perf_screen_kind = null;
            perf_frame_count = 0;
            perf_total_ns = 0;
        }

        const marquee_is_active = ctx.marquee_start_ns != 0;

        const dar_active = input_runtime.repeatActive();
        const transition_active = launch_runtime.transitionState().phase != .idle;
        const base_poll_timeout_ms: i32 = if (ctx.animating or osd.osdShouldRender() or marquee_is_active or dar_active or fast.active or transition_active) blk: {
            var remaining_ms: i64 = std.math.maxInt(i64);
            if (ctx.animating or osd.osdShouldRender() or marquee_is_active) {
                remaining_ms = @min(remaining_ms, ctx.frame_deadline - screen_mod.getMonotonicNs());
            }
            if (dar_active) {
                const now = screen_mod.getMonotonicNs();
                remaining_ms = @min(remaining_ms, input_runtime.repeatDeadlineNs().? - now);
            }
            if (fast.active) {
                const now = screen_mod.getMonotonicNs();
                remaining_ms = @min(remaining_ms, fast.quiet_deadline_ns - now);
            }
            if (transition_active) {
                const now = screen_mod.getMonotonicNs();
                remaining_ms = @min(remaining_ms, launch_runtime.transitionState().deadlineNs() - now);
            }
            break :blk @intCast(@max(0, @divTrunc(remaining_ms, 1_000_000)));
        } else 2000;
        const poll_timeout_ms = scheduler.artRefreshPollTimeout(base_poll_timeout_ms, art_refresh.pending);
        var drain_result = input_runtime.drain(poll_timeout_ms);
        if (returning_frame_complete) {
            while (drain_result.status == .stopped_after_dispatch) {
                drain_result = input_runtime.drain(0);
            }
        }
        switch (drain_result.status) {
            .idle, .drained, .stopped_after_dispatch => {},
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
            launch_runtime.finishReturn();
            _ = input_runtime.syncKeyState();
        }

        _ = input_runtime.dispatchDueRepeats(screen_mod.getMonotonicNs());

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
}
