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
const theme_mod = @import("theme");
const daemon = @import("daemon");
const footer = @import("footer");
const blur = @import("blur");
const osd = @import("osd");
const update = @import("update");
const settings = @import("settings");
const atlas = @import("atlas");
const toml = @import("platform");
const screen_mod = @import("screen");
const tmpfs = @import("tmpfs");
const input_mod = @import("input");
const marquee = @import("marquee");
const dar = @import("dar");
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
const transition = @import("launcher_transition");
const pending_launch_mod = @import("pending_launch");
const input_map = @import("input_map");

const ScreenTag = @typeInfo(screen_mod.Screen).@"union".tag_type.?;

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

fn reloadBackground(ctx: *input_dispatch.Ctx, identity: autosave.Identity, bg_pixels_buf: []z2d.pixel.ARGB) void {
    ctx.bg_pixels = null;
    var path_buf: [512]u8 = undefined;
    const path = autosave.screenshotPath(&path_buf, ctx.autosave_state_path, identity) orelse return;
    if (screenshot.loadScreenshotBg(ctx.allocator, bg_pixels_buf, path, ctx.theme.background)) {
        ctx.bg_pixels = bg_pixels_buf;
    }
}

fn reloadLatestBackground(ctx: *input_dispatch.Ctx, bg_pixels_buf: []z2d.pixel.ARGB) void {
    const identity = ctx.latestAutosave() orelse {
        ctx.bg_pixels = null;
        return;
    };
    reloadBackground(ctx, identity, bg_pixels_buf);
}

fn canonicalResumeIdentity(
    allocator: std.mem.Allocator,
    io: std.Io,
    systems: []const argon_mod.System,
    marker: game_launch.ValidatedMarker,
    rom_path_buf: []u8,
) autosave.Identity {
    const system = for (systems) |*candidate| {
        if (std.ascii.eqlIgnoreCase(marker.tag, candidate.tag)) break candidate;
    } else return .{ .system_tag = marker.tag, .rom_path = marker.rom };
    const rom_path = game_launch.resolveRunnerRomPath(allocator, io, system, marker.rom, rom_path_buf) orelse marker.rom;
    return .{ .system_tag = system.tag, .rom_path = rom_path };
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

const LauncherDrainContext = struct {
    ctx: *input_dispatch.Ctx,
    bg_pixels_buf: []z2d.pixel.ARGB,
    in_fd: i32,
    ramp: *dar.RampState,
    fast: *fast_scroll.State,
    release_edge_pending: *bool,
    idle_last_activity_ns: *i64,
    pending_launch: ?*?pending_launch_mod.PendingLaunch = null,
    transition_state: ?*transition.State = null,
};

const EVIOCGKEY = linux.IOCTL.IOR('E', 0x18, [input_mod.EVIOCGKEY_BITMAP_BYTES]u8);

comptime {
    if (EVIOCGKEY != 0x80604518) @compileError("unexpected EVIOCGKEY request");
}

fn launcherDrainContext(context: ?*anyopaque) *LauncherDrainContext {
    return @ptrCast(@alignCast(context.?));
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

test "runner shutdown requests poweroff only while the worker is running" {
    try std.testing.expect(shouldRequestRunnerPoweroff(.running));
    try std.testing.expect(!shouldRequestRunnerPoweroff(.poweroff_started));
}

fn launcherPoll(context: ?*anyopaque, timeout_ms: i32) input_mod.LauncherPollResult {
    const drain_context = launcherDrainContext(context);
    const poll_result = input_mod.pollInput(drain_context.in_fd, timeout_ms);
    if (poll_result > 0) return .ready;
    if (poll_result == 0) return .not_ready;
    const err: linux.E = @enumFromInt(-poll_result);
    return if (err == linux.E.INTR) .interrupted else .failure;
}

fn launcherRead(context: ?*anyopaque, buffer: []u8) input_mod.LauncherReadResult {
    const drain_context = launcherDrainContext(context);
    const read_result = linux.read(drain_context.in_fd, buffer.ptr, buffer.len);
    const read_signed: isize = @bitCast(read_result);
    if (read_signed == 0) return .eof;
    if (read_signed > 0) return .{ .bytes = @intCast(read_signed) };
    const err: linux.E = @enumFromInt(-read_signed);
    if (err == linux.E.INTR) return .interrupted;
    if (err == linux.E.AGAIN) return .would_block;
    return .failure;
}

fn launcherOnKeyEvent(context: ?*anyopaque, event: input_mod.InputEvent) void {
    const drain_context = launcherDrainContext(context);
    drain_context.idle_last_activity_ns.* = screen_mod.getMonotonicNs();

    const is_up = event.code == device.config.KEY_UP;
    const is_down = event.code == device.config.KEY_DOWN;
    if (event.value == input_mod.EV_KEY_DOWN and (is_up or is_down)) {
        const new_dir: dar.NavDir = if (is_down) .down else .up;
        drain_context.ramp.held = new_dir;
        drain_context.ramp.hold_start_ns = screen_mod.getMonotonicNs();
        drain_context.ramp.steps_fired = 0;
    } else if (event.value == 0 and (is_up or is_down) and drain_context.ramp.held != null) {
        const released_dir: dar.NavDir = if (is_down) .down else .up;
        if (drain_context.ramp.held == released_dir) {
            drain_context.ramp.* = .{};
            drain_context.release_edge_pending.* = true;
        }
    } else if (event.value == 1 and !is_up and !is_down) {
        drain_context.ramp.* = .{};
    }
}

fn isFastScrollScreen(screen: screen_mod.Screen) bool {
    return switch (screen) {
        .rom_browse, .save_browser => true,
        else => false,
    };
}

fn resetLauncherTransientState(context: *LauncherDrainContext) void {
    context.ramp.* = .{};
    context.fast.reset();
    art_worker.art_worker.setArtLoadingEnabled(true);
    context.release_edge_pending.* = false;
}

fn restoreLauncherKeyState(context: *LauncherDrainContext, keys: input_mod.LauncherKeyState) void {
    resetLauncherTransientState(context);
    if (keys.key_up_held != keys.key_down_held) {
        context.ramp.held = if (keys.key_down_held) .down else .up;
        context.ramp.hold_start_ns = screen_mod.getMonotonicNs();
        context.ramp.steps_fired = 0;
    }
}

fn primeTransientState(ramp: *dar.RampState, fast: *fast_scroll.State, release_edge_pending: *bool) void {
    ramp.* = .{ .held = .up, .hold_start_ns = 1, .steps_fired = 4 };
    fast.enter(1, .up);
    release_edge_pending.* = true;
}

fn testLauncherContext(screen: screen_mod.Screen) input_dispatch.Ctx {
    return input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .show_art = true,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = screen,
    });
}

fn initialLauncherScreen() screen_mod.Screen {
    return .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } };
}

fn consoleResumeScreen(
    consoles: []const browse.ConsoleEntry,
    console_index: usize,
    roms: []browse.RomEntry,
    rom_index: usize,
) screen_mod.Screen {
    return .{ .rom_browse = .{
        .consoles = consoles,
        .console_selected = console_index,
        .console_scroll = 0,
        .roms = roms,
        .roms_owned = true,
        .selected = rom_index,
        .scroll = rom_index,
        .is_recents = false,
    } };
}

test "boot context can deinitialize its initial screen" {
    var ctx = testLauncherContext(initialLauncherScreen());
    ctx.deinit();
}

test "console resume screen retains recovered ROM ownership" {
    const screen = consoleResumeScreen(&.{}, 0, &.{}, 0);
    try std.testing.expect(screen == .rom_browse);
    try std.testing.expect(screen.rom_browse.roms_owned);
}

fn testLauncherSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

fn testLauncherRoms(system: *const argon_mod.System) [2]browse.RomEntry {
    return .{
        .{ .display_name = @constCast("First ROM"), .file_path = @constCast("/roms/first.gb"), .system = system, .is_bundle = false },
        .{ .display_name = @constCast("Second ROM"), .file_path = @constCast("/roms/second.gb"), .system = system, .is_bundle = false },
    };
}

fn testLauncherDrainContext(ctx: *input_dispatch.Ctx, ramp: *dar.RampState, fast: *fast_scroll.State, release_edge_pending: *bool, idle_last_activity_ns: *i64) LauncherDrainContext {
    return .{
        .ctx = ctx,
        .bg_pixels_buf = undefined,
        .in_fd = 0,
        .ramp = ramp,
        .fast = fast,
        .release_edge_pending = release_edge_pending,
        .idle_last_activity_ns = idle_last_activity_ns,
    };
}

fn assertTransientStateCleared(ramp: dar.RampState, fast: fast_scroll.State, release_edge_pending: bool) !void {
    try std.testing.expect(ramp.held == null);
    try std.testing.expectEqual(@as(u64, 0), ramp.steps_fired);
    try std.testing.expect(!fast.active);
    try std.testing.expect(!release_edge_pending);
}

test "navigation callback clears transient repeat state" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = testLauncherDrainContext(&ctx, &ramp, &fast, &release_edge_pending, &idle_last_activity_ns);

    primeTransientState(&ramp, &fast, &release_edge_pending);
    launcherOnDispatch(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_MENU, .value = input_mod.EV_KEY_DOWN });
    try assertTransientStateCleared(ramp, fast, release_edge_pending);
}

test "launch transition clears transient repeat state" {
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var context = testLauncherDrainContext(&ctx, &ramp, &fast, &release_edge_pending, &idle_last_activity_ns);

    primeTransientState(&ramp, &fast, &release_edge_pending);
    applyLauncherIntent(&context, .{ .launch = undefined }, std.meta.activeTag(ctx.screen), false);
    try assertTransientStateCleared(ramp, fast, release_edge_pending);
}

test "back callback clears transient repeat state" {
    var ctx = testLauncherContext(.{ .system_settings = .{
        .selected = 0,
        .scroll = 0,
        .caller = .{
            .screen = .console_list,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .current_pos = 0,
            .target_pos = 0,
            .animating = false,
        },
    } });
    defer ctx.deinit();
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = testLauncherDrainContext(&ctx, &ramp, &fast, &release_edge_pending, &idle_last_activity_ns);

    primeTransientState(&ramp, &fast, &release_edge_pending);
    launcherOnDispatch(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_B, .value = input_mod.EV_KEY_DOWN });
    try assertTransientStateCleared(ramp, fast, release_edge_pending);
}

test "SYN_DROPPED callback clears repeat, fast, and release-edge state" {
    var ctx = testLauncherContext(.{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } });
    defer ctx.deinit();
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = testLauncherDrainContext(&ctx, &ramp, &fast, &release_edge_pending, &idle_last_activity_ns);

    primeTransientState(&ramp, &fast, &release_edge_pending);
    _ = launcherOnInputLost(&context, .{});
    try assertTransientStateCleared(ramp, fast, release_edge_pending);
}

test "resynchronization clears transient state and restores exactly one direction" {
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = LauncherDrainContext{
        .ctx = undefined,
        .bg_pixels_buf = undefined,
        .in_fd = 0,
        .ramp = &ramp,
        .fast = &fast,
        .release_edge_pending = &release_edge_pending,
        .idle_last_activity_ns = &idle_last_activity_ns,
    };

    primeTransientState(&ramp, &fast, &release_edge_pending);
    restoreLauncherKeyState(&context, .{ .menu_held = false, .key_up_held = false, .key_down_held = true });
    try std.testing.expectEqual(dar.NavDir.down, ramp.held.?);
    try std.testing.expectEqual(@as(u64, 0), ramp.steps_fired);
    try std.testing.expect(!fast.active);
    try std.testing.expect(!release_edge_pending);

    restoreLauncherKeyState(&context, .{ .menu_held = false, .key_up_held = true, .key_down_held = true });
    try std.testing.expect(ramp.held == null);
    try std.testing.expect(!fast.active);
    try std.testing.expect(!release_edge_pending);
}

test "launcher key tracking gives the newest direction ownership" {
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = LauncherDrainContext{
        .ctx = undefined,
        .bg_pixels_buf = undefined,
        .in_fd = 0,
        .ramp = &ramp,
        .fast = &fast,
        .release_edge_pending = &release_edge_pending,
        .idle_last_activity_ns = &idle_last_activity_ns,
    };

    launcherOnKeyEvent(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });
    launcherOnKeyEvent(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = input_mod.EV_KEY_DOWN });
    launcherOnKeyEvent(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = 0 });

    try std.testing.expectEqual(dar.NavDir.down, ramp.held.?);

    launcherOnKeyEvent(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = 0 });
    try std.testing.expect(ramp.held == null);
}

test "launcher directional press restarts fixed repeat timing" {
    var ramp: dar.RampState = .{ .held = .up, .hold_start_ns = 1, .steps_fired = 3 };
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = LauncherDrainContext{
        .ctx = undefined,
        .bg_pixels_buf = undefined,
        .in_fd = 0,
        .ramp = &ramp,
        .fast = &fast,
        .release_edge_pending = &release_edge_pending,
        .idle_last_activity_ns = &idle_last_activity_ns,
    };

    launcherOnKeyEvent(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(u64, 0), ramp.steps_fired);
    try std.testing.expect(ramp.hold_start_ns > 1);
    try std.testing.expectEqual(
        ramp.hold_start_ns + dar.INITIAL_DELAY_NS,
        dar.nextStepDeadlineNs(ramp.hold_start_ns, 0),
    );
}

test "kernel repeat events do not take ownership of launcher repeats" {
    var ramp: dar.RampState = .{ .held = .up, .hold_start_ns = 1, .steps_fired = 2 };
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = LauncherDrainContext{
        .ctx = undefined,
        .bg_pixels_buf = undefined,
        .in_fd = 0,
        .ramp = &ramp,
        .fast = &fast,
        .release_edge_pending = &release_edge_pending,
        .idle_last_activity_ns = &idle_last_activity_ns,
    };

    launcherOnKeyEvent(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = 2 });

    try std.testing.expectEqual(dar.NavDir.up, ramp.held.?);
    try std.testing.expectEqual(@as(i64, 1), ramp.hold_start_ns);
    try std.testing.expectEqual(@as(u64, 2), ramp.steps_fired);
}

test "fast mode applies only to coverflow screens" {
    try std.testing.expect(isFastScrollScreen(.{ .rom_browse = undefined }));
    try std.testing.expect(isFastScrollScreen(.{ .save_browser = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .console_list = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .system_settings = undefined }));
    try std.testing.expect(!isFastScrollScreen(.{ .theme_browser = undefined }));
}

test "ROM navigation snaps active lerp and starts idle lerp" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(.{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } });
    defer ctx.deinit();
    ctx.current_pos = 1.0;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.animating = true;
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = testLauncherDrainContext(&ctx, &ramp, &fast, &release_edge_pending, &idle_last_activity_ns);

    launcherOnDispatch(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try std.testing.expect(!ctx.animating);
    try std.testing.expect(fast.active);

    ctx.animating = false;
    fast.reset();
    launcherOnDispatch(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try std.testing.expect(ctx.animating);
    try std.testing.expect(!fast.active);
}

test "save navigation snaps active lerp and starts idle lerp" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var slots = [_]screen_mod.SlotEntry{
        .{ .slot_number = 1, .is_occupied = true },
        .{ .slot_number = 2, .is_occupied = false },
    };
    var ctx = testLauncherContext(.{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .current_pos = 0,
            .target_pos = 0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = &slots,
    } });
    defer ctx.deinit();
    ctx.current_pos = 1.0;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.animating = true;
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = testLauncherDrainContext(&ctx, &ramp, &fast, &release_edge_pending, &idle_last_activity_ns);

    launcherOnDispatch(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_UP, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 0), ctx.screen.save_browser.selected_slot);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try std.testing.expect(!ctx.animating);
    try std.testing.expect(fast.active);
    try std.testing.expectEqual(fast_scroll.Direction.up, fast.direction.?);

    ctx.animating = false;
    fast.reset();
    launcherOnDispatch(&context, .{ .type = input_mod.EV_KEY, .code = device.config.KEY_DOWN, .value = input_mod.EV_KEY_DOWN });

    try std.testing.expectEqual(@as(usize, 1), ctx.screen.save_browser.selected_slot);
    try std.testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try std.testing.expect(ctx.animating);
    try std.testing.expect(!fast.active);
}

test "quiet settling is exact, one-shot, and reset clears lifecycle state" {
    var fast = fast_scroll.State{};
    fast.enter(1_000, .down);

    try std.testing.expect(!fast.settle(200_000_999));
    try std.testing.expect(fast.settle(200_001_000));
    try std.testing.expect(!fast.settle(200_002_000));

    var ramp: dar.RampState = .{ .held = .down, .hold_start_ns = 1, .steps_fired = 3 };
    var release_edge_pending = true;
    var context = LauncherDrainContext{
        .ctx = undefined,
        .bg_pixels_buf = undefined,
        .in_fd = 0,
        .ramp = &ramp,
        .fast = &fast,
        .release_edge_pending = &release_edge_pending,
        .idle_last_activity_ns = undefined,
    };
    resetLauncherTransientState(&context);

    try std.testing.expect(ramp.held == null);
    try std.testing.expectEqual(@as(u64, 0), ramp.steps_fired);
    try std.testing.expect(!fast.active);
    try std.testing.expect(!release_edge_pending);
}

test "rapid navigation preserves fast mode while normal transitions reset it" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(.{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } });
    defer ctx.deinit();
    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var release_edge_pending = false;
    var idle_last_activity_ns: i64 = 0;
    var context = testLauncherDrainContext(&ctx, &ramp, &fast, &release_edge_pending, &idle_last_activity_ns);

    fast.enter(1_000, .down);
    applyLauncherIntent(&context, .{ .navigate = ctx.screen }, .rom_browse, true);
    try std.testing.expect(fast.active);

    applyLauncherIntent(&context, .{ .navigate = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } } }, .rom_browse, false);
    try std.testing.expect(!fast.active);
    try std.testing.expect(ramp.held == null);
}

fn launcherOnBrightness(context: ?*anyopaque, delta: i32) void {
    _ = context;
    vol_brt.adjustBrightness(delta);
}

fn launcherOnVolume(context: ?*anyopaque, delta: i32) void {
    _ = context;
    vol_brt.adjustVolume(delta);
}

fn launcherOnDispatch(context: ?*anyopaque, event: input_mod.InputEvent) void {
    const drain_context = launcherDrainContext(context);
    if (drain_context.transition_state) |state| {
        if (state.phase != .idle) return;
    }
    if (drain_context.pending_launch) |pending| {
        if (pending.* != null) return;
    }
    const screen_before = std.meta.activeTag(drain_context.ctx.screen);
    const is_directional = event.code == device.config.KEY_UP or event.code == device.config.KEY_DOWN;
    const rapid_navigation = event.value == input_mod.EV_KEY_DOWN and is_directional and
        isFastScrollScreen(drain_context.ctx.screen) and
        (drain_context.fast.active or drain_context.ctx.animating);
    if (rapid_navigation) {
        const direction: fast_scroll.Direction = if (event.code == device.config.KEY_DOWN) .down else .up;
        art_worker.art_worker.setArtLoadingEnabled(false);
        drain_context.fast.enter(screen_mod.getMonotonicNs(), direction);
    }
    drain_context.ctx.banner_msg = null;
    const intent = input_dispatch.dispatch(drain_context.ctx, event);
    applyLauncherIntent(drain_context, intent, screen_before, rapid_navigation);
    if (intent) |i| {
        if (i == .launch) {
            drain_context.idle_last_activity_ns.* = screen_mod.getMonotonicNs();
        }
    }
}

fn applyLauncherIntent(context: *LauncherDrainContext, intent: ?input_dispatch.Intent, screen_before: ScreenTag, rapid_navigation: bool) void {
    if (intent) |i| {
        if (i == .launch) {
            const pending_slot = context.pending_launch orelse {
                context.ctx.banner_msg = "Unable to prepare game launch";
                resetLauncherTransientState(context);
                return;
            };
            const transition_state = context.transition_state orelse {
                context.ctx.banner_msg = "Unable to prepare game launch";
                resetLauncherTransientState(context);
                return;
            };
            const pending = pending_launch_mod.PendingLaunch.fromRequest(
                context.ctx.allocator,
                context.ctx.io,
                context.ctx.systems,
                i.launch,
            ) orelse {
                pending_slot.* = null;
                transition_state.finish();
                context.ctx.banner_msg = "Unable to prepare game launch";
                resetLauncherTransientState(context);
                return;
            };
            if (pending.return_to_caller) context.ctx.popScreen();
            pending_slot.* = pending;
            context.ctx.beginLaunch();
            reloadBackground(context.ctx, pending.identity(), context.bg_pixels_buf);
            resetLauncherTransientState(context);
            transition_state.begin(.leaving, screen_mod.getMonotonicNs());
        } else {
            input_dispatch.applyIntent(context.ctx, intent);
        }
    }
    if (!rapid_navigation and ((intent != null and (intent.? == .navigate or intent.? == .launch)) or
        std.meta.activeTag(context.ctx.screen) != screen_before))
    {
        resetLauncherTransientState(context);
    }
}

fn syncLauncherKeyState(drain_context: *LauncherDrainContext) input_mod.LauncherEventState {
    var bitmap: [input_mod.EVIOCGKEY_BITMAP_BYTES]u8 = undefined;
    var attempts: usize = 0;
    while (attempts < 3) : (attempts += 1) {
        const ioctl_result = linux.ioctl(drain_context.in_fd, EVIOCGKEY, @intFromPtr(&bitmap));
        const ioctl_signed: isize = @bitCast(ioctl_result);
        if (ioctl_signed >= 0) {
            const keys = input_mod.stateFromKeyBitmap(
                bitmap,
                device.config.KEY_MENU,
                device.config.KEY_UP,
                device.config.KEY_DOWN,
            );
            restoreLauncherKeyState(drain_context, keys);
            return .{ .menu_held = keys.menu_held };
        }
        const err: linux.E = @enumFromInt(-ioctl_signed);
        if (err != linux.E.INTR) break;
    }
    resetLauncherTransientState(drain_context);
    drain_context.release_edge_pending.* = false;
    return .{};
}

fn launcherOnInputLost(context: ?*anyopaque, state: input_mod.LauncherEventState) input_mod.LauncherEventState {
    const drain_context = launcherDrainContext(context);
    resetLauncherTransientState(drain_context);
    drain_context.release_edge_pending.* = false;
    _ = state;
    return .{};
}

fn launcherOnInputResync(context: ?*anyopaque) input_mod.LauncherEventState {
    return syncLauncherKeyState(launcherDrainContext(context));
}

fn showFatalError(sfc: *z2d.Surface, io: std.Io, alloc: std.mem.Allocator, fd_int: i32, msg: []const u8) void {
    _ = io;
    _ = alloc;

    const err_bg: z2d.pixel.ARGB = .{ .b = 0x1a, .g = 0x1a, .r = 0x2e, .a = 0xff };
    @memset(sfc.image_surface_argb.buf, @bitCast(err_bg));

    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(sfc.image_surface_argb.buf));
    const screen_width = device.config.screen_width;
    const atl = atlas.getAtlas(.regular, render_mod.FONT_SIZE);
    atlas.drawText(atl, pixels, screen_width, "FATAL ERROR:", 20.0, @floatCast(20.0 + render_mod.FONT_ASCENT_OFFSET), 0xFF0000FF);
    atlas.drawText(atl, pixels, screen_width, msg, 20.0, @floatCast(44.0 + render_mod.FONT_ASCENT_OFFSET), 0xFFFFFFFF);
    const raw_bytes = std.mem.sliceAsBytes(sfc.image_surface_argb.buf);
    _ = linux.pwrite(fd_int, raw_bytes.ptr, buf_size, 0);
    const sleep_ts: linux.timespec = .{ .sec = 3, .nsec = 0 };
    _ = linux.clock_nanosleep(.MONOTONIC, .{ .ABSTIME = false }, &sleep_ts, null);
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

    var saved_theme: toml.ThemeResult = .{};
    var current_theme_name: ?[]const u8 = null;
    var show_art: bool = true;
    var button_layout = input_map.ButtonLayout.nintendo;

    {
        const settings_path = device.data_path ++ "/settings.toml";
        const settings_content = settings.readFileAlloc(io, allocator, settings_path);
        if (settings_content) |content| {
            defer allocator.free(content);
            if (content.len > 0) {
                const theme_name = toml.parseSettings(content);
                if (theme_name) |name| {
                    current_theme_name = allocator.dupe(u8, name) catch @panic("OOM");

                    const themes_path = device.system_path ++ "/themes.toml";
                    var themes_buf: [4096]u8 = undefined;
                    const themes_file = std.Io.Dir.openFileAbsolute(io, themes_path, .{}) catch null;
                    if (themes_file) |tf| {
                        defer tf.close(io);
                        const tn = tf.readPositionalAll(io, &themes_buf, 0) catch 0;
                        if (tn > 0) {
                            const themes = toml.parseThemesArray(allocator, themes_buf[0..tn]) catch null;
                            if (themes) |ts| {
                                defer toml.freeThemes(allocator, ts);

                                const m = theme_mod.resolveByName(name, ts);
                                saved_theme = m.theme;
                            }
                        }
                    }
                }
                const show_art_val = toml.parseBoolSetting(content, "show_art");
                show_art = show_art_val orelse true;
                button_layout = input_map.parseSetting(content);
            }
        }
    }
    const theme = saved_theme;

    defer if (current_theme_name) |name| allocator.free(name);

    const systems = argon_mod.scanSystems(allocator, io, device.systems_path) catch |e| {
        log.err("scanSystems failed");
        showFatalError(&sfc, io, allocator, fd_int, "scanSystems failed");
        return e;
    };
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
        .screen = initialLauncherScreen(),
    });
    defer ctx.deinit();

    var transition_state = transition.State{};
    var pending_launch: ?pending_launch_mod.PendingLaunch = null;

    ctx.refreshLatestAutosave();

    current_theme_name = null;
    defer if (ctx.current_theme_name) |name| ctx.allocator.free(name);

    ctx.recents_roms = recents.buildRecentsList(ctx.allocator, ctx.io, ctx.recents_path, ctx.systems) catch |err| recents_boot_blk: {
        var err_buf: [128]u8 = undefined;
        const err_msg = std.fmt.bufPrint(&err_buf, "recents boot resolve failed: {}", .{err}) catch @constCast("recents boot resolve failed");
        log.err(err_msg);
        break :recents_boot_blk ctx.allocator.dupe(browse.RomEntry, &.{}) catch &.{};
    };

    reloadLatestBackground(&ctx, bg_pixels_buf);

    const charging_result = try charging_screen.run(ctx.allocator, ctx.io, &sfc, fd_int, ctx.in_fd_int, db_enabled, &db_page, &db_var_info, ctx.theme.background, ctx.theme.foreground, buf_size, &power_worker);
    if (charging_result == .poweroff_requested) {
        try waitForPoweroffWithError(&power_worker);
        poweroff_waited = true;
        return;
    }

    if (!art_worker.art_worker.start(allocator, io)) log.err("art worker start failed");

    defer art_worker.art_worker.stop();

    var resume_tag_buf: [256]u8 = undefined;
    var resume_tag_len: usize = 0;
    var resume_rom_buf: [512]u8 = undefined;
    var resume_rom_len: usize = 0;
    var resume_canonical_rom_buf: [std.fs.max_path_bytes + 1]u8 = undefined;

    const mode = browse.detectMode(ctx.allocator, ctx.io, device.roms_path, ctx.systems);

    if (mode == .console_folder) {
        log.info("browse mode: console_folder");
    } else {
        log.info("browse mode: flat_list");
    }

    var consoles: []browse.ConsoleEntry = &.{};
    var flat_roms: []browse.RomEntry = &.{};

    if (mode == .console_folder) {
        consoles = browse.buildConsoleList(ctx.allocator, ctx.io, device.roms_path, ctx.systems) catch |e| {
            log.err("buildConsoleList failed");
            showFatalError(&sfc, ctx.io, ctx.allocator, fd_int, "buildConsoleList failed");
            return e;
        };
        ctx.screen = screen_mod.Screen{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } };
        log.info("console list built");
    } else {
        flat_roms = browse.buildRomList(ctx.allocator, ctx.io, device.roms_path, ctx.systems, null) catch |e| {
            log.err("buildRomList failed");
            showFatalError(&sfc, ctx.io, ctx.allocator, fd_int, "buildRomList failed");
            return e;
        };
        ctx.screen = screen_mod.Screen{
            .rom_browse = .{
                .consoles = &.{},
                .console_selected = 0,
                .console_scroll = 0,
                .roms = flat_roms,
                .selected = 0,
                .scroll = 0,
                .is_recents = false,
            },
        };
    }
    defer if (mode == .console_folder) browse.freeConsoleList(ctx.allocator, consoles);
    defer if (mode == .flat_list) browse.freeRomList(ctx.allocator, flat_roms);

    var rc_roms: []browse.RomEntry = &.{};
    var rc_roms_owned = false;
    defer if (rc_roms_owned) browse.freeRomList(ctx.allocator, rc_roms);

    var resume_action: browse.RestoreAction = .noop;
    var resume_marker: ?game_launch.ValidatedMarker = null;
    if (game_launch.readValidatedMarker(ctx.systems, &resume_tag_buf, &resume_rom_buf)) |marker| {
        resume_tag_len = marker.tag.len;
        resume_rom_len = marker.rom.len;
        if (mode == .console_folder) {
            if (browse.findConsoleIndexByTag(consoles, marker.tag)) |console_index| {
                if (browse.buildRomList(ctx.allocator, ctx.io, consoles[console_index].rom_path, ctx.systems, consoles[console_index].system)) |built_roms| {
                    rc_roms = built_roms;
                    rc_roms_owned = true;
                } else |_| {
                    game_launch.clearLastGame();
                }
            }
        }
        resume_action = browse.preflightResume(.{
            .mode = mode,
            .consoles = consoles,
            .flat_roms = flat_roms,
            .resume_tag = marker.tag,
            .resume_rom = marker.rom,
            .console_roms = if (mode == .console_folder) rc_roms else null,
        }, .{ .tag = marker.tag, .rom = marker.rom });
        switch (resume_action) {
            .flat, .console => resume_marker = marker,
            .clear_marker, .free_then_clear_marker => game_launch.clearLastGame(),
            .noop => {},
        }
    }

    var did_resume = false;
    var resume_identity: ?autosave.Identity = null;
    if (resume_marker) |marker| {
        if (game_launch.launchGame(ctx.allocator, ctx.io, ctx.systems, ctx.in_fd_int, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, ctx.button_layout, &ctx.banner_msg, .{ .from_marker = marker })) |v| {
            did_resume = true;
            resume_tag_len = v.tag.len;
            resume_rom_len = v.rom.len;
            resume_identity = canonicalResumeIdentity(ctx.allocator, ctx.io, ctx.systems, v, &resume_canonical_rom_buf);
        }
    }

    if (did_resume) switch (resume_action) {
        .flat => |idx| {
            ctx.screen.rom_browse.selected = idx;
            ctx.screen.rom_browse.scroll = idx;
            ctx.current_pos = @floatFromInt(idx);
            ctx.target_pos = @floatFromInt(idx);
            ctx.animating = false;
        },
        .console => |match| {
            ctx.screen = consoleResumeScreen(consoles, match.console_index, rc_roms, match.rom_index);
            rc_roms_owned = false;
        },
        .clear_marker, .free_then_clear_marker, .noop => {},
    };

    if (resume_identity) |identity| {
        ctx.finishLaunch();
        reloadBackground(&ctx, identity, bg_pixels_buf);
        if (!runner.wasShutdownRequested()) {
            transition_state.begin(.returning, screen_mod.getMonotonicNs());
        }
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

    var idle_last_activity_ns: i64 = 0;
    var idle_warning_active = false;
    var idle_warning_started_ns: i64 = 0;
    idle_last_activity_ns = screen_mod.getMonotonicNs();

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

    var launcher_event_state: input_mod.LauncherEventState = .{};

    var ramp: dar.RampState = .{};
    var fast = fast_scroll.State{};
    var art_settle_grace = false;
    var release_edge_pending = false;

    var launcher_drain_context = LauncherDrainContext{
        .ctx = &ctx,
        .bg_pixels_buf = bg_pixels_buf,
        .in_fd = ctx.in_fd_int,
        .ramp = &ramp,
        .fast = &fast,
        .release_edge_pending = &release_edge_pending,
        .idle_last_activity_ns = &idle_last_activity_ns,
        .pending_launch = &pending_launch,
        .transition_state = &transition_state,
    };
    const launcher_drain_ops = input_mod.LauncherDrainOps{
        .context = &launcher_drain_context,
        .poll = launcherPoll,
        .read = launcherRead,
        .on_key_event = launcherOnKeyEvent,
        .on_brightness = launcherOnBrightness,
        .on_volume = launcherOnVolume,
        .on_input_lost = launcherOnInputLost,
        .on_input_resync = launcherOnInputResync,
        .on_dispatch = launcherOnDispatch,
    };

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
            release_edge_pending = true;
        }
        art_worker.art_worker.setArtLoadingEnabled(!fast.active);

        if (runner.wasShutdownRequested()) {
            try ensureRunnerPoweroff(&power_worker);
            poweroff_waited = true;
            return;
        }

        const now_ns = screen_mod.getMonotonicNs();
        const transition_offsets = transition_state.offsets(now_ns, render_mod.transitionLayout(&ctx));
        const transition_frame_complete = transition_state.isComplete(now_ns);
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
            reloadLatestBackground(&ctx, bg_pixels_buf);
            last_rendered_theme = ctx.theme;
        }

        const art_frame = art_worker.art_worker.beginArtFrame();
        var art_frame_held = true;
        defer {
            if (art_frame_held) art_worker.art_worker.endArtFrame();
        }

        switch (ctx.screen) {
            .console_list, .system_settings, .theme_browser, .button_layout => {},
            .rom_browse => |state| {
                if (state.roms.len > 0) {
                    const roms_ptr: usize = @intFromPtr(state.roms.ptr);
                    const cached = artWindowHasPixels(art_frame.cache, state.roms, state.selected);
                    if (fast_scroll.shouldRequestArt(
                        fast,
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

            release_edge_pending = false;
        }

        if (art_refresh.pending and art_frame.identity.eql(current_art_identity)) {
            art_refresh.pending = false;
        }
        if (art_settle_grace and art_frame.identity.eql(current_art_identity)) {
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
            .art_snap = art_frame.cache,
            .ss_snap = ss_snap,
            .art_snap_valid = true,
            .ss_snap_valid = art_worker.art_worker.screenshotFrontWindow() == ss_snap,
            .ss_caller_tag = frame_ss_tag,
            .ss_caller_stem = frame_ss_stem,
            .fast_mode = fast.active,
            .art_settle_grace = art_settle_grace,
            .art_identity = current_art_identity,
            .ss_identity = current_ss_identity,
            .art_snapshot_identity = art_frame.identity,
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
        art_worker.art_worker.endArtFrame();
        art_frame_held = false;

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
            const idle_action = idle.checkIdleTimerState(idle_last_activity_ns, idle_warning_active, idle_warning_started_ns, idle_now);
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
        if (transition_state.phase == .leaving and transition_frame_complete) {
            const pending = pending_launch orelse return error.MissingPendingLaunch;
            pending_launch = null;
            var manual_path_buf: [512]u8 = undefined;

            switch (pending.source) {
                .explicit => {
                    _ = game_launch.launchGame(ctx.allocator, ctx.io, ctx.systems, ctx.in_fd_int, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, ctx.button_layout, &ctx.banner_msg, .{ .explicit = .{
                        .system = pending.system,
                        .rom_path = pending.romPath(),
                        .autoload = pending.autoload,
                        .manual_load_path = pending.manualLoadPath(&manual_path_buf),
                        .capture_restore = pending.capture_restore,
                    } });
                },
                .autosave => {
                    _ = game_launch.launchGame(ctx.allocator, ctx.io, ctx.systems, ctx.in_fd_int, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, ctx.button_layout, &ctx.banner_msg, .{ .from_autosave = pending.identity() });
                },
            }

            if (runner.wasShutdownRequested()) {
                transition_state.finish();
                try ensureRunnerPoweroff(&power_worker);
                poweroff_waited = true;
                return;
            }

            ctx.finishLaunch();
            art_refresh.reset();
            reloadBackground(&ctx, pending.identity(), bg_pixels_buf);
            transition_state.begin(.returning, screen_mod.getMonotonicNs());
        } else if (transition_state.phase == .returning and transition_frame_complete) {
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

        const dar_active = ramp.held != null;
        const transition_active = transition_state.phase != .idle;
        const base_poll_timeout_ms: i32 = if (ctx.animating or osd.osdShouldRender() or marquee_is_active or dar_active or fast.active or transition_active) blk: {
            var remaining_ms: i64 = std.math.maxInt(i64);
            if (ctx.animating or osd.osdShouldRender() or marquee_is_active) {
                remaining_ms = @min(remaining_ms, ctx.frame_deadline - screen_mod.getMonotonicNs());
            }
            if (dar_active) {
                const now = screen_mod.getMonotonicNs();
                remaining_ms = @min(remaining_ms, dar.nextStepDeadlineNs(ramp.hold_start_ns, ramp.steps_fired) - now);
            }
            if (fast.active) {
                const now = screen_mod.getMonotonicNs();
                remaining_ms = @min(remaining_ms, fast.quiet_deadline_ns - now);
            }
            if (transition_active) {
                const now = screen_mod.getMonotonicNs();
                remaining_ms = @min(remaining_ms, transition_state.deadlineNs() - now);
            }
            break :blk @intCast(@max(0, @divTrunc(remaining_ms, 1_000_000)));
        } else 2000;
        const poll_timeout_ms = scheduler.artRefreshPollTimeout(base_poll_timeout_ms, art_refresh.pending);
        var drain_result = input_mod.drainLauncherEvents(&launcher_drain_ops, launcher_event_state, poll_timeout_ms);
        launcher_event_state = drain_result.state;
        if (returning_frame_complete) {
            while (drain_result.status == .stopped_after_dispatch) {
                drain_result = input_mod.drainLauncherEvents(&launcher_drain_ops, launcher_event_state, 0);
                launcher_event_state = drain_result.state;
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
            transition_state.finish();
            launcher_event_state = syncLauncherKeyState(&launcher_drain_context);
        }

        _ = scheduler.dispatchDueRepeats(
            &ctx,
            &ramp,
            &fast,
            &idle_last_activity_ns,
            screen_mod.getMonotonicNs(),
            &launcher_drain_context,
            launcherOnDispatch,
        );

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
