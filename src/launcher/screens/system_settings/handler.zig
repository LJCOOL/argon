//! Handles settings navigation and theme-browser entry.

const std = @import("std");
const device = @import("device");
const input_mod = @import("input");
const screen_mod = @import("screen");
const theme_mod = @import("theme");
const toml = @import("platform");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

const SystemSettingsState = @FieldType(screen_mod.Screen, "system_settings");

/// Clamps settings; failed loads return empty.
pub fn handle(ctx: *Ctx, payload: *SystemSettingsState, event: input_mod.InputEvent) ?Intent {
    switch (event.code) {
        device.config.KEY_UP => {
            if (payload.selected > 0) {
                payload.selected -= 1;
                if (payload.selected < payload.scroll) payload.scroll = payload.selected;
            }
        },
        device.config.KEY_DOWN => {
            if (payload.selected + 1 < screen_mod.system_settings_entries.len) {
                payload.selected += 1;
                if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;
            }
        },
        device.config.KEY_A => {
            if (payload.selected >= screen_mod.system_settings_entries.len) {} else if (std.mem.eql(u8, screen_mod.system_settings_entries[payload.selected].name, "Theme")) {
                const themes_path = device.system_path ++ "/themes.toml";
                var themes_buf: [4096]u8 = undefined;
                const themes_file = std.Io.Dir.openFileAbsolute(ctx.io, themes_path, .{}) catch {
                    return .{ .navigate = screen_mod.Screen{ .theme_browser = .{
                        .selected = 0,
                        .scroll = 0,
                        .themes = &.{},
                        .load_result = .missing,
                        .caller = payload.caller,
                    } } };
                };
                defer themes_file.close(ctx.io);
                const n = themes_file.readPositionalAll(ctx.io, &themes_buf, 0) catch 0;
                if (n == 0) {
                    return .{ .navigate = screen_mod.Screen{ .theme_browser = .{
                        .selected = 0,
                        .scroll = 0,
                        .themes = &.{},
                        .load_result = .empty,
                        .caller = payload.caller,
                    } } };
                } else {
                    const themes = toml.parseThemesArray(ctx.allocator, themes_buf[0..n]) catch {
                        return .{ .navigate = screen_mod.Screen{ .theme_browser = .{
                            .selected = 0,
                            .scroll = 0,
                            .themes = &.{},
                            .load_result = .empty,
                            .caller = payload.caller,
                        } } };
                    };

                    const tb_selected: usize = theme_mod.resolveByName(ctx.current_theme_name, themes).index;
                    return .{ .navigate = screen_mod.Screen{ .theme_browser = .{
                        .selected = tb_selected,
                        .scroll = if (tb_selected >= ctx.max_visible / 2) tb_selected - ctx.max_visible / 2 else 0,
                        .themes = themes,
                        .load_result = .loaded,
                        .caller = payload.caller,
                    } } };
                }
            }
        },
        device.config.KEY_B => {
            ctx.restoreCaller(payload.caller);
        },
        else => {},
    }
    return null;
}
