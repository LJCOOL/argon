//! Handles ROM browsing, launches, and navigation.

const std = @import("std");
const device = @import("device");
const input_mod = @import("input");
const screen_mod = @import("screen");
const browse = @import("browse");
const settings = @import("settings");
const log = @import("log");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

/// Exposes the shared ROM browsing screen payload.
pub const RomBrowseState = @FieldType(screen_mod.Screen, "rom_browse");

fn moveSelection(ctx: *Ctx, payload: *RomBrowseState, previous_scroll: usize) void {
    if (!ctx.animating) ctx.current_scroll = @floatFromInt(previous_scroll);
    ctx.snapTo(payload.selected);
}

/// Maps ROM-browser input to navigation or launch intents; invalid events return null.
pub fn handle(ctx: *Ctx, payload: *RomBrowseState, event: input_mod.InputEvent) ?Intent {
    switch (event.code) {
        device.config.KEY_L, device.config.KEY_R => {
            if (event.value != input_mod.EV_KEY_DOWN or payload.roms.len == 0) return null;
            const step = if (ctx.view_mode == .horizontal_coverflow) 10 else @max(ctx.max_visible, 1);
            const previous_scroll = payload.scroll;
            const previous_selected = payload.selected;
            const last = payload.roms.len - 1;
            const selected = @min(previous_selected, last);
            payload.selected = if (event.code == device.config.KEY_L)
                selected -| step
            else
                selected + @min(step, last - selected);
            if (payload.selected == previous_selected) return null;

            if (ctx.view_mode != .horizontal_coverflow) {
                const row = previous_selected -| previous_scroll;
                const max_scroll = payload.roms.len -| @max(ctx.max_visible, 1);
                payload.scroll = @min(payload.selected -| row, max_scroll);
            } else if (payload.selected < payload.scroll) {
                payload.scroll = payload.selected;
            } else if (payload.selected - payload.scroll >= @max(ctx.max_visible, 1)) {
                payload.scroll = payload.selected - @max(ctx.max_visible, 1) + 1;
            }
            ctx.noteMarquee();
            moveSelection(ctx, payload, previous_scroll);
        },
        device.config.KEY_UP => {
            if (ctx.view_mode != .horizontal_coverflow) {
                if (payload.selected > 0) {
                    const previous_scroll = payload.scroll;
                    payload.selected -= 1;
                    ctx.noteMarquee();
                    if (payload.selected < payload.scroll) payload.scroll = payload.selected;

                    moveSelection(ctx, payload, previous_scroll);
                }
            }
        },
        device.config.KEY_DOWN => {
            if (ctx.view_mode != .horizontal_coverflow) {
                if (payload.selected + 1 < payload.roms.len) {
                    const previous_scroll = payload.scroll;
                    payload.selected += 1;
                    ctx.noteMarquee();
                    if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;

                    moveSelection(ctx, payload, previous_scroll);
                }
            }
        },
        device.config.KEY_LEFT, device.config.KEY_RIGHT => {
            if (ctx.view_mode == .horizontal_coverflow) {
                if (event.code == device.config.KEY_LEFT) {
                    if (payload.selected > 0) {
                        const previous_scroll = payload.scroll;
                        payload.selected -= 1;
                        ctx.noteMarquee();
                        if (payload.selected < payload.scroll) payload.scroll = payload.selected;

                        moveSelection(ctx, payload, previous_scroll);
                    }
                } else if (payload.selected + 1 < payload.roms.len) {
                    const previous_scroll = payload.scroll;
                    payload.selected += 1;
                    ctx.noteMarquee();
                    if (payload.selected >= payload.scroll + ctx.max_visible) payload.scroll += 1;

                    moveSelection(ctx, payload, previous_scroll);
                }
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

                    const parent_roms_owned = payload.roms_owned;
                    payload.roms_owned = false;
                    return .{ .navigate = screen_mod.Screen{ .rom_browse = .{
                        .consoles = &.{},
                        .console_selected = 0,
                        .console_scroll = 0,
                        .roms = roms,
                        .roms_owned = true,
                        .selected = 0,
                        .scroll = 0,
                        .is_recents = false,
                        .root_roms = payload.roms,
                        .root_roms_owned = parent_roms_owned,
                        .root_selected = payload.selected,
                        .root_scroll = payload.scroll,
                    } } };
                }
            }

            return .{ .launch = .{ .explicit = .{
                .system = entry.system,
                .rom_path = entry.file_path,
                .autoload = true,
            } } };
        },
        device.config.KEY_Y => launch_gl_y: {
            if (payload.selected >= payload.roms.len) break :launch_gl_y;
            const entry = payload.roms[payload.selected];

            return .{ .launch = .{ .explicit = .{
                .system = entry.system,
                .rom_path = entry.file_path,
                .autoload = false,
                .capture_restore = true,
            } } };
        },
        device.config.KEY_B => {
            if (payload.root_roms) |root_roms| {
                const root_selected = payload.root_selected;
                const root_scroll = payload.root_scroll;
                const root_roms_owned = payload.root_roms_owned;
                payload.root_roms = null;
                payload.root_roms_owned = false;

                return .{ .navigate = screen_mod.Screen{ .rom_browse = .{
                    .consoles = &.{},
                    .console_selected = 0,
                    .console_scroll = 0,
                    .roms = root_roms,
                    .roms_owned = root_roms_owned,
                    .selected = root_selected,
                    .scroll = root_scroll,
                    .is_recents = false,
                } } };
            }

            if (payload.consoles.len > 0 or payload.is_recents) {
                const saved_consoles = payload.consoles;
                const saved_selected = payload.console_selected;
                const saved_scroll = payload.console_scroll;

                return .{ .navigate = screen_mod.Screen{ .console_list = .{
                    .consoles = saved_consoles,
                    .selected = saved_selected,
                    .scroll = saved_scroll,
                } } };
            }
        },
        device.config.KEY_START => {
            ctx.view_mode = ctx.view_mode.next();
            ctx.settleTo(payload.selected);
            settings.writeSetting(
                ctx.io,
                ctx.allocator,
                "view_mode",
                ctx.view_mode.settingValue(),
                log.info,
            );
        },
        else => {},
    }
    return null;
}
