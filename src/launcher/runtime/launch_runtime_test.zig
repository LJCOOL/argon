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

test "accept starts a prefetch for the pending rom" {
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
    game_launch.last_prefetch_rom = null;

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
    } }, 10);

    try std.testing.expectEqualStrings("/roms/first.gb", game_launch.last_prefetch_rom.?);
}

test "executePending hands prefetch to the launch and releases it" {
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
    game_launch.last_launch_had_prefetch = false;

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
    } }, 10);
    _ = try runtime.executePending(10);

    try std.testing.expect(game_launch.last_launch_had_prefetch);
    try std.testing.expectEqual(@as(usize, 1), runtime.prefetch.deinit_calls);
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
