//! Handles animation previews, confirmation, and cancellation.

const device = @import("device");
const input = @import("input");
const osd = @import("osd");
const settings = @import("settings");
const log = @import("log");
const ctx_mod = @import("../../ctx.zig");
const screen = @import("screen");

/// Previews On and Off; A saves the choice and B restores the previous preference.
pub fn handle(ctx: *ctx_mod.Ctx, payload: *@FieldType(screen.Screen, "animations"), event: input.InputEvent) ?ctx_mod.Intent {
    switch (event.code) {
        device.config.KEY_UP, device.config.KEY_DOWN => {
            const selected: usize = if (event.code == device.config.KEY_UP) 0 else 1;
            if (selected == payload.selected) return null;
            payload.selected = selected;
            osd.animations_enabled = payload.selected == 0;
            ctx.snapTo(payload.selected);
            ctx.noteMarquee();
        },
        device.config.KEY_A => {
            settings.writeSetting(ctx.io, ctx.allocator, "animations", if (osd.animations_enabled) "on" else "off", log.info);
            return .{ .pop = {} };
        },
        device.config.KEY_B => {
            osd.animations_enabled = ctx.saved_animations_enabled;
            return .{ .pop = {} };
        },
        else => {},
    }
    return null;
}
