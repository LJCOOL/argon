//! Handles theme previews and navigation.

const input_mod = @import("input");
const buttons = input_mod.buttons;
const screen_mod = @import("screen");
const settings = @import("settings");
const osd = @import("osd");
const log = @import("log");
const device = @import("device");
const vol_brt = @import("vol_brt");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

const ThemeBrowserState = @FieldType(screen_mod.Screen, "theme_browser");

fn invalidateThemedOsdTiles() void {
    osd.invalidateThemeTiles();
}

fn previewTheme(ctx: *Ctx, theme: @FieldType(Ctx, "theme")) void {
    ctx.theme = theme;
    invalidateThemedOsdTiles();
    vol_brt.lights.setAccent(theme.accent);
}

/// Turns the RGB lights on or off and saves the choice.
pub fn toggleLights(ctx: *Ctx) void {
    const on = !vol_brt.lights.isEnabled();
    vol_brt.lights.setEnabled(on);
    log.info(if (on) "lights: on" else "lights: off");
    settings.writeSetting(ctx.io, ctx.allocator, "lights", if (on) "on" else "off", log.info);
}

/// Previews themes; A persists; B restores; Y toggles the lights.
pub fn handle(ctx: *Ctx, payload: *ThemeBrowserState, event: input_mod.InputEvent) ?Intent {
    switch (buttons.fromKeycode(event.code)) {
        .up => {
            if (payload.selected > 0) {
                const previous_scroll = payload.scroll;
                payload.selected -= 1;
                if (payload.selected < payload.scroll) payload.scroll = payload.selected;
                if (payload.scroll != previous_scroll) ctx.settleTo(payload.selected) else ctx.snapTo(payload.selected);

                if (payload.themes.len > 0) {
                    const selected = payload.themes[payload.selected];
                    previewTheme(ctx, .{ .background = selected.background, .foreground = selected.foreground, .accent = selected.accent });
                }
            }
        },
        .down => {
            if (payload.selected + 1 < payload.themes.len) {
                const previous_scroll = payload.scroll;
                payload.selected += 1;
                if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;
                if (payload.scroll != previous_scroll) ctx.settleTo(payload.selected) else ctx.snapTo(payload.selected);

                if (payload.themes.len > 0) {
                    const selected = payload.themes[payload.selected];
                    previewTheme(ctx, .{ .background = selected.background, .foreground = selected.foreground, .accent = selected.accent });
                }
            }
        },
        .a => {
            if (payload.selected < payload.themes.len) {
                const chosen = payload.themes[payload.selected];

                ctx.current_theme_name.set(chosen.name) catch {
                    log.warn("theme: name too long; keeping current theme");
                    return .{ .pop = {} };
                };

                previewTheme(ctx, .{ .background = chosen.background, .foreground = chosen.foreground, .accent = chosen.accent });

                settings.writeSetting(ctx.io, ctx.allocator, "theme", chosen.name, log.info);
            }
            return .{ .pop = {} };
        },
        .b => {
            previewTheme(ctx, ctx.saved_theme);
            return .{ .pop = {} };
        },
        .y => if (device.config.capabilities.rgb_lights) toggleLights(ctx),
        else => {},
    }
    return null;
}
