//! Handles button-layout preview and persistence.

const input_mod = @import("input");
const buttons = input_mod.buttons;
const input_map = @import("input_map");
const screen_mod = @import("screen");
const settings = @import("settings");
const log = @import("log");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;
const ButtonLayoutState = @FieldType(screen_mod.Screen, "button_layout");

/// Previews layouts; A persists and B restores the saved layout.
pub fn handle(ctx: *Ctx, payload: *ButtonLayoutState, event: input_mod.InputEvent) ?Intent {
    switch (buttons.fromKeycode(event.code)) {
        .up => {
            if (payload.selected > 0) {
                payload.selected -= 1;
                ctx.button_layout = .nintendo;
                ctx.snapTo(payload.selected);
            }
        },
        .down => {
            if (payload.selected + 1 < screen_mod.button_layout_options.len) {
                payload.selected += 1;
                ctx.button_layout = .playstation;
                ctx.snapTo(payload.selected);
            }
        },
        .a => {
            settings.writeSetting(ctx.io, ctx.allocator, "button_layout", input_map.toString(ctx.button_layout), log.info);
            return .{ .pop = {} };
        },
        .b => {
            ctx.button_layout = ctx.saved_button_layout;
            return .{ .pop = {} };
        },
        else => {},
    }
    return null;
}
