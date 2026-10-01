//! Exercises launch runtime behavior and regression cases.

const subject = @import("launch_runtime.zig");
const LaunchRuntime = subject.LaunchRuntime;
const game_launch = subject.TestAccess.game_launch;
const input_dispatch = subject.TestAccess.input_dispatch;
const screen_mod = subject.TestAccess.screen_mod;

const std = @import("std");

const argon_mod = @import("systems");

const browse = @import("browse");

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

test "frame loop resets artwork before executing a completed launch" {
    const frame_loop_source = @embedFile("frame_loop.zig");
    const main_source = @embedFile("launcher_main_source");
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

    const main_source = @embedFile("launcher_main_source");
    try std.testing.expect(std.mem.indexOf(u8, main_source, "launch.beginResume(identity);") != null);
}

test "main protects transferred theme ownership before system scanning" {
    const main_source = @embedFile("launcher_main_source");
    const transfer = std.mem.indexOf(u8, main_source, "var current_theme_name = loaded_settings.takeThemeName();") orelse return error.TestUnexpectedResult;
    const cleanup = std.mem.indexOf(u8, main_source, "defer if (current_theme_name) |name| allocator.free(name);") orelse return error.TestUnexpectedResult;
    const scan = std.mem.indexOf(u8, main_source, "const systems = boot.scanSystems") orelse return error.TestUnexpectedResult;
    try std.testing.expect(transfer < cleanup);
    try std.testing.expect(cleanup < scan);
}

test "main initializes GPIO44 before the first headphone synchronization" {
    const main_source = @embedFile("launcher_main_source");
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
        .view_mode = .list,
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
