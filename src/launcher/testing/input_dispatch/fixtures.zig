//! Constructs shared launcher dispatch fixtures with explicit allocation ownership.

const std = @import("std");
const testing = std.testing;
const Ctx = @import("../../input_dispatch.zig").Ctx;
const argon_mod = @import("systems");
const browse = @import("browse");
const toml = @import("toml");
const input_mod = @import("input");

/// Constructs an empty console-list context borrowing systems; caller must deinitialize it.
pub fn testCtx(systems: []const argon_mod.System) Ctx {
    return Ctx.init(.{
        .allocator = testing.allocator,
        .io = testing.io,
        .in_fd_int = 0,
        .systems = systems,
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
    });
}

var gb_ext_backing = [_][]u8{@constCast(".gb")};

/// Returns test system metadata borrowing static strings and extension storage.
pub fn testSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = gb_ext_backing[0..],
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

/// Allocates ROM entries and names; borrows system metadata. Caller releases entries and strings with the supplied allocator.
pub fn makeRoms(allocator: std.mem.Allocator, system: *const argon_mod.System, names: []const []const u8) ![]browse.RomEntry {
    const roms = try allocator.alloc(browse.RomEntry, names.len);
    for (roms, names) |*r, n| {
        r.* = .{
            .display_name = try allocator.dupe(u8, n),
            .file_path = try allocator.dupe(u8, n),
            .system = system,
            .is_bundle = false,
        };
    }
    return roms;
}

/// Allocates console entries and strings; borrows system metadata. Caller releases entries and strings with the supplied allocator.
pub fn makeConsoles(allocator: std.mem.Allocator, system: *const argon_mod.System, count: usize) ![]browse.ConsoleEntry {
    const consoles = try allocator.alloc(browse.ConsoleEntry, count);
    for (consoles, 0..) |*c, i| {
        var name_buf: [32]u8 = undefined;
        var path_buf: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, "Console {d}", .{i});
        const path = try std.fmt.bufPrint(&path_buf, "/Roms/Console {d}", .{i});
        c.* = .{
            .display_name = try allocator.dupe(u8, name),
            .system = system,
            .rom_path = try allocator.dupe(u8, path),
        };
    }
    return consoles;
}

/// Allocates theme records and names; caller releases them with the supplied allocator. Assume matching name and accent lengths.
pub fn makeThemes(allocator: std.mem.Allocator, names: []const []const u8, bg: u32, fg: u32, accents: []const u32) ![]toml.Theme {
    const themes = try allocator.alloc(toml.Theme, names.len);
    for (themes, names, accents) |*t, n, accent| {
        t.* = .{ .name = try allocator.dupe(u8, n), .background = bg, .foreground = fg, .accent = accent };
    }
    return themes;
}

/// Returns a key-down event for the supplied device key, with zero timestamps.
pub fn keyEvent(code: u16) input_mod.InputEvent {
    return .{
        .time_sec = 0,
        .time_usec = 0,
        .type = input_mod.EV_KEY,
        .code = code,
        .value = input_mod.EV_KEY_DOWN,
    };
}
