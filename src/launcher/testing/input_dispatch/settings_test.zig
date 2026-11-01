//! Tests launcher settings, button layouts, and theme selection.

const std = @import("std");
const testing = std.testing;
const dispatch_mod = @import("../../input_dispatch.zig");
const dispatch = dispatch_mod.dispatch;
const Ctx = dispatch_mod.Ctx;
const applyIntent = dispatch_mod.applyIntent;
const device = @import("device");
const input_map = @import("input_map");
const argon_mod = @import("systems");
const browse = @import("browse");
const screen_mod = @import("screen");
const osd = @import("osd");
const fixtures = @import("fixtures.zig");
const testCtx = fixtures.testCtx;
const testSystem = fixtures.testSystem;
const makeConsoles = fixtures.makeConsoles;
const makeThemes = fixtures.makeThemes;
const keyEvent = fixtures.keyEvent;

test "button layout settings screen previews, applies, and cancels layouts" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_SELECT)));
    try testing.expect(ctx.screen == .system_settings);

    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_DOWN)));
    try testing.expectEqual(@as(usize, 1), ctx.screen.system_settings.selected);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expect(ctx.screen == .button_layout);
    try testing.expectEqual(@as(usize, 0), ctx.screen.button_layout.selected);
    try testing.expectEqual(input_map.ButtonLayout.nintendo, ctx.button_layout);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expectEqual(@as(usize, 1), ctx.screen.button_layout.selected);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expectEqual(@as(usize, 0), ctx.screen.button_layout.selected);
    try testing.expectEqual(input_map.ButtonLayout.nintendo, ctx.button_layout);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);

    ctx.saved_button_layout = .playstation;
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(ctx.screen == .button_layout);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);
}

test "PlayStation bottom and right buttons retain confirm and back actions" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.button_layout = .playstation;
    ctx.screen = .{ .system_settings = .{ .selected = 1, .scroll = 0 } };

    const confirm = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    try testing.expect(confirm == .push);
    try testing.expect(confirm.push == .button_layout);

    const back = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    try testing.expect(back == .pop);
}

test "system_settings: KEY_A drill-in reads themes (missing branch)" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 1);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .system_settings = .{ .selected = 3, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .push);
    try testing.expect(intent.push == .theme_browser);
    try testing.expectEqual(screen_mod.ThemeLoadResult.missing, intent.push.theme_browser.load_result);
    try testing.expectEqual(@as(usize, 0), intent.push.theme_browser.themes.len);
}

test "system_settings: KEY_B emits pop" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 1);
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B));

    try testing.expect(intent != null);
    try testing.expect(intent.? == .pop);
    try testing.expect(ctx.screen == .system_settings);

    try testing.expect(!@hasField(Ctx, "art_cache"));
    defer browse.freeConsoleList(allocator, consoles);
}

test "theme_browser: KEY_UP/DOWN previews theme into ctx.theme" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Argon Dark", "Amber" }, 0xff12101a, 0xff9d7fe8, &.{ 0xff445566, 0xffe94560 });
    ctx.screen = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };
    ctx.settleTo(1);
    ctx.theme.background = 0xdeadbeef;
    ctx.theme.foreground = 0xcafebabe;
    ctx.theme.accent = 0x11223344;
    osd.get().card_tile_ready = true;
    osd.get().ff_badge_tile_ready = true;
    osd.get().strip_tile_ready = true;
    osd.get().hints_card_tile_ready = true;
    osd.get().settings_card_tile_ready = true;

    const up_intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expect(up_intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.theme_browser.selected);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expectEqual(@as(u32, 0xff12101a), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xff9d7fe8), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xff445566), ctx.theme.accent);
    try testing.expect(!osd.get().card_tile_ready);
    try testing.expect(!osd.get().ff_badge_tile_ready);
    try testing.expect(!osd.get().strip_tile_ready);
    try testing.expect(!osd.get().hints_card_tile_ready);
    try testing.expect(!osd.get().settings_card_tile_ready);

    osd.get().card_tile_ready = true;
    osd.get().ff_badge_tile_ready = true;
    osd.get().strip_tile_ready = true;
    osd.get().hints_card_tile_ready = true;
    osd.get().settings_card_tile_ready = true;
    ctx.settleTo(0);
    const down_intent = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expect(down_intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.selected);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expectEqual(@as(u32, 0xff12101a), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xff9d7fe8), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xffe94560), ctx.theme.accent);
    try testing.expect(!osd.get().card_tile_ready);
    try testing.expect(!osd.get().ff_badge_tile_ready);
    try testing.expect(!osd.get().strip_tile_ready);
    try testing.expect(!osd.get().hints_card_tile_ready);
    try testing.expect(!osd.get().settings_card_tile_ready);
}

test "theme_browser: KEY_A persists selection" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Argon Dark", "Amber" }, 0xff12101a, 0xff9d7fe8, &.{ 0xff445566, 0xffe94560 });
    ctx.screen = .{ .theme_browser = .{
        .selected = 0,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };
    ctx.current_theme_name = .{};
    ctx.saved_theme = .{};
    osd.get().card_tile_ready = true;
    osd.get().ff_badge_tile_ready = true;
    osd.get().strip_tile_ready = true;
    osd.get().hints_card_tile_ready = true;
    osd.get().settings_card_tile_ready = true;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .pop);
    try testing.expectEqualStrings("Argon Dark", ctx.current_theme_name.slice().?);
    try testing.expectEqual(@as(u32, 0xff12101a), ctx.saved_theme.background);
    try testing.expectEqual(@as(u32, 0xffc5a8ff), ctx.saved_theme.foreground);
    try testing.expectEqual(@as(u32, 0xffe14b58), ctx.saved_theme.accent);
    try testing.expect(!osd.get().card_tile_ready);
    try testing.expect(!osd.get().ff_badge_tile_ready);
    try testing.expect(!osd.get().strip_tile_ready);
    try testing.expect(!osd.get().hints_card_tile_ready);
    try testing.expect(!osd.get().settings_card_tile_ready);
}

test "theme_browser: KEY_B reverts saved theme" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Argon Dark", "Amber" }, 0xff12101a, 0xff9d7fe8, &.{ 0xff445566, 0xffe94560 });
    ctx.screen = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };

    ctx.theme = .{ .background = 0xff12101a, .foreground = 0xff9d7fe8, .accent = 0xffe94560 };
    ctx.saved_theme = .{ .background = 0xff111111, .foreground = 0xff222222, .accent = 0xff3366cc };
    osd.get().card_tile_ready = true;
    osd.get().ff_badge_tile_ready = true;
    osd.get().strip_tile_ready = true;
    osd.get().hints_card_tile_ready = true;
    osd.get().settings_card_tile_ready = true;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .pop);

    try testing.expectEqual(@as(u32, 0xff111111), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xff222222), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xff3366cc), ctx.theme.accent);
    try testing.expect(!osd.get().card_tile_ready);
    try testing.expect(!osd.get().ff_badge_tile_ready);
    try testing.expect(!osd.get().strip_tile_ready);
    try testing.expect(!osd.get().hints_card_tile_ready);
    try testing.expect(!osd.get().settings_card_tile_ready);
}

test "Animations submenu previews Off immediately and cancels to On" {
    osd.get().animations_enabled = true;
    defer osd.resetState();
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_SELECT)));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expect(ctx.screen == .animations);
    try testing.expectEqual(@as(usize, 0), ctx.screen.animations.selected);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expect(!osd.get().animations_enabled);
    try testing.expect(!ctx.animating);
    try testing.expectEqual(@as(f32, 1), ctx.current_pos);
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expect(osd.get().animations_enabled);
}

test "Animations confirmation preserves Off and returning preferences settle immediately" {
    osd.get().animations_enabled = true;
    defer osd.resetState();
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_SELECT)));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expect(!osd.get().animations_enabled);
    try testing.expect(!ctx.animating);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expectEqual(@as(f32, 1), ctx.current_pos);
    try testing.expect(!ctx.animating);
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_UP)));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expectEqual(@as(usize, 1), ctx.screen.animations.selected);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expect(osd.get().animations_enabled);
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(!osd.get().animations_enabled);
}

test "font selector previews and cancels the saved choice" {
    const atlas = osd.TestAccess.atlas;
    defer atlas.setFont(.exo2);
    atlas.setFont(.exo2);
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_SELECT)));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_DOWN)));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_DOWN)));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expect(ctx.screen == .font);
    osd.get().ff_badge_tile_ready = true;
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_DOWN)));
    try testing.expectEqual(atlas.Font.roboto, atlas.currentFont());
    try testing.expect(!osd.get().ff_badge_tile_ready);
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expectEqual(atlas.Font.exo2, atlas.currentFont());
    try testing.expect(ctx.screen == .system_settings);
}

test "font confirmation retains choice and later cancellation restores it" {
    const atlas = osd.TestAccess.atlas;
    defer atlas.setFont(.exo2);
    atlas.setFont(.exo2);
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.screen = .{ .system_settings = .{ .selected = 2, .scroll = 0 } };
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(atlas.Font.roboto, atlas.currentFont());
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expectEqual(atlas.Font.exo2, atlas.currentFont());
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expectEqual(atlas.Font.roboto, atlas.currentFont());
}

test "Iosevka confirmation retains choice and cancellation restores it" {
    const atlas = osd.TestAccess.atlas;
    defer atlas.setFont(.exo2);
    atlas.setFont(.exo2);
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.screen = .{ .system_settings = .{ .selected = 2, .scroll = 0 } };
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqualStrings("iosevka", @tagName(atlas.currentFont()));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expectEqual(atlas.Font.roboto, atlas.currentFont());
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expectEqualStrings("iosevka", @tagName(atlas.currentFont()));
}

test "theme_browser: KEY_A with over-limit name keeps theme and name" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const long_name = "x" ** 256;
    const themes = try makeThemes(allocator, &.{long_name}, 0xff12101a, 0xff9d7fe8, &.{0xffe94560});
    ctx.screen = .{ .theme_browser = .{
        .selected = 0,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };
    try ctx.current_theme_name.set("Keep");
    const before = ctx.theme;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .pop);
    try testing.expectEqualStrings("Keep", ctx.current_theme_name.slice().?);
    try testing.expectEqual(before.background, ctx.theme.background);
    try testing.expectEqual(before.foreground, ctx.theme.foreground);
    try testing.expectEqual(before.accent, ctx.theme.accent);
}
