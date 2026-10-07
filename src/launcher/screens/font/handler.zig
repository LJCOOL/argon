//! Handles font previews, confirmation, and cancellation.

const device = @import("device");
const input = @import("input");
const atlas = @import("atlas");
const settings = @import("settings");
const log = @import("log");
const ctx_mod = @import("../../ctx.zig");
const screen = @import("screen");

/// Previews bundled fonts; A saves the choice and B restores the previous preference.
pub fn handle(ctx: *ctx_mod.Ctx, payload: *@FieldType(screen.Screen, "font"), event: input.InputEvent) ?ctx_mod.Intent {
    switch (event.code) {
        device.config.KEY_UP, device.config.KEY_DOWN => {
            var selected = payload.selected;
            if (event.code == device.config.KEY_UP) {
                if (selected == 0) return null;
                selected -= 1;
            } else {
                if (selected + 1 >= screen.font_options.len) return null;
                selected += 1;
            }
            payload.selected = selected;
            atlas.setFont(@enumFromInt(selected));
            @import("osd").invalidateThemeTiles();
            ctx.snapTo(payload.selected);
            ctx.noteMarquee();
        },
        device.config.KEY_A => {
            settings.writeSetting(ctx.io, ctx.allocator, "font", @tagName(atlas.currentFont()), log.info);
            return .{ .pop = {} };
        },
        device.config.KEY_B => {
            atlas.setFont(ctx.saved_font);
            @import("osd").invalidateThemeTiles();
            ctx.noteMarquee();
            return .{ .pop = {} };
        },
        else => {},
    }
    return null;
}
