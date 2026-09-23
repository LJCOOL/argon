//! Handles save-slot selection and save-state actions.

const std = @import("std");
const device = @import("device");
const input_mod = @import("input");
const screen_mod = @import("screen");
const browse = @import("browse");
const screenshot = @import("screenshot");
const runner = @import("runner");
const ctx_mod = @import("../../ctx.zig");

const Ctx = ctx_mod.Ctx;
const Intent = ctx_mod.Intent;

fn alignCoverflowPosition(ctx: *Ctx, payload: *screen_mod.SaveState) void {
    if (payload.coverflow_position_initialized) return;
    ctx.settleTo(payload.selected_slot);
    payload.coverflow_position_initialized = true;
}

/// Handles save slots and returns null for ignored or invalid events.
pub fn handle(ctx: *Ctx, payload: *screen_mod.SaveState, event: input_mod.InputEvent) ?Intent {
    switch (event.code) {
        device.config.KEY_LEFT => {
            if (payload.selected_slot > 0) {
                alignCoverflowPosition(ctx, payload);
                payload.selected_slot -= 1;

                ctx.snapTo(payload.selected_slot);
            }
        },
        device.config.KEY_RIGHT => {
            if (payload.selected_slot + 1 < payload.slots.len) {
                alignCoverflowPosition(ctx, payload);
                payload.selected_slot += 1;

                ctx.snapTo(payload.selected_slot);
            }
        },
        device.config.KEY_Y => {
            if (payload.slots.len > 0 and payload.selected_slot < payload.slots.len and !payload.slots[payload.selected_slot].is_restore) {
                const sa_entry = payload.slots[payload.selected_slot];

                var sa_caller_tag: []const u8 = undefined;
                var sa_caller_stem: []const u8 = undefined;
                var sa_found = false;
                switch (payload.caller.screen) {
                    .rom_browse => {
                        if (payload.caller.roms.len > 0 and payload.caller.selected < payload.caller.roms.len) {
                            const rom_entry = payload.caller.roms[payload.caller.selected];
                            sa_caller_tag = rom_entry.system.tag;
                            sa_caller_stem = screenshot.romStem(std.fs.path.basename(rom_entry.file_path));
                            sa_found = true;
                        }
                    },
                    else => {},
                }
                if (!sa_found) return null;

                var sa_dir_buf: [512]u8 = undefined;
                const sa_slot_dir = std.fmt.bufPrintZ(&sa_dir_buf, "{s}/{s}/{s}/", .{ device.savestates_path, sa_caller_tag, sa_caller_stem }) catch return null;

                const sa_slot_num = sa_entry.slot_number;
                var sa_auto_buf: [512]u8 = undefined;
                var sa_ss_buf: [512]u8 = undefined;
                const sa_auto_path = std.fmt.bufPrintZ(&sa_auto_buf, "{s}/{s}/{s}.auto", .{ device.savestates_path, sa_caller_tag, sa_caller_stem }) catch return null;
                const sa_ss_path = std.fmt.bufPrintZ(&sa_ss_buf, "{s}/{s}/{s}.screenshot.raw", .{ device.savestates_path, sa_caller_tag, sa_caller_stem }) catch return null;

                if (runner.saveManualSlot(ctx.allocator, sa_auto_path, sa_ss_path, sa_slot_dir, @intCast(sa_slot_num))) {
                    payload.slots[payload.selected_slot].is_occupied = true;

                    screenshot.save_epoch +%= 1;
                }
            }
        },
        device.config.KEY_A => {
            if (payload.selected_slot < payload.slots.len and payload.slots[payload.selected_slot].is_occupied) {
                const slot_entry = payload.slots[payload.selected_slot];

                var caller_rom_entry: *const browse.RomEntry = undefined;
                var found = false;
                switch (payload.caller.screen) {
                    .rom_browse => {
                        if (payload.caller.roms.len > 0 and payload.caller.selected < payload.caller.roms.len) {
                            caller_rom_entry = &payload.caller.roms[payload.caller.selected];
                            found = true;
                        }
                    },
                    else => {},
                }
                if (!found) return null;

                return .{ .launch = .{ .explicit = .{
                    .system = caller_rom_entry.system,
                    .rom_path = caller_rom_entry.file_path,
                    .autoload = true,
                    .manual_slot = slot_entry.slot_number,
                    .capture_restore = !slot_entry.is_restore,
                    .return_to_caller = true,
                } } };
            }
        },
        device.config.KEY_X => {
            if (payload.selected_slot < payload.slots.len and payload.slots[payload.selected_slot].is_occupied and !payload.slots[payload.selected_slot].is_restore) {
                const del_entry = payload.slots[payload.selected_slot];
                const del_slot_num = del_entry.slot_number;

                var del_caller_tag: []const u8 = undefined;
                var del_caller_stem: []const u8 = undefined;
                var del_found = false;
                switch (payload.caller.screen) {
                    .rom_browse => {
                        if (payload.caller.roms.len > 0 and payload.caller.selected < payload.caller.roms.len) {
                            const rom_entry = payload.caller.roms[payload.caller.selected];
                            del_caller_tag = rom_entry.system.tag;
                            del_caller_stem = screenshot.romStem(std.fs.path.basename(rom_entry.file_path));
                            del_found = true;
                        }
                    },
                    else => {},
                }
                if (!del_found) return null;

                var del_dir_buf: [512]u8 = undefined;
                const del_slot_dir = std.fmt.bufPrintZ(&del_dir_buf, "{s}/{s}/{s}/", .{ device.savestates_path, del_caller_tag, del_caller_stem }) catch return null;

                runner.deleteManualSlot(del_slot_dir, del_slot_num);

                payload.slots[payload.selected_slot].is_occupied = false;
            }
        },
        device.config.KEY_B => {
            return .{ .pop = {} };
        },
        else => {},
    }
    return null;
}
