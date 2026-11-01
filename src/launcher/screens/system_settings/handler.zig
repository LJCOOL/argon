//! Handles settings navigation and theme-browser entry.

const std = @import("std");
const device = @import("device");
const input_mod = @import("input");
const buttons = input_mod.buttons;
const screen_mod = @import("screen");
const theme_mod = @import("theme");
const toml = @import("toml");
const ctx_mod = @import("../../ctx.zig");
const Layout = @import("osd").Layout;
const settings = @import("settings");
const log = @import("log");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

const SystemSettingsState = @FieldType(screen_mod.Screen, "system_settings");

/// Cycles through scales that fit the viewport, returning the current scale when no alternative fits.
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

/// Clamps settings; failed loads return empty.
pub fn handle(ctx: *Ctx, payload: *SystemSettingsState, event: input_mod.InputEvent) ?Intent {
    const entries = screen_mod.systemSettingsEntries();
    switch (buttons.fromKeycode(event.code)) {
        .up => {
            if (payload.selected > 0) {
                const previous_scroll = payload.scroll;
                payload.selected -= 1;
                if (payload.selected < payload.scroll) payload.scroll = payload.selected;
                if (payload.scroll != previous_scroll) ctx.settleTo(payload.selected) else ctx.snapTo(payload.selected);
            }
        },
        .down => {
            if (payload.selected + 1 < entries.len) {
                const previous_scroll = payload.scroll;
                payload.selected += 1;
                if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;
                if (payload.scroll != previous_scroll) ctx.settleTo(payload.selected) else ctx.snapTo(payload.selected);
            }
        },
        .a => {
            if (payload.selected >= entries.len) {} else if (std.mem.eql(u8, entries[payload.selected].name, "Theme")) {
                ctx.saved_theme = ctx.theme;
                var themes_path_buf: [512]u8 = undefined;
                const roots = device.release_paths.Roots.fromEnvironment() catch device.release_paths.Roots{ .common = "", .profile = "" };
                const themes_path = roots.themeFile(&themes_path_buf) catch "";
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

                    theme_mod.sortByName(themes);
                    const tb_selected: usize = theme_mod.resolveByName(ctx.current_theme_name.slice(), themes).index;
                    return .{ .push = screen_mod.Screen{ .theme_browser = .{
                        .selected = tb_selected,
                        .scroll = if (tb_selected >= ctx.max_visible / 2) tb_selected - ctx.max_visible / 2 else 0,
                        .themes = themes,
                        .themes_owned = true,
                        .load_result = .loaded,
                    } } };
                }
            } else if (std.mem.eql(u8, entries[payload.selected].name, "Button Layout")) {
                ctx.saved_button_layout = ctx.button_layout;
                return .{ .push = .{ .button_layout = .{
                    .selected = if (ctx.button_layout == .playstation) 1 else 0,
                    .scroll = 0,
                } } };
            } else if (std.mem.eql(u8, entries[payload.selected].name, "Font")) {
                const atlas = @import("atlas");
                ctx.saved_font = atlas.currentFont();
                return .{ .push = .{ .font = .{ .selected = @intFromEnum(ctx.saved_font), .scroll = 0 } } };
            } else if (std.mem.eql(u8, entries[payload.selected].name, "Animations")) {
                ctx.saved_animations_enabled = @import("osd").get().animations_enabled;
                return .{ .push = .{ .animations = .{
                    .selected = if (@import("osd").get().animations_enabled) 0 else 1,
                    .scroll = 0,
                } } };
            } else if (std.mem.eql(u8, entries[payload.selected].name, "UI Scale")) {
                const layout = Layout.init(device.config.screen_width, device.config.screen_height, ctx.ui_scale, device.config.default_ui_scale);
                const chosen = nextScale(layout, ctx.ui_scale);
                if (chosen != ctx.ui_scale) {
                    ctx.ui_scale = chosen;
                    settings.writeUiScale(ctx.io, ctx.allocator, chosen, log.info);
                    if (payload.scroll > payload.selected) payload.scroll = payload.selected;
                }
            }
        },
        .b => {
            return .{ .pop = {} };
        },
        else => {},
    }
    return null;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
} else struct {};
