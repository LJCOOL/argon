//! Handles animation previews, confirmation, and cancellation.

const input = @import("input");
const buttons = input.buttons;
const osd = @import("osd");
const settings = @import("settings");
const log = @import("log");
const ctx_mod = @import("../../ctx.zig");
const screen = @import("screen");

/// Previews On and Off; A saves the choice and B restores the previous preference.
pub fn handle(ctx: *ctx_mod.Ctx, payload: *@FieldType(screen.Screen, "animations"), event: input.InputEvent) ?ctx_mod.Intent {
    switch (buttons.fromKeycode(event.code)) {
        .up, .down => {
            const selected: usize = if (buttons.fromKeycode(event.code) == .up) 0 else 1;
            if (selected == payload.selected) return null;
            payload.selected = selected;
            osd.get().animations_enabled = payload.selected == 0;
            ctx.snapTo(payload.selected);
            ctx.noteMarquee();
        },
        .a => {
            settings.writeSetting(ctx.io, ctx.allocator, "animations", if (osd.get().animations_enabled) "on" else "off", log.info);
            return .{ .pop = {} };
        },
        .b => {
            osd.get().animations_enabled = ctx.saved_animations_enabled;
            return .{ .pop = {} };
        },
        else => {},
    }
    return null;
}
