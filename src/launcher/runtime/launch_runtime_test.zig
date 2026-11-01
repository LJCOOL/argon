//! Exercises launch runtime behavior and regression cases.

const subject = @import("launch_runtime.zig");
const LaunchRuntime = subject.LaunchRuntime;
const device = subject.TestAccess.boot.TestAccess.device;
const game_launch = subject.TestAccess.game_launch;
const input_dispatch = subject.TestAccess.input_dispatch;
const screen_mod = subject.TestAccess.screen_mod;
const z2d = subject.TestAccess.z2d;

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

test "accept without autoload shows the plain theme background" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try writeAutosaveScreenshot(&tmp, &root_buf);

    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(testRomBrowseScreen(&roms));
    defer ctx.deinit();
    ctx.autosave_state_path = root;
    var stale = [_]z2d.pixel.ARGB{.{ .r = 1, .g = 2, .b = 3, .a = 0xff }};
    ctx.bg_pixels = &stale;
    const revision = ctx.background_revision;

    const bg_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, device.config.screen_width * device.config.screen_height);
    defer std.testing.allocator.free(bg_pixels);
    var runtime = LaunchRuntime.init(&ctx, bg_pixels);

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = false,
        .capture_restore = true,
    } }, 10);

    try std.testing.expect(ctx.bg_pixels == null);
    try std.testing.expect(ctx.bg_raw_pixels == null);
    try std.testing.expect(ctx.background_revision != revision);
}

test "accept with autoload shows the autosave screenshot" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try writeAutosaveScreenshot(&tmp, &root_buf);

    var system = testLauncherSystem();
    var roms = testLauncherRoms(&system);
    var ctx = testLauncherContext(testRomBrowseScreen(&roms));
    defer ctx.deinit();
    ctx.autosave_state_path = root;

    const bg_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, device.config.screen_width * device.config.screen_height);
    defer std.testing.allocator.free(bg_pixels);
    var runtime = LaunchRuntime.init(&ctx, bg_pixels);

    runtime.accept(.{ .explicit = .{
        .system = &system,
        .rom_path = "/roms/first.gb",
        .autoload = true,
    } }, 10);

    try std.testing.expect(ctx.bg_pixels != null);
}

/// Writes a 1x1 raw core frame as the GB autosave screenshot for first.gb.
fn writeAutosaveScreenshot(tmp: *std.testing.TmpDir, root_buf: []u8) ![]const u8 {
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GB");
    var raw_record: [26]u8 = undefined;
    @memcpy(raw_record[0..4], "ARFR");
    std.mem.writeInt(u16, raw_record[4..6], 1, .little);
    raw_record[6] = 1;
    raw_record[7] = 0;
    std.mem.writeInt(u32, raw_record[8..12], 1, .little);
    std.mem.writeInt(u32, raw_record[12..16], 1, .little);
    std.mem.writeInt(u64, raw_record[16..24], 2, .little);
    raw_record[24] = 0x34;
    raw_record[25] = 0x12;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "GB/first.screenshot.raw", .data = &raw_record });
    const root_len = try tmp.dir.realPath(std.testing.io, root_buf);
    return root_buf[0..root_len];
}

fn testRomBrowseScreen(roms: []browse.RomEntry) screen_mod.Screen {
    return .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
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
