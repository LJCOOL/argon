//! Owns pending game launches and launcher transition policy.

const std = @import("std");
const z2d = @import("z2d");
const argon_mod = @import("argon");
const browse = @import("browse");
const autosave = @import("autosave");
const boot = @import("boot");
const game_launch = @import("game_launch");
const input_dispatch = @import("input_dispatch");
const pending_launch = @import("pending_launch");
const runner = @import("runner");
const screen_mod = @import("screen");
const transition = @import("launcher_transition");

/// Carries one materialized explicit or autosave launch request.
pub const LaunchRequest = @TypeOf(@as(input_dispatch.Intent, undefined).launch);

/// Reports whether execution should return or hand control to poweroff policy.
pub const LaunchOutcome = enum {
    returning,
    poweroff_requested,
};

/// Owns one pending launch and its leaving or returning transition.
pub const LaunchRuntime = struct {
    /// Borrows launcher state for transition and banner updates.
    ctx: *input_dispatch.Ctx,
    /// Borrows launcher-owned pixels for background restoration.
    bg_pixels_buf: []z2d.pixel.ARGB,
    /// Owns the materialized launch until execution begins.
    pending: ?pending_launch.PendingLaunch = null,
    /// Stores the active leaving or returning transition.
    transition_state: transition.State = .{},

    /// Borrows launcher state and storage used to restore launch backgrounds.
    pub fn init(ctx: *input_dispatch.Ctx, bg_pixels_buf: []z2d.pixel.ARGB) LaunchRuntime {
        return .{ .ctx = ctx, .bg_pixels_buf = bg_pixels_buf };
    }

    /// Reports whether a pending launch or transition currently blocks input.
    pub fn isBusy(self: *const LaunchRuntime) bool {
        return self.pending != null or self.transition_state.phase != .idle;
    }

    /// Returns the transition state borrowed by frame rendering and input routing.
    pub fn transitionState(self: *const LaunchRuntime) *const transition.State {
        return &self.transition_state;
    }

    /// Returns the pending launch borrowed until execution begins.
    pub fn pendingLaunch(self: *const LaunchRuntime) ?*const pending_launch.PendingLaunch {
        if (self.pending) |*pending| return pending;
        return null;
    }

    /// Materializes a launch and starts the leaving transition.
    pub fn accept(self: *LaunchRuntime, request: LaunchRequest, now_ns: i64) void {
        _ = now_ns;
        const pending = pending_launch.PendingLaunch.fromRequest(
            self.ctx.allocator,
            self.ctx.io,
            self.ctx.systems,
            request,
        ) orelse {
            self.pending = null;
            self.transition_state.finish();
            self.ctx.banner_msg = "Unable to prepare game launch";
            return;
        };

        const save_state_launch = pending.return_to_caller and switch (self.ctx.screen) {
            .save_browser => true,
            else => false,
        };
        self.pending = pending;
        self.ctx.beginLaunch();
        boot.reloadBackground(self.ctx, pending.identity(), self.bg_pixels_buf);
        if (save_state_launch) {
            self.transition_state.beginSaveStateZoom(.leaving, screen_mod.getMonotonicNs());
        } else {
            self.transition_state.begin(.leaving, screen_mod.getMonotonicNs());
        }
    }

    /// Executes the pending launch at the completed leaving-frame boundary.
    pub fn executePending(self: *LaunchRuntime, now_ns: i64) !LaunchOutcome {
        _ = now_ns;
        const pending = self.pending orelse return error.MissingPendingLaunch;
        self.pending = null;
        var manual_path_buf: [512]u8 = undefined;
        var return_to_save_state = false;

        switch (pending.source) {
            .explicit => {
                const launch_result = game_launch.launchGame(self.ctx.allocator, self.ctx.io, self.ctx.systems, self.ctx.in_fd_int, self.ctx.theme.background, self.ctx.theme.foreground, self.ctx.theme.accent, self.ctx.button_layout, &self.ctx.banner_msg, .{ .explicit = .{
                    .system = pending.system,
                    .rom_path = pending.romPath(),
                    .autoload = pending.autoload,
                    .manual_load_path = pending.manualLoadPath(&manual_path_buf),
                    .capture_restore = pending.capture_restore,
                } });
                if (launch_result) |result| return_to_save_state = result.return_to_save_state;
            },
            .autosave => {
                const launch_result = game_launch.launchGame(self.ctx.allocator, self.ctx.io, self.ctx.systems, self.ctx.in_fd_int, self.ctx.theme.background, self.ctx.theme.foreground, self.ctx.theme.accent, self.ctx.button_layout, &self.ctx.banner_msg, .{ .from_autosave = pending.identity() });
                if (launch_result) |result| return_to_save_state = result.return_to_save_state;
            },
        }

        if (runner.wasShutdownRequested()) {
            self.transition_state.finish();
            return .poweroff_requested;
        }

        if (pending.return_to_caller and !return_to_save_state) self.ctx.popScreen();
        if (!return_to_save_state) self.ctx.selectGame(pending.identity());
        self.ctx.finishLaunch();
        const save_state_browser_open = return_to_save_state and input_dispatch.openSaveBrowserForIdentity(self.ctx, pending.identity());
        boot.reloadBackground(self.ctx, pending.identity(), self.bg_pixels_buf);
        if (save_state_browser_open) {
            self.transition_state.beginSaveStateZoom(.returning, screen_mod.getMonotonicNs());
        } else {
            self.transition_state.begin(.returning, screen_mod.getMonotonicNs());
        }
        return .returning;
    }

    /// Restores launcher state and timestamps the returning transition after restore I/O.
    pub fn beginResume(self: *LaunchRuntime, identity: autosave.Identity) void {
        self.ctx.finishLaunch();
        boot.reloadBackground(self.ctx, identity, self.bg_pixels_buf);
        if (!runner.wasShutdownRequested()) {
            self.transition_state.begin(.returning, screen_mod.getMonotonicNs());
        }
    }

    /// Completes the returning transition after its frame and input boundary.
    pub fn finishReturn(self: *LaunchRuntime) void {
        self.transition_state.finish();
    }
};

test "accept begins a leaving transition for a materialized request" {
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
    var runtime = LaunchRuntime.init(&ctx, &.{});

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
    } }, 10);

    try std.testing.expect(runtime.isBusy());
    try std.testing.expectEqual(.leaving, runtime.transitionState().phase);
    try std.testing.expect(runtime.transitionState().started_ns > 10);
}

test "save-state launch keeps the save browser mounted for zoom-out return" {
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
    const slots = try std.testing.allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 0, .is_occupied = true, .is_restore = true };
    ctx.pushScreen(.{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } });
    var runtime = LaunchRuntime.init(&ctx, &.{});

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
        .manual_slot = 0,
        .return_to_caller = true,
    } }, 10);

    try std.testing.expect(ctx.screen == .save_browser);
    try std.testing.expectEqual(.save_state_zoom, runtime.transitionState().kind);
}

test "executePending starts returning at the execution boundary" {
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
    var runtime = LaunchRuntime.init(&ctx, &.{});

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
    } }, 10);

    const outcome = try runtime.executePending(10);

    try std.testing.expectEqual(.returning, outcome);
    try std.testing.expect(runtime.transitionState().started_ns > 10);
}

test "returning from an autosave launch selects the resumed game" {
    var system = testLauncherSystem();
    const systems = [_]argon_mod.System{system};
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
    ctx.systems = systems[0..];
    var runtime = LaunchRuntime.init(&ctx, &.{});
    game_launch.next_banner = "test";
    game_launch.next_validated = .{ .tag = "GB", .rom = "/roms/second.gb" };
    defer {
        game_launch.next_banner = null;
        game_launch.next_validated = null;
    }

    runtime.accept(.{ .autosave = .{
        .system_tag = "GB",
        .rom_path = "/roms/second.gb",
    } }, 10);
    _ = try runtime.executePending(10);

    try std.testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try std.testing.expectEqual(@as(usize, 1), ctx.current_pos);
    try std.testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try std.testing.expect(!ctx.animating);
}

test "Menu plus X return keeps a save-state launch on the save browser" {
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
    const slots = try std.testing.allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 0, .is_occupied = true, .is_restore = true };
    ctx.pushScreen(.{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } });
    var runtime = LaunchRuntime.init(&ctx, &.{});
    game_launch.next_banner = "test";
    game_launch.next_validated = .{ .tag = "GB", .rom = "x", .return_to_save_state = true };
    defer {
        game_launch.next_banner = null;
        game_launch.next_validated = null;
    }

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
        .manual_slot = 0,
        .return_to_caller = true,
    } }, 10);
    _ = try runtime.executePending(10);

    try std.testing.expect(ctx.screen == .save_browser);
    try std.testing.expectEqual(.save_state_zoom, runtime.transitionState().kind);
}

test "Menu plus X return opens Save States after a normal game launch" {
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
    var runtime = LaunchRuntime.init(&ctx, &.{});
    game_launch.next_banner = "test";
    game_launch.next_validated = .{ .tag = "GB", .rom = "x", .return_to_save_state = true };
    defer {
        game_launch.next_banner = null;
        game_launch.next_validated = null;
    }

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
    } }, 10);
    _ = try runtime.executePending(10);

    try std.testing.expect(ctx.screen == .save_browser);
    try std.testing.expectEqual(@as(usize, 1), ctx.return_stack.items.len);
    try std.testing.expectEqual(.save_state_zoom, runtime.transitionState().kind);
}

test "frame loop resets artwork before executing a completed launch" {
    const frame_loop_source = @embedFile("frame_loop.zig");
    const main_source = @embedFile("main.zig");
    const frame_loop_init = std.mem.indexOf(u8, main_source, "var loop = frame_loop.FrameLoop.init") orelse return error.TestUnexpectedResult;
    const frame_loop_run = std.mem.indexOf(u8, main_source, "try loop.run();") orelse return error.TestUnexpectedResult;
    try std.testing.expect(frame_loop_init < frame_loop_run);
    const reset = std.mem.lastIndexOf(u8, frame_loop_source, "                self.art.resetAfterLaunch();") orelse return error.TestUnexpectedResult;
    const execute = std.mem.indexOf(u8, frame_loop_source, "const outcome = try self.launch.executePending") orelse return error.TestUnexpectedResult;
    try std.testing.expect(reset < execute);
}

test "startup resume starts returning after background restoration" {
    const launch_source = @embedFile("launch_runtime.zig");
    const begin_resume = std.mem.indexOf(u8, launch_source, "pub fn beginResume") orelse return error.TestUnexpectedResult;
    const finish_return = std.mem.indexOf(u8, launch_source[begin_resume..], "pub fn finishReturn") orelse return error.TestUnexpectedResult;
    const resume_source = launch_source[begin_resume .. begin_resume + finish_return];
    const reload = std.mem.indexOf(u8, resume_source, "boot.reloadBackground(self.ctx, identity, self.bg_pixels_buf)") orelse return error.TestUnexpectedResult;
    const timestamp = std.mem.indexOf(u8, resume_source, "screen_mod.getMonotonicNs()") orelse return error.TestUnexpectedResult;
    try std.testing.expect(reload < timestamp);

    const main_source = @embedFile("main.zig");
    try std.testing.expect(std.mem.indexOf(u8, main_source, "launch.beginResume(identity);") != null);
}

test "main protects transferred theme ownership before system scanning" {
    const main_source = @embedFile("main.zig");
    const transfer = std.mem.indexOf(u8, main_source, "var current_theme_name = loaded_settings.takeThemeName();") orelse return error.TestUnexpectedResult;
    const cleanup = std.mem.indexOf(u8, main_source, "defer if (current_theme_name) |name| allocator.free(name);") orelse return error.TestUnexpectedResult;
    const scan = std.mem.indexOf(u8, main_source, "const systems = boot.scanSystems") orelse return error.TestUnexpectedResult;
    try std.testing.expect(transfer < cleanup);
    try std.testing.expect(cleanup < scan);
}

test "main initializes GPIO44 before the first headphone synchronization" {
    const main_source = @embedFile("main.zig");
    const gpio44 = std.mem.indexOf(u8, main_source, "/sys/class/gpio/gpio44/value") orelse return error.TestUnexpectedResult;
    const sync = std.mem.indexOf(u8, main_source, "runner.synchronizeHeadphone(true);") orelse return error.TestUnexpectedResult;
    try std.testing.expect(gpio44 < sync);
}

test "accept rejects an unresolvable request without leaving the screen" {
    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var overlong_rom_path = std.mem.zeroes([std.fs.max_path_bytes + 1]u8);
    overlong_rom_path[0] = '/';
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
    var runtime = LaunchRuntime.init(&ctx, &.{});

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = overlong_rom_path[0..],
        .autoload = true,
    } }, 10);

    try std.testing.expectEqualStrings("Unable to prepare game launch", ctx.banner_msg.?);
    try std.testing.expect(runtime.pendingLaunch() == null);
    try std.testing.expectEqual(.idle, runtime.transitionState().phase);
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
        .view_mode = .vertical_art,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = screen,
    });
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
