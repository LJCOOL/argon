//! Handles console navigation and screen transitions.

const std = @import("std");
const device = @import("device");
const input_mod = @import("input");
const screen_mod = @import("screen");
const browse = @import("browse");
const log = @import("log");
const recents = @import("recents");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

const ConsoleListState = @FieldType(screen_mod.Screen, "console_list");

/// Clamps selection; failures return null.
pub fn handle(ctx: *Ctx, payload: *ConsoleListState, event: input_mod.InputEvent) ?Intent {
    switch (event.code) {
        device.config.KEY_UP => {
            if (payload.selected > 0) {
                payload.selected -= 1;
                ctx.noteMarquee();
                if (payload.selected < payload.scroll) payload.scroll = payload.selected;
            }
        },
        device.config.KEY_DOWN => {
            if (payload.selected + 1 < payload.consoles.len) {
                payload.selected += 1;
                ctx.noteMarquee();
                if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;
            }
        },
        device.config.KEY_A => {
            if (payload.selected < payload.consoles.len) {
                const console = payload.consoles[payload.selected];
                log.info("KEY_A: buildRomList start");
                const roms = browse.buildRomList(ctx.allocator, ctx.io, console.rom_path, ctx.systems, console.system) catch |e| {
                    var err_buf: [128]u8 = undefined;
                    const err_msg = std.fmt.bufPrint(&err_buf, "buildRomList failed: {}", .{e}) catch @constCast("buildRomList failed");
                    log.err(err_msg);
                    ctx.banner_msg = "Failed to load ROM list";
                    return null;
                };
                log.info("KEY_A: buildRomList done");

                ctx.current_pos = 0.0;
                ctx.target_pos = 0.0;

                return .{
                    .navigate = screen_mod.Screen{
                        .rom_browse = .{
                            .consoles = payload.consoles,
                            .console_selected = payload.selected,
                            .console_scroll = payload.scroll,
                            .roms = roms,
                            .selected = 0,
                            .scroll = 0,
                            .is_recents = false,
                        },
                    },
                };
            }
        },
        device.config.KEY_Y => {
            if (!(ctx.recents_roms.len > 0)) return null;

            const recents_copy = recents.dupeRecentsList(ctx.allocator, ctx.recents_roms) catch |e| {
                var err_buf: [128]u8 = undefined;
                const err_msg = std.fmt.bufPrint(&err_buf, "recents copy failed: {}", .{e}) catch @constCast("recents copy failed");
                log.err(err_msg);
                ctx.banner_msg = "Failed to load recents";
                return null;
            };

            ctx.current_pos = 0.0;
            ctx.target_pos = 0.0;

            return .{
                .navigate = screen_mod.Screen{
                    .rom_browse = .{
                        .consoles = payload.consoles,
                        .console_selected = payload.selected,
                        .console_scroll = payload.scroll,
                        .roms = recents_copy,
                        .selected = 0,
                        .scroll = 0,
                        .is_recents = true,
                    },
                },
            };
        },
        device.config.KEY_B => {},
        device.config.KEY_MENU => {
            return .{
                .navigate = screen_mod.Screen{
                    .system_settings = .{
                        .selected = 0,
                        .scroll = 0,
                        .caller = .{
                            .screen = .console_list,
                            .consoles = payload.consoles,
                            .selected = payload.selected,
                            .scroll = payload.scroll,
                            .console_selected = 0,
                            .console_scroll = 0,
                            .roms = &.{},
                            .current_pos = ctx.current_pos,
                            .target_pos = ctx.target_pos,
                            .animating = ctx.animating,
                            .is_recents = false,
                        },
                    },
                },
            };
        },
        else => {},
    }
    return null;
}
