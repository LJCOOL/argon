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
    ctx: *input_dispatch.Ctx,
    bg_pixels_buf: []z2d.pixel.ARGB,
    pending: ?pending_launch.PendingLaunch = null,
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

    /// Materializes a launch, resets transient launcher state, and starts leaving.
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

        if (pending.return_to_caller) self.ctx.popScreen();
        self.pending = pending;
        self.ctx.beginLaunch();
        boot.reloadBackground(self.ctx, pending.identity(), self.bg_pixels_buf);
        self.transition_state.begin(.leaving, screen_mod.getMonotonicNs());
    }

    /// Executes the pending launch at the completed leaving-frame boundary.
    pub fn executePending(self: *LaunchRuntime, now_ns: i64) !LaunchOutcome {
        _ = now_ns;
        const pending = self.pending orelse return error.MissingPendingLaunch;
        self.pending = null;
        var manual_path_buf: [512]u8 = undefined;

        switch (pending.source) {
            .explicit => {
                _ = game_launch.launchGame(self.ctx.allocator, self.ctx.io, self.ctx.systems, self.ctx.in_fd_int, self.ctx.theme.background, self.ctx.theme.foreground, self.ctx.theme.accent, self.ctx.button_layout, &self.ctx.banner_msg, .{ .explicit = .{
                    .system = pending.system,
                    .rom_path = pending.romPath(),
                    .autoload = pending.autoload,
                    .manual_load_path = pending.manualLoadPath(&manual_path_buf),
                    .capture_restore = pending.capture_restore,
                } });
            },
            .autosave => {
                _ = game_launch.launchGame(self.ctx.allocator, self.ctx.io, self.ctx.systems, self.ctx.in_fd_int, self.ctx.theme.background, self.ctx.theme.foreground, self.ctx.theme.accent, self.ctx.button_layout, &self.ctx.banner_msg, .{ .from_autosave = pending.identity() });
            },
        }

        if (runner.wasShutdownRequested()) {
            self.transition_state.finish();
            return .poweroff_requested;
        }

        self.ctx.finishLaunch();
        boot.reloadBackground(self.ctx, pending.identity(), self.bg_pixels_buf);
        self.transition_state.begin(.returning, screen_mod.getMonotonicNs());
        return .returning;
    }

    /// Restores launcher state after startup resume and starts its returning transition.
    pub fn beginResume(self: *LaunchRuntime, identity: autosave.Identity, now_ns: i64) void {
        self.ctx.finishLaunch();
        boot.reloadBackground(self.ctx, identity, self.bg_pixels_buf);
        if (!runner.wasShutdownRequested()) {
            self.transition_state.begin(.returning, now_ns);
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

test "frame loop resets artwork before executing a completed launch" {
    const frame_loop_source = @embedFile("frame_loop.zig");
    const main_source = @embedFile("main.zig");
    const frame_loop_init = std.mem.indexOf(u8, main_source, "var frame_loop = frame_loop_mod.FrameLoop.init") orelse return error.TestUnexpectedResult;
    const frame_loop_run = std.mem.indexOf(u8, main_source, "try frame_loop.run();") orelse return error.TestUnexpectedResult;
    try std.testing.expect(frame_loop_init < frame_loop_run);
    const reset = std.mem.lastIndexOf(u8, frame_loop_source, "                self.art.resetAfterLaunch();") orelse return error.TestUnexpectedResult;
    const execute = std.mem.indexOf(u8, frame_loop_source, "const outcome = try self.launch.executePending") orelse return error.TestUnexpectedResult;
    try std.testing.expect(reset < execute);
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
        .show_art = true,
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
