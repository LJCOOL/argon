//! Routes input and applies launcher intents.

const ctx_mod = @import("ctx.zig");
const input_mod = @import("input");
const buttons = input_mod.buttons;
const input_map = @import("input_map");
const autosave = @import("autosave");

const handler_console_list = @import("screens/console_list/handler.zig");
const handler_rom_browse = @import("screens/rom_browse/handler.zig");
const handler_system_settings = @import("screens/system_settings/handler.zig");
const handler_theme_browser = @import("screens/theme_browser/handler.zig");
const handler_button_layout = @import("screens/button_layout/handler.zig");

/// Mutable launcher state shared with input handlers.
pub const Ctx = ctx_mod.Ctx;
pub const ThemeName = ctx_mod.ThemeName;
/// Navigation, launch, and screen-update requests returned by handlers.
pub const Intent = ctx_mod.Intent;

/// Applies one intent to launcher state and performs its associated transition.
pub const applyIntent = ctx_mod.Ctx.applyIntent;

fn resumeLatest(ctx: *Ctx) ?Intent {
    const identity = ctx.latestAutosave() orelse return null;
    if (!autosave.isResumableAt(ctx.io, ctx.autosave_state_path, identity)) return null;

    return .{ .launch = .{ .autosave = identity } };
}

/// Routes global shortcuts before forwarding unhandled events to the active screen.
pub fn dispatch(ctx: *Ctx, event: input_mod.InputEvent) ?Intent {
    if (buttons.fromKeycode(event.code) == .menu) return resumeLatest(ctx);
    if (buttons.fromKeycode(event.code) == .select) {
        switch (ctx.screen) {
            .system_settings => return null,
            else => {},
        }
        return .{ .push = .{ .system_settings = .{ .selected = 0, .scroll = 0 } } };
    }

    const mapped_event = input_map.normalizeEvent(ctx.button_layout, event);
    return switch (ctx.screen) {
        .console_list => |*s| handler_console_list.handle(ctx, s, mapped_event),
        .rom_browse => |*s| handler_rom_browse.handle(ctx, s, mapped_event),
        .system_settings => |*s| handler_system_settings.handle(ctx, s, mapped_event),
        .theme_browser => |*s| handler_theme_browser.handle(ctx, s, mapped_event),
        .button_layout => |*s| handler_button_layout.handle(ctx, s, mapped_event),
        .font => |*s| @import("screens/font/handler.zig").handle(ctx, s, mapped_event),
        .animations => |*s| @import("screens/animations/handler.zig").handle(ctx, s, mapped_event),
    };
}
