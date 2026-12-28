//! Exercises boot behavior and regression cases.

const subject = @import("boot.zig");
const systems_mod = subject.TestAccess.systems;
const consoleResumeScreen = subject.consoleResumeScreen;
const device = subject.TestAccess.device;
const initialScreen = subject.initialScreen;
const input_dispatch = subject.TestAccess.input_dispatch;
const parseViewMode = subject.TestAccess.parseViewMode;
const reloadBackground = subject.reloadBackground;
const runner = subject.TestAccess.runner;
const screen_mod = subject.TestAccess.screen_mod;
const std = @import("std");
const view_mode = subject.TestAccess.view_mode;
const z2d = subject.TestAccess.z2d;

fn testLauncherContext(screen: screen_mod.Screen) input_dispatch.Ctx {
    return input_dispatch.Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = screen,
    });
}

test "boot context can deinitialize its initial screen" {
    var ctx = testLauncherContext(initialScreen());
    ctx.deinit();
}

test "boot view parsing prefers valid view_mode" {
    try std.testing.expectEqual(view_mode.BrowseView.vertical_coverflow, parseViewMode("view_mode = \"vertical_coverflow\"\n"));
    try std.testing.expectEqual(view_mode.BrowseView.horizontal_coverflow, parseViewMode("view_mode = \"horizontal_coverflow\"\nshow_art = \"false\"\n"));
}

test "boot view parsing sends retired and legacy settings to list" {
    try std.testing.expectEqual(view_mode.BrowseView.list, parseViewMode("show_art = \"true\"\n"));
    try std.testing.expectEqual(view_mode.BrowseView.list, parseViewMode("show_art = \"false\"\n"));
    try std.testing.expectEqual(view_mode.BrowseView.list, parseViewMode("view_mode = \"bad\"\n"));
    try std.testing.expectEqual(view_mode.BrowseView.list, parseViewMode("view_mode = \"bad\"\nshow_art = \"false\"\n"));
}

test "boot view parsing defaults an empty view_mode to list" {
    try std.testing.expectEqual(
        view_mode.BrowseView.list,
        parseViewMode("view_mode = \"\"\nshow_art = \"false\"\n"),
    );
}

test "boot view parsing ignores legacy show_art values" {
    try std.testing.expectEqual(view_mode.BrowseView.list, parseViewMode("show_art = \"maybe\"\n"));
    try std.testing.expectEqual(view_mode.BrowseView.list, parseViewMode("show_art = \"\"\n"));
}

test "console resume screen retains recovered ROM ownership" {
    const screen = consoleResumeScreen(&.{}, 0, &.{}, 0);
    try std.testing.expect(screen == .rom_browse);
    try std.testing.expect(screen.rom_browse.roms_owned);
}

test "reloadBackground composes a saved native frame in memory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GB");

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const raw_path = try std.fmt.bufPrintZ(&path_buf, "{s}/GB/Game.screenshot.raw", .{root_buf[0..root_len]});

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
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "GB/Game.screenshot.raw", .data = &raw_record });

    var ctx = testLauncherContext(initialScreen());
    defer ctx.deinit();
    ctx.autosave_state_path = root_buf[0..root_len];
    ctx.theme.background = 0x000000;
    runner.resetPreviewTracking();

    const pixel_count = device.config.screen_width * device.config.screen_height;
    const bg_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(bg_pixels);
    @memset(bg_pixels, .{ .r = 0xff, .g = 0, .b = 0xff, .a = 0xff });

    const raw_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(raw_pixels);
    ctx.bg_raw_buf = raw_pixels;

    reloadBackground(&ctx, .{ .system_tag = "GB", .rom_path = "/roms/Game.rom" }, bg_pixels);

    try std.testing.expectEqual(raw_pixels.ptr, ctx.bg_raw_pixels.?.ptr);
    try std.testing.expect(!std.meta.eql(raw_pixels[0], bg_pixels[0]));

    try std.testing.expect(ctx.bg_pixels != null);
    try std.testing.expectEqual(bg_pixels.ptr, ctx.bg_pixels.?.ptr);
    try std.testing.expectEqual(z2d.pixel.ARGB{ .r = 15, .g = 28, .b = 44, .a = 0xff }, bg_pixels[0]);

    const call = runner.last_preview_call orelse return error.ExpectedCorePreviewCall;
    try std.testing.expectEqual(@as(u32, 1), call.frame_width);
    try std.testing.expectEqual(@as(u32, 1), call.frame_height);
    try std.testing.expect(call.frame_format == .rgb565);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x34, 0x12, 0, 0 }, &call.first_pixel_bytes);
    try std.testing.expect(call.settings.scale_mode == .fit);
    try std.testing.expect(call.settings.display_effect == .off);
    try std.testing.expect(call.settings.overlay_path == null);

    var stored = try std.Io.Dir.openFileAbsolute(std.testing.io, raw_path, .{});
    defer stored.close(std.testing.io);
    var stored_record: [26]u8 = undefined;
    const stored_len = try stored.readPositionalAll(std.testing.io, &stored_record, 0);
    try std.testing.expectEqual(raw_record.len, stored_len);
    try std.testing.expectEqualSlices(u8, &raw_record, &stored_record);
}

test "reloadBackground falls back from overscale when the device does not offer it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GB");

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);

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
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "GB/Game.screenshot.raw", .data = &raw_record });

    var ext_backing = [_][]u8{@constCast(".gb")};
    var systems = [_]systems_mod.System{.{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = ext_backing[0..],
        .aspect_ratio = null,
        .scale_mode = @constCast("overscale"),
        .core_options = &.{},
        .requires_bios = false,
        .overscale = false,
        .integer = true,
    }};

    var ctx = testLauncherContext(initialScreen());
    defer ctx.deinit();
    ctx.systems = systems[0..];
    ctx.autosave_state_path = root_buf[0..root_len];
    runner.resetPreviewTracking();

    const pixel_count = device.config.screen_width * device.config.screen_height;
    const bg_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(bg_pixels);

    reloadBackground(&ctx, .{ .system_tag = "GB", .rom_path = "/roms/Game.rom" }, bg_pixels);

    const call = runner.last_preview_call orelse return error.ExpectedCorePreviewCall;
    try std.testing.expect(call.settings.scale_mode == .integer);
}

test "reloadBackground clears a stale raw backdrop when no image loads" {
    var ctx = testLauncherContext(initialScreen());
    defer ctx.deinit();
    ctx.autosave_state_path = "/nonexistent-argon-test";
    var stale = [_]z2d.pixel.ARGB{.{ .r = 1, .g = 2, .b = 3, .a = 0xff }};
    ctx.bg_raw_pixels = &stale;

    const pixel_count = device.config.screen_width * device.config.screen_height;
    const bg_pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(bg_pixels);
    reloadBackground(&ctx, .{ .system_tag = "GB", .rom_path = "/roms/Game.rom" }, bg_pixels);

    try std.testing.expect(ctx.bg_pixels == null);
    try std.testing.expect(ctx.bg_raw_pixels == null);
}

test "boot cancels resume when menu is held" {
    device.test_held_key = device.config.KEY_MENU;
    defer device.test_held_key = null;
    try std.testing.expect(subject.cancelResumeIfMenuHeld(0));
}

test "boot keeps resume when menu is not held" {
    device.test_held_key = null;
    try std.testing.expect(!subject.cancelResumeIfMenuHeld(0));
}

test "boot ignores other held keys for resume cancel" {
    device.test_held_key = device.config.KEY_MENU + 1;
    defer device.test_held_key = null;
    try std.testing.expect(!subject.cancelResumeIfMenuHeld(0));
}
