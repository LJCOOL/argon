//! Handles ROM browsing, launches, and navigation.

const std = @import("std");
const device = @import("device");
const input_mod = @import("input");
const screen_mod = @import("screen");
const browse = @import("browse");
const screenshot = @import("screenshot");
const runner = @import("runner");
const settings = @import("settings");
const game_launch = @import("game_launch");
const log = @import("log");
const z2d = @import("z2d");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

const RomBrowseState = @FieldType(screen_mod.Screen, "rom_browse");

/// Maps ROM-browser input to existing navigation or launch intents, bounds selection, and returns null for invalid or unhandled events.
pub fn handle(ctx: *Ctx, payload: *RomBrowseState, event: input_mod.InputEvent, bg_pixels_buf: []z2d.pixel.ARGB) ?Intent {
    switch (event.code) {
        device.config.KEY_UP => {
            if (payload.selected > 0) {
                payload.selected -= 1;
                ctx.noteMarquee();
                if (payload.selected < payload.scroll) payload.scroll = payload.selected;

                ctx.snapTo(payload.selected);
            }
        },
        device.config.KEY_DOWN => {
            if (payload.selected + 1 < payload.roms.len) {
                payload.selected += 1;
                ctx.noteMarquee();
                if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;

                ctx.snapTo(payload.selected);
            }
        },
        device.config.KEY_A => launch_gl_a: {
            if (payload.selected >= payload.roms.len) break :launch_gl_a;
            const entry = payload.roms[payload.selected];

            if (payload.consoles.len == 0 and !payload.is_recents and browse.isConsoleFolderEntry(ctx.systems, entry)) {
                const folder_name = std.fs.path.basename(entry.file_path);
                if (browse.findConsoleFolderSystem(ctx.systems, folder_name)) |console_system| {
                    const roms = browse.buildRomList(ctx.allocator, ctx.io, entry.file_path, ctx.systems, console_system) catch |e| {
                        var err_buf: [128]u8 = undefined;
                        const err_msg = std.fmt.bufPrint(&err_buf, "buildRomList failed: {}", .{e}) catch @constCast("buildRomList failed");
                        log.err(err_msg);
                        ctx.banner_msg = "Failed to load ROM list";
                        break :launch_gl_a;
                    };

                    ctx.current_pos = 0.0;
                    ctx.target_pos = 0.0;

                    return .{ .navigate = screen_mod.Screen{ .rom_browse = .{
                        .consoles = &.{},
                        .console_selected = 0,
                        .console_scroll = 0,
                        .roms = roms,
                        .selected = 0,
                        .scroll = 0,
                        .is_recents = false,
                        .root_roms = payload.roms,
                        .root_selected = payload.selected,
                        .root_scroll = payload.scroll,
                    } } };
                }
            }

            if (game_launch.launchGame(ctx.allocator, ctx.io, ctx.systems, ctx.in_fd_int, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, &ctx.bg_pixels, bg_pixels_buf, &ctx.banner_msg, .{ .explicit = .{
                .system = entry.system,
                .rom_path = entry.file_path,
                .autoload = true,
                .manual_load_path = null,
            } }) != null) {
                return .{ .launch = .{ .entry = &payload.roms[payload.selected], .autoload = true } };
            }
        },
        device.config.KEY_Y => launch_gl_y: {
            if (payload.selected >= payload.roms.len) break :launch_gl_y;
            const entry = payload.roms[payload.selected];

            if (game_launch.launchGame(ctx.allocator, ctx.io, ctx.systems, ctx.in_fd_int, ctx.theme.background, ctx.theme.foreground, ctx.theme.accent, &ctx.bg_pixels, bg_pixels_buf, &ctx.banner_msg, .{ .explicit = .{
                .system = entry.system,
                .rom_path = entry.file_path,
                .autoload = false,
                .manual_load_path = null,
                .capture_restore = true,
            } }) != null) {
                return .{ .launch = .{ .entry = &payload.roms[payload.selected], .autoload = false } };
            }
        },
        device.config.KEY_X => {
            if (payload.selected >= payload.roms.len) return null;
            const entry = payload.roms[payload.selected];
            const system_tag = entry.system.tag;
            const stem = screenshot.romStem(std.fs.path.basename(entry.file_path));
            var slot_dir_buf: [512]u8 = undefined;
            const slot_dir = std.fmt.bufPrintZ(&slot_dir_buf, "{s}/{s}/{s}/", .{ device.savestates_path, system_tag, stem }) catch return null;
            const bitmap = runner.enumerateManualSlots(slot_dir);
            const slots = ctx.allocator.alloc(screen_mod.SlotEntry, 11) catch return null;
            slots[0] = .{
                .slot_number = 0,
                .is_occupied = ((bitmap >> runner.restore_slot_bit) & 1) != 0,
                .is_restore = true,
            };
            for (slots[1..], 0..) |*s, i| {
                const slot_num: u7 = @intCast(i + 1);
                s.* = .{ .slot_number = slot_num, .is_occupied = ((bitmap >> @as(u7, @intCast(i))) & 1) != 0 };
            }

            const nav = screen_mod.Screen{ .save_browser = .{
                .caller = .{
                    .screen = .rom_browse,
                    .consoles = payload.consoles,
                    .selected = payload.selected,
                    .scroll = payload.scroll,
                    .console_selected = payload.console_selected,
                    .console_scroll = payload.console_scroll,
                    .roms = payload.roms,
                    .current_pos = ctx.current_pos,
                    .target_pos = ctx.target_pos,
                    .animating = ctx.animating,
                    .is_recents = payload.is_recents,
                    .root_roms = payload.root_roms,
                    .root_selected = payload.root_selected,
                    .root_scroll = payload.root_scroll,
                },
                .selected_slot = 0,
                .scroll = 0,
                .slots = slots,
            } };
            ctx.current_pos = 0.0;
            ctx.target_pos = 0.0;
            ctx.animating = false;
            return .{ .navigate = nav };
        },
        device.config.KEY_B => {
            if (payload.root_roms) |root_roms| {
                const root_selected = payload.root_selected;
                const root_scroll = payload.root_scroll;
                browse.freeRomList(ctx.allocator, payload.roms);

                return .{ .navigate = screen_mod.Screen{ .rom_browse = .{
                    .consoles = &.{},
                    .console_selected = 0,
                    .console_scroll = 0,
                    .roms = root_roms,
                    .selected = root_selected,
                    .scroll = root_scroll,
                    .is_recents = false,
                } } };
            }

            if (payload.consoles.len > 0 or payload.is_recents) {
                const saved_consoles = payload.consoles;
                const saved_selected = payload.console_selected;
                const saved_scroll = payload.console_scroll;
                browse.freeRomList(ctx.allocator, payload.roms);

                return .{ .navigate = screen_mod.Screen{ .console_list = .{
                    .consoles = saved_consoles,
                    .selected = saved_selected,
                    .scroll = saved_scroll,
                } } };
            }
        },
        device.config.KEY_START => {
            ctx.show_art = !ctx.show_art;
            const val_str = if (ctx.show_art) "true" else "false";
            settings.writeSetting(ctx.io, ctx.allocator, "show_art", val_str, log.info);
        },
        device.config.KEY_MENU => {
            return .{ .navigate = screen_mod.Screen{ .system_settings = .{
                .selected = 0,
                .scroll = 0,
                .caller = .{
                    .screen = .rom_browse,
                    .consoles = payload.consoles,
                    .selected = payload.selected,
                    .scroll = payload.scroll,
                    .console_selected = payload.console_selected,
                    .console_scroll = payload.console_scroll,
                    .roms = payload.roms,
                    .current_pos = ctx.current_pos,
                    .target_pos = ctx.target_pos,
                    .animating = ctx.animating,
                    .is_recents = payload.is_recents,
                    .root_roms = payload.root_roms,
                    .root_selected = payload.root_selected,
                    .root_scroll = payload.root_scroll,
                },
            } } };
        },
        else => {},
    }
    return null;
}
