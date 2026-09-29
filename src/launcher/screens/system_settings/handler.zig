//! Handles settings navigation and theme-browser entry.

const std = @import("std");
const device = @import("device");
const input_mod = @import("input");
const screen_mod = @import("screen");
const theme_mod = @import("theme");
const toml = @import("platform");
const ctx_mod = @import("../../ctx.zig");
const Layout = @import("osd").Layout;
const settings = @import("settings");
const log = @import("log");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

const SystemSettingsState = @FieldType(screen_mod.Screen, "system_settings");

pub fn nextScale(layout: Layout, current: u8) u8 {
    var candidate: u8 = current + 1;
    while (candidate <= 3) : (candidate += 1) {
        if (layout.fits(candidate)) return candidate;
    }
    candidate = 1;
    while (candidate < current) : (candidate += 1) {
        if (layout.fits(candidate)) return candidate;
    }
    return current;
}

test "scale selector cycles only through fitted values" {
    const testing = std.testing;
    try testing.expectEqual(@as(u8, 2), nextScale(Layout.init(752, 560, null, 2), 1));
    try testing.expectEqual(@as(u8, 1), nextScale(Layout.init(752, 560, null, 2), 2));
    try testing.expectEqual(@as(u8, 3), nextScale(Layout.init(1024, 768, null, 3), 2));
    try testing.expectEqual(@as(u8, 1), nextScale(Layout.init(1024, 768, null, 3), 3));
}

/// Clamps settings; failed loads return empty.
pub fn handle(ctx: *Ctx, payload: *SystemSettingsState, event: input_mod.InputEvent) ?Intent {
    switch (event.code) {
        device.config.KEY_UP => {
            if (payload.selected > 0) {
                const previous_scroll = payload.scroll;
                payload.selected -= 1;
                if (payload.selected < payload.scroll) payload.scroll = payload.selected;
                if (payload.scroll != previous_scroll) ctx.settleTo(payload.selected) else ctx.snapTo(payload.selected);
            }
        },
        device.config.KEY_DOWN => {
            if (payload.selected + 1 < screen_mod.system_settings_entries.len) {
                const previous_scroll = payload.scroll;
                payload.selected += 1;
                if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;
                if (payload.scroll != previous_scroll) ctx.settleTo(payload.selected) else ctx.snapTo(payload.selected);
            }
        },
        device.config.KEY_A => {
            if (payload.selected >= screen_mod.system_settings_entries.len) {} else if (std.mem.eql(u8, screen_mod.system_settings_entries[payload.selected].name, "Theme")) {
                ctx.saved_theme = ctx.theme;
                const themes_path = device.system_path ++ "/themes.toml";
                var themes_buf: [4096]u8 = undefined;
                const themes_file = std.Io.Dir.openFileAbsolute(ctx.io, themes_path, .{}) catch {
                    return .{ .push = screen_mod.Screen{ .theme_browser = .{
                        .selected = 0,
                        .scroll = 0,
                        .themes = &.{},
                        .load_result = .missing,
                    } } };
                };
                defer themes_file.close(ctx.io);
                const n = themes_file.readPositionalAll(ctx.io, &themes_buf, 0) catch 0;
                if (n == 0) {
                    return .{ .push = screen_mod.Screen{ .theme_browser = .{
                        .selected = 0,
                        .scroll = 0,
                        .themes = &.{},
                        .load_result = .empty,
                    } } };
                } else {
                    const themes = toml.parseThemesArray(ctx.allocator, themes_buf[0..n]) catch {
                        return .{ .push = screen_mod.Screen{ .theme_browser = .{
                            .selected = 0,
                            .scroll = 0,
                            .themes = &.{},
                            .load_result = .empty,
                        } } };
                    };

                    const tb_selected: usize = theme_mod.resolveByName(ctx.current_theme_name, themes).index;
                    return .{ .push = screen_mod.Screen{ .theme_browser = .{
                        .selected = tb_selected,
                        .scroll = if (tb_selected >= ctx.max_visible / 2) tb_selected - ctx.max_visible / 2 else 0,
                        .themes = themes,
                        .themes_owned = true,
                        .load_result = .loaded,
                    } } };
                }
            } else if (std.mem.eql(u8, screen_mod.system_settings_entries[payload.selected].name, "Button Layout")) {
                ctx.saved_button_layout = ctx.button_layout;
                return .{ .push = .{ .button_layout = .{
                    .selected = if (ctx.button_layout == .playstation) 1 else 0,
                    .scroll = 0,
                } } };
            } else if (std.mem.eql(u8, screen_mod.system_settings_entries[payload.selected].name, "UI Scale")) {
                const layout = Layout.init(device.config.screen_width, device.config.screen_height, ctx.ui_scale, device.config.default_ui_scale);
                const chosen = nextScale(layout, ctx.ui_scale);
                if (chosen != ctx.ui_scale) {
                    ctx.ui_scale = chosen;
                    var value_buf: [4]u8 = undefined;
                    const value = std.fmt.bufPrint(&value_buf, "{d}", .{chosen}) catch unreachable;
                    settings.writeSetting(ctx.io, ctx.allocator, "ui_scale", value, log.info);
                    if (payload.scroll > payload.selected) payload.scroll = payload.selected;
                }
            }
        },
        device.config.KEY_B => {
            return .{ .pop = {} };
        },
        else => {},
    }
    return null;
}
