//! Handles theme previews and navigation.

const device = @import("device");
const input_mod = @import("input");
const screen_mod = @import("screen");
const settings = @import("settings");
const toml = @import("platform");
const log = @import("log");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

const ThemeBrowserState = @FieldType(screen_mod.Screen, "theme_browser");

/// Previews themes; A persists; B restores.
pub fn handle(ctx: *Ctx, payload: *ThemeBrowserState, event: input_mod.InputEvent) ?Intent {
    switch (event.code) {
        device.config.KEY_UP => {
            if (payload.selected > 0) {
                payload.selected -= 1;
                if (payload.selected < payload.scroll) payload.scroll = payload.selected;

                if (payload.themes.len > 0) {
                    ctx.theme.background = payload.themes[payload.selected].background;
                    ctx.theme.foreground = payload.themes[payload.selected].foreground;
                }
            }
        },
        device.config.KEY_DOWN => {
            if (payload.selected + 1 < payload.themes.len) {
                payload.selected += 1;
                if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;

                if (payload.themes.len > 0) {
                    ctx.theme.background = payload.themes[payload.selected].background;
                    ctx.theme.foreground = payload.themes[payload.selected].foreground;
                }
            }
        },
        device.config.KEY_A => {
            if (payload.selected < payload.themes.len) {
                const chosen = payload.themes[payload.selected];

                settings.writeSetting(ctx.io, ctx.allocator, "theme", chosen.name, log.info);

                if (ctx.current_theme_name) |old| ctx.allocator.free(old);
                ctx.current_theme_name = ctx.allocator.dupe(u8, chosen.name) catch @panic("OOM");

                ctx.saved_theme = ctx.theme;
            }
            toml.freeThemes(ctx.allocator, payload.themes);
            return .{ .navigate = screen_mod.Screen{ .system_settings = .{
                .selected = 0,
                .scroll = 0,
                .caller = payload.caller,
            } } };
        },
        device.config.KEY_B => {
            toml.freeThemes(ctx.allocator, payload.themes);

            ctx.theme.background = ctx.saved_theme.background;
            ctx.theme.foreground = ctx.saved_theme.foreground;
            return .{ .navigate = screen_mod.Screen{ .system_settings = .{
                .selected = 0,
                .scroll = 0,
                .caller = payload.caller,
            } } };
        },
        else => {},
    }
    return null;
}
