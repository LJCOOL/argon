//! Tests launcher frame restoration, nested detours, and list ownership.

const std = @import("std");
const testing = std.testing;
const dispatch_mod = @import("../../input_dispatch.zig");
const dispatch = dispatch_mod.dispatch;
const applyIntent = dispatch_mod.applyIntent;
const device = @import("device");
const argon_mod = @import("systems");
const browse = @import("browse");
const screen_mod = @import("screen");
const fixtures = @import("fixtures.zig");
const testCtx = fixtures.testCtx;
const testSystem = fixtures.testSystem;
const makeRoms = fixtures.makeRoms;
const makeThemes = fixtures.makeThemes;
const keyEvent = fixtures.keyEvent;

test "global Select and Back restore the exact ROM browser frame" {
    const allocator = testing.allocator;
    var system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &system, &.{ "Sonic.gb", "Zelda.gb" });
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 2,
        .console_scroll = 1,
        .roms = roms,
        .roms_owned = true,
        .selected = 1,
        .scroll = 1,
        .is_recents = true,
    } };
    ctx.marquee_start_ns = 11;
    ctx.current_pos = 1.5;
    ctx.target_pos = 2.5;
    ctx.anim_t = 0.25;
    ctx.anim_start_pos = 0.5;
    ctx.animating = true;

    const select = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(select);
    const back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(back);

    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.roms_owned);
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.console_selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.console_scroll);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.scroll);
    try testing.expect(ctx.screen.rom_browse.is_recents);
    try testing.expectEqual(@as(i64, 11), ctx.marquee_start_ns);
    try testing.expectEqual(@as(f32, 1.5), ctx.current_pos);
    try testing.expectEqual(@as(f32, 2.5), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.25), ctx.anim_t);
    try testing.expectEqual(@as(f32, 0.5), ctx.anim_start_pos);
    try testing.expect(ctx.animating);
}

test "settings to theme uses nested stack restoration" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.theme = .{ .background = 0xff101010, .foreground = 0xffeeeeee, .accent = 0xffe94560 };
    ctx.screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } };

    const enter_settings = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(enter_settings);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    const enter_theme = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    try testing.expect(enter_theme == .push);
    try testing.expect(enter_theme.push == .theme_browser);
    try testing.expectEqual(screen_mod.ThemeLoadResult.missing, enter_theme.push.theme_browser.load_result);
    try testing.expect(!enter_theme.push.theme_browser.themes_owned);
    try testing.expectEqual(ctx.theme.background, ctx.saved_theme.background);
    try testing.expectEqual(ctx.theme.foreground, ctx.saved_theme.foreground);
    try testing.expectEqual(ctx.theme.accent, ctx.saved_theme.accent);
    ctx.applyIntent(enter_theme);
    try testing.expectEqual(@as(usize, 2), ctx.return_stack.items.len);

    const leave_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave_theme);
    try testing.expect(ctx.screen == .system_settings);
    const leave_settings = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave_settings);
    try testing.expect(ctx.screen == .console_list);
}

test "theme Select detour preserves preview and nested theme payload" {
    const allocator = testing.allocator;
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0 } };
    const themes = try makeThemes(allocator, &.{ "Dark", "Light" }, 0xff101010, 0xffeeeeee, &.{ 0xffe94560, 0xff0099cc });
    ctx.theme = .{ .background = 0xffeeeeee, .foreground = 0xff101010, .accent = 0xff0099cc };
    ctx.saved_theme = .{ .background = 0xff101010, .foreground = 0xffeeeeee, .accent = 0xffe94560 };
    ctx.applyIntent(.{ .push = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 1,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } } });

    const detour = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(detour);
    const detour_back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(detour_back);
    try testing.expect(ctx.screen == .theme_browser);
    try testing.expect(ctx.screen.theme_browser.themes.ptr == themes.ptr);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.scroll);
    try testing.expectEqual(@as(u32, 0xffeeeeee), ctx.theme.background);

    const leave_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave_theme);
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(@as(u32, 0xff101010), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xffeeeeee), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xffe94560), ctx.theme.accent);
}

test "nested theme detour restores each cancellation snapshot" {
    const allocator = testing.allocator;
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Dark", "Light" }, 0xff101010, 0xffeeeeee, &.{ 0xffe94560, 0xff0099cc });
    ctx.theme = .{ .background = 0xffeeeeee, .foreground = 0xff101010, .accent = 0xff0099cc };
    const outer_preview = ctx.theme;
    ctx.saved_theme = .{ .background = 0xff111111, .foreground = 0xff222222, .accent = 0xff333333 };
    const original = ctx.saved_theme;
    ctx.screen = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 1,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };

    const open_settings = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(open_settings);
    try testing.expect(ctx.screen == .system_settings);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    const open_inner_theme = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    ctx.applyIntent(open_inner_theme);
    try testing.expect(ctx.screen == .theme_browser);

    const close_inner_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(close_inner_theme);
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(outer_preview, ctx.theme);

    const close_inner_settings = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(close_inner_settings);
    try testing.expect(ctx.screen == .theme_browser);
    try testing.expectEqual(original, ctx.saved_theme);

    const close_outer_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(close_outer_theme);
    try testing.expectEqual(original, ctx.theme);
    try testing.expectEqual(@as(usize, 0), ctx.return_stack.items.len);
}

test "ROM browser bundle navigation transfers list ownership" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Game Boy (GB)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Game Boy (GB)/Sonic.gb",
        .data = "rom",
    });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);

    var system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(testing.allocator, &system, &.{"Game Boy (GB)"});
    var roms_owned_by_ctx = false;
    errdefer if (!roms_owned_by_ctx) browse.freeRomList(testing.allocator, roms);
    const bundle_path = try std.fmt.allocPrint(testing.allocator, "{s}/Game Boy (GB)", .{root_buf[0..root_len]});
    var bundle_path_owned = true;
    errdefer if (bundle_path_owned) testing.allocator.free(bundle_path);
    testing.allocator.free(roms[0].file_path);
    roms[0].file_path = bundle_path;
    bundle_path_owned = false;
    roms[0].is_bundle = true;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .roms_owned = true,
        .selected = 0,
        .scroll = 0,
    } };
    roms_owned_by_ctx = true;

    const enter = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    ctx.applyIntent(enter);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.roms_owned);
    try testing.expect(ctx.screen.rom_browse.root_roms.?.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.root_roms_owned);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.roms.len);
    try testing.expectEqualStrings("Sonic", ctx.screen.rom_browse.roms[0].display_name);

    const leave = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.roms_owned);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
}
