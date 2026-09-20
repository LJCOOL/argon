//! Routes input and applies launcher intents.

const ctx_mod = @import("ctx.zig");
const device = @import("device");
const input_mod = @import("input");
const input_map = @import("input_map");
const z2d = @import("z2d");
const autosave = @import("autosave");

const handler_console_list = @import("screens/console_list/handler.zig");
const handler_rom_browse = @import("screens/rom_browse/handler.zig");
const handler_system_settings = @import("screens/system_settings/handler.zig");
const handler_theme_browser = @import("screens/theme_browser/handler.zig");
const handler_save_browser = @import("screens/save_browser/handler.zig");
const handler_button_layout = @import("screens/button_layout/handler.zig");

/// Mutable launcher state shared with input handlers.
pub const Ctx = ctx_mod.Ctx;
/// Navigation, launch, and screen-update requests returned by handlers.
pub const Intent = ctx_mod.Intent;

/// Applies one intent to launcher state and performs its associated transition.
pub const applyIntent = ctx_mod.Ctx.applyIntent;

/// Opens Save States for the game identified by a completed Menu+X return.
pub fn openSaveBrowserForIdentity(ctx: *Ctx, identity: autosave.Identity) bool {
    switch (ctx.screen) {
        .save_browser => return true,
        .rom_browse => |*payload| {
            const nav = handler_rom_browse.buildSaveBrowser(ctx, payload) orelse return false;
            ctx.pushScreen(nav);
            return ctx.screen == .save_browser;
        },
        else => {},
    }

    const selected = for (ctx.recents_roms, 0..) |entry, index| {
        if (std.ascii.eqlIgnoreCase(entry.system.tag, identity.system_tag) and std.mem.eql(u8, entry.file_path, identity.rom_path)) break index;
    } else return false;

    var fallback = handler_rom_browse.RomBrowseState{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = ctx.recents_roms,
        .selected = selected,
        .scroll = 0,
        .is_recents = true,
    };
    const nav = handler_rom_browse.buildSaveBrowser(ctx, &fallback) orelse return false;
    ctx.pushScreen(nav);
    return ctx.screen == .save_browser;
}

fn resumeLatest(ctx: *Ctx) ?Intent {
    const identity = ctx.latestAutosave() orelse return null;
    if (!autosave.isResumableAt(ctx.io, ctx.autosave_state_path, identity)) return null;

    return .{ .launch = .{ .autosave = identity } };
}

/// Routes global shortcuts before forwarding unhandled events to the active screen.
pub fn dispatch(ctx: *Ctx, event: input_mod.InputEvent) ?Intent {
    if (event.code == device.config.KEY_MENU) return resumeLatest(ctx);
    if (event.code == device.config.KEY_SELECT) {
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
        .save_browser => |*s| handler_save_browser.handle(ctx, s, mapped_event),
    };
}

const std = @import("std");
const testing = std.testing;

const argon_mod = @import("argon");
const browse = @import("browse");
const screen_mod = @import("screen");
const screenshot = @import("screenshot");
const toml = @import("platform");
const osd = @import("osd");

const test_runner = @import("runner");

fn testCtx(systems: []const argon_mod.System) Ctx {
    return Ctx.init(.{
        .allocator = testing.allocator,
        .io = testing.io,
        .in_fd_int = 0,
        .systems = systems,
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
    });
}

test "button layout settings screen previews, applies, and cancels layouts" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_SELECT)));
    try testing.expect(ctx.screen == .system_settings);

    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_DOWN)));
    try testing.expectEqual(@as(usize, 1), ctx.screen.system_settings.selected);
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_A)));
    try testing.expect(ctx.screen == .button_layout);
    try testing.expectEqual(@as(usize, 0), ctx.screen.button_layout.selected);
    try testing.expectEqual(input_map.ButtonLayout.nintendo, ctx.button_layout);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expectEqual(@as(usize, 1), ctx.screen.button_layout.selected);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expectEqual(@as(usize, 0), ctx.screen.button_layout.selected);
    try testing.expectEqual(input_map.ButtonLayout.nintendo, ctx.button_layout);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);

    ctx.saved_button_layout = .playstation;
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(ctx.screen == .button_layout);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    ctx.applyIntent(dispatch(&ctx, keyEvent(device.config.KEY_B)));
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);
}

test "PlayStation bottom and right buttons retain confirm and back actions" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.button_layout = .playstation;
    ctx.screen = .{ .system_settings = .{ .selected = 1, .scroll = 0 } };

    const confirm = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    try testing.expect(confirm == .push);
    try testing.expect(confirm.push == .button_layout);

    const back = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    try testing.expect(back == .pop);
}

test "PlayStation top and left buttons retain secondary and auxiliary actions" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(testing.allocator, &systems[0], &.{"Metroid.gb"});
    defer browse.freeRomList(testing.allocator, roms);
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.button_layout = .playstation;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };

    const secondary = dispatch(&ctx, keyEvent(device.config.KEY_X)) orelse return error.ExpectedIntent;
    try testing.expect(secondary == .launch);
    try testing.expect(!secondary.launch.explicit.autoload);

    const auxiliary = dispatch(&ctx, keyEvent(device.config.KEY_Y)) orelse return error.ExpectedIntent;
    try testing.expect(auxiliary == .push);
    ctx.applyIntent(auxiliary);
}

var gb_ext_backing = [_][]u8{@constCast(".gb")};

fn testSystem() argon_mod.System {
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

fn makeRoms(allocator: std.mem.Allocator, system: *const argon_mod.System, names: []const []const u8) ![]browse.RomEntry {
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

fn makeConsoles(allocator: std.mem.Allocator, system: *const argon_mod.System, count: usize) ![]browse.ConsoleEntry {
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

fn makeThemes(allocator: std.mem.Allocator, names: []const []const u8, bg: u32, fg: u32, accents: []const u32) ![]toml.Theme {
    const themes = try allocator.alloc(toml.Theme, names.len);
    for (themes, names, accents) |*t, n, accent| {
        t.* = .{ .name = try allocator.dupe(u8, n), .background = bg, .foreground = fg, .accent = accent };
    }
    return themes;
}

fn makeSlots(allocator: std.mem.Allocator) ![]screen_mod.SlotEntry {
    const slots = try allocator.alloc(screen_mod.SlotEntry, 10);
    for (slots, 0..) |*s, i| {
        s.* = .{ .slot_number = @intCast(i + 1), .is_occupied = false };
    }
    return slots;
}

fn keyEvent(code: u16) input_mod.InputEvent {
    return .{
        .time_sec = 0,
        .time_usec = 0,
        .type = input_mod.EV_KEY,
        .code = code,
        .value = input_mod.EV_KEY_DOWN,
    };
}

const AutosaveFixture = struct {
    allocator: std.mem.Allocator,
    rom_path: []u8,
    state_root: []u8,

    fn deinit(self: *AutosaveFixture) void {
        self.allocator.free(self.rom_path);
        self.allocator.free(self.state_root);
    }
};

fn makeResumableAutosave(allocator: std.mem.Allocator, tmp: anytype) !AutosaveFixture {
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "Roms");
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/Metroid.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "states/GB");
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "states/GB/Metroid.auto", .data = "state" });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(testing.io, &root_buf);
    const rom_path = try std.fmt.allocPrint(allocator, "{s}/Roms/Metroid.gb", .{root_buf[0..root_len]});
    errdefer allocator.free(rom_path);
    const state_root = try std.fmt.allocPrint(allocator, "{s}/states", .{root_buf[0..root_len]});
    return .{ .allocator = allocator, .rom_path = rom_path, .state_root = state_root };
}

fn installResumableAutosave(ctx: *Ctx, allocator: std.mem.Allocator, fixture: AutosaveFixture) !void {
    ctx.autosave_state_path = fixture.state_root;
    ctx.latest_autosave = .{
        .system_tag = try allocator.dupe(u8, "GB"),
        .rom_path = try allocator.dupe(u8, fixture.rom_path),
    };
}

fn expectLatestResume(ctx: *Ctx, expected_rom_path: []const u8) !void {
    const screen_before = std.meta.activeTag(ctx.screen);
    const intent = dispatch(ctx, keyEvent(device.config.KEY_MENU)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqualStrings("GB", intent.launch.autosave.system_tag);
    try testing.expectEqualStrings(expected_rom_path, intent.launch.autosave.rom_path);
    try testing.expectEqual(screen_before, std.meta.activeTag(ctx.screen));
}

test "empty console list keeps guarded actions inert" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } };

    for ([_]u16{ device.config.KEY_UP, device.config.KEY_DOWN, device.config.KEY_A, device.config.KEY_B, device.config.KEY_Y }) |key| {
        try testing.expect(dispatch(&ctx, keyEvent(key)) == null);
        try testing.expectEqual(@as(usize, 0), ctx.screen.console_list.selected);
    }
    try testing.expect(dispatch(&ctx, keyEvent(device.config.KEY_MENU)) == null);
}

test "console_list: KEY_UP resets marquee" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.console_list.selected);

    try testing.expect(ctx.marquee_start_ns > 0);
}

test "console_list: KEY_DOWN resets marquee" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } };
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
    try testing.expect(ctx.marquee_start_ns > 0);
}

test "console_list: KEY_A drill-in emits Navigate with built rom list" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Roms/GB (Game Boy)/Sonic.gb",
        .data = "x",
    });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const allocator = testing.allocator;
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();

    const rom_dir = try std.fmt.allocPrint(allocator, "{s}/Roms/GB (Game Boy)", .{abs_buf[0..n]});
    const consoles = try allocator.alloc(browse.ConsoleEntry, 1);
    consoles[0] = .{
        .display_name = try allocator.dupe(u8, "Game Boy"),
        .system = &systems[0],
        .rom_path = rom_dir,
    };
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expectEqual(@as(usize, 1), intent.navigate.rom_browse.roms.len);
    try testing.expect(std.mem.endsWith(u8, intent.navigate.rom_browse.roms[0].file_path, "Sonic.gb"));
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.scroll);

    try testing.expect(!@hasField(Ctx, "art_cache"));

    try testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);

    defer browse.freeRomList(allocator, intent.navigate.rom_browse.roms);
}

test "console_list: KEY_A with empty roms still emits Navigate" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const allocator = testing.allocator;
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();

    const rom_dir = try std.fmt.allocPrint(allocator, "{s}/Roms/GB (Game Boy)", .{abs_buf[0..n]});
    const consoles = try allocator.alloc(browse.ConsoleEntry, 1);
    consoles[0] = .{
        .display_name = try allocator.dupe(u8, "Game Boy"),
        .system = &systems[0],
        .rom_path = rom_dir,
    };
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.roms.len);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.selected);
    defer browse.freeRomList(allocator, intent.navigate.rom_browse.roms);
}

test "console_list: KEY_B at root" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
    try testing.expectEqual(@as(i64, 0), ctx.marquee_start_ns);
}

test "console_list: unknown keycode yields null intent" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(0xFFFF));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
    try testing.expectEqual(@as(i64, 0), ctx.marquee_start_ns);
}

test "console_list: KEY_Y emits Navigate with recents copy" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };

    ctx.recents_roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate.rom_browse.is_recents);
    try testing.expectEqual(@as(usize, 2), intent.navigate.rom_browse.roms.len);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.scroll);

    try testing.expectEqual(consoles.ptr, intent.navigate.rom_browse.consoles.ptr);
    try testing.expectEqual(@as(usize, 1), intent.navigate.rom_browse.console_selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.console_scroll);

    try testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expect(!@hasField(Ctx, "art_cache"));

    try testing.expect(intent.navigate.rom_browse.roms.ptr != ctx.recents_roms.ptr);

    defer browse.freeRomList(allocator, intent.navigate.rom_browse.roms);
}

test "console_list: KEY_Y with empty recents_roms is a no-op" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.recents_roms = &.{};
    ctx.banner_msg = null;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y));

    try testing.expect(intent == null);
    try testing.expect(ctx.banner_msg == null);
    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
}

test "rom_browse: KEY_B from recents restores console_list verbatim" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = consoles,
        .console_selected = 1,
        .console_scroll = 1,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = true,
    } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate == .console_list);
    try testing.expectEqual(@as(usize, 1), intent.navigate.console_list.selected);
    try testing.expectEqual(@as(usize, 1), intent.navigate.console_list.scroll);
    try testing.expectEqual(@as(usize, 2), intent.navigate.console_list.consoles.len);

    try testing.expect(!@hasField(Ctx, "art_cache"));

    defer browse.freeConsoleList(allocator, consoles);
}

test "rom_browse: KEY_X push and pop preserve recents" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = true,
    } };

    const x_intent = dispatch(&ctx, keyEvent(device.config.KEY_X)) orelse return error.ExpectedIntent;
    try testing.expect(x_intent == .push);
    try testing.expect(x_intent.push == .save_browser);
    try testing.expect(x_intent.push.save_browser.caller.is_recents);
    ctx.applyIntent(x_intent);

    const x_back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    try testing.expect(x_back == .pop);
    ctx.applyIntent(x_back);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.is_recents);

    defer browse.freeRomList(allocator, ctx.screen.rom_browse.roms);
}

test "rom_browse: KEY_X pushes save browser and preserves coverflow position" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 2,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx.current_pos = 2.0;
    ctx.target_pos = 2.0;
    ctx.animating = true;

    const x_intent = dispatch(&ctx, keyEvent(device.config.KEY_X)) orelse return error.ExpectedIntent;
    try testing.expect(x_intent == .push);
    try testing.expect(x_intent.push == .save_browser);

    ctx.applyIntent(x_intent);

    try testing.expectEqual(@as(f32, 2.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 2.0), ctx.target_pos);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(usize, 0), ctx.screen.save_browser.selected_slot);

    const back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    try testing.expect(back == .pop);
    ctx.applyIntent(back);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(f32, 2.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 2.0), ctx.target_pos);
    try testing.expect(ctx.animating);
    defer browse.freeRomList(allocator, roms);
}

test "rom_browse: KEY_B from recents with empty consoles still restores" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = true,
    } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate == .console_list);
    try testing.expectEqual(@as(usize, 0), intent.navigate.console_list.consoles.len);
}

test "rom_browse: KEY_UP starts lerp" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx.current_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.animating = false;
    ctx.frame_deadline = 1000;
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);

    try testing.expectEqual(@as(f32, 1.0), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.anim_t);
    try testing.expect(ctx.animating);
    try testing.expect(ctx.frame_deadline >= 1000);
    try testing.expect(ctx.marquee_start_ns > 0);
}

test "rom_browse: KEY_DOWN starts lerp + marquee" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx.current_pos = 0.0;
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expect(ctx.animating);
    try testing.expect(ctx.marquee_start_ns > 0);
}

test "rom_browse: horizontal Left and Right navigate only in coverflow" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    defer browse.freeRomList(allocator, roms);

    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.view_mode = .horizontal_coverflow;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };

    _ = dispatch(&ctx, keyEvent(device.config.KEY_LEFT));
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);

    ctx.view_mode = .vertical_art;
    _ = dispatch(&ctx, keyEvent(device.config.KEY_LEFT));
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);
}

test "rom_browse: Up and Down do not navigate in horizontal coverflow" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    defer browse.freeRomList(allocator, roms);

    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.view_mode = .horizontal_coverflow;
    ctx.current_pos = 1.25;
    ctx.target_pos = 2.0;
    ctx.anim_start_pos = 1.0;
    ctx.anim_t = 0.4;
    ctx.animating = true;
    ctx.frame_deadline = 4321;
    ctx.marquee_start_ns = 8765;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 1,
        .roms = roms,
        .selected = 1,
        .scroll = 1,
        .is_recents = false,
    } };

    const selected = ctx.screen.rom_browse.selected;
    const scroll = ctx.screen.rom_browse.scroll;
    const current_pos = ctx.current_pos;
    const target_pos = ctx.target_pos;
    const anim_start_pos = ctx.anim_start_pos;
    const anim_t = ctx.anim_t;
    const animating = ctx.animating;
    const frame_deadline = ctx.frame_deadline;
    const marquee_start_ns = ctx.marquee_start_ns;

    for ([_]u16{ device.config.KEY_UP, device.config.KEY_DOWN }) |key| {
        try testing.expectEqual(@as(?Intent, null), dispatch(&ctx, keyEvent(key)));
        try testing.expectEqual(selected, ctx.screen.rom_browse.selected);
        try testing.expectEqual(scroll, ctx.screen.rom_browse.scroll);
        try testing.expectEqual(current_pos, ctx.current_pos);
        try testing.expectEqual(target_pos, ctx.target_pos);
        try testing.expectEqual(anim_start_pos, ctx.anim_start_pos);
        try testing.expectEqual(anim_t, ctx.anim_t);
        try testing.expectEqual(animating, ctx.animating);
        try testing.expectEqual(frame_deadline, ctx.frame_deadline);
        try testing.expectEqual(marquee_start_ns, ctx.marquee_start_ns);
    }
}

test "rom_browse: KEY_UP while animating snaps to target (D-03)" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };

    ctx.animating = true;
    ctx.current_pos = 1.0;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.frame_deadline = 1000;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);

    try testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.anim_t);
    try testing.expect(!ctx.animating);

    try testing.expectEqual(@as(i64, 1000), ctx.frame_deadline);
}

test "rom_browse: value==2 KEY_DOWN identical to value==1 (dispatch cannot distinguish kernel repeats)" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    defer browse.freeRomList(allocator, roms);

    var ctx_one = testCtx(&systems);
    defer ctx_one.deinit();
    ctx_one.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx_one.animating = false;
    ctx_one.current_pos = 0.0;
    const intent_one = dispatch(&ctx_one, keyEvent(device.config.KEY_DOWN));

    var ctx_two = testCtx(&systems);
    defer ctx_two.deinit();
    ctx_two.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx_two.animating = false;
    ctx_two.current_pos = 0.0;
    const repeat_ev = input_mod.InputEvent{
        .time_sec = 0,
        .time_usec = 0,
        .type = input_mod.EV_KEY,
        .code = device.config.KEY_DOWN,
        .value = 2,
    };
    const intent_two = dispatch(&ctx_two, repeat_ev);

    try testing.expect(intent_one == null);
    try testing.expect(intent_two == null);
    try testing.expectEqual(@as(usize, 1), ctx_one.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 1), ctx_two.screen.rom_browse.selected);
    try testing.expectEqual(ctx_one.target_pos, ctx_two.target_pos);
    try testing.expectEqual(ctx_one.anim_t, ctx_two.anim_t);
    try testing.expectEqual(ctx_one.anim_start_pos, ctx_two.anim_start_pos);
    try testing.expectEqual(ctx_one.animating, ctx_two.animating);
}

test "rom_browse: KEY_A emits explicit launch request" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.theme.accent = 0xffe94560;
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("Zelda.gb", intent.launch.explicit.rom_path);
    try testing.expect(intent.launch.explicit.autoload);

    try testing.expect(ctx.banner_msg == null);
}

test "save_browser: A load emits an explicit request" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.theme.accent = 0xffe94560;
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try makeSlots(allocator);
    slots[0].is_occupied = true;
    const save_screen = screen_mod.Screen{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
    } };
    ctx.applyIntent(.{ .push = save_screen });
    defer browse.freeRomList(allocator, roms);
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("Sonic.gb", intent.launch.explicit.rom_path);
    try testing.expect(intent.launch.explicit.autoload);
    try testing.expectEqual(@as(?u8, 1), intent.launch.explicit.manual_slot);
    try testing.expect(intent.launch.explicit.return_to_caller);
}

test "rom_browse: flat tagged root entries launch directly" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Game Boy (GB)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Game Boy (GB)/Sonic.gb",
        .data = "x",
    });

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const allocator = testing.allocator;
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const root_roms = try browse.buildRomList(allocator, std.testing.io, abs_buf[0..n], &systems, null);
    defer browse.freeRomList(allocator, root_roms);
    try testing.expectEqual(@as(usize, 1), root_roms.len);
    try testing.expect(!root_roms[0].is_bundle);

    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = root_roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    const enter = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    try testing.expect(enter == .launch);
    try testing.expectEqual(&systems[0], enter.launch.explicit.system);
    try testing.expect(std.mem.endsWith(u8, enter.launch.explicit.rom_path, "/Sonic.gb"));
    try testing.expect(enter.launch.explicit.autoload);
}

test "rom_browse: KEY_Y emits explicit request with Restore capture" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("Sonic.gb", intent.launch.explicit.rom_path);
    try testing.expect(!intent.launch.explicit.autoload);
    try testing.expect(intent.launch.explicit.capture_restore);
    try testing.expect(ctx.banner_msg == null);
}

test "rom_browse: KEY_A emits a bundle path launch request" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "/Roms/PSX/Final Fantasy.m3u", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    roms[0].is_bundle = true;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("/Roms/PSX/Final Fantasy.m3u", intent.launch.explicit.rom_path);
    try testing.expect(intent.launch.explicit.autoload);
}

test "rom_browse: KEY_B restores console_list" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = consoles,
        .console_selected = 1,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate == .console_list);
    try testing.expectEqual(@as(usize, 1), intent.navigate.console_list.selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.console_list.scroll);
    try testing.expectEqual(@as(usize, 2), intent.navigate.console_list.consoles.len);

    try testing.expect(!@hasField(Ctx, "art_cache"));

    defer browse.freeConsoleList(allocator, consoles);
}

test "rom_browse: KEY_X adds Restore before manual slots" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    test_runner.canned_slots_bitmap = (@as(u128, 1) << 99) | 0b101;
    test_runner.last_save_result = true;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_X)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .push);
    try testing.expect(intent.push == .save_browser);
    const slots = intent.push.save_browser.slots;
    try testing.expectEqual(@as(usize, 11), slots.len);
    try testing.expectEqual(@as(u8, 0), slots[0].slot_number);
    try testing.expect(slots[0].is_occupied);
    try testing.expect(slots[1].is_occupied);
    try testing.expect(!slots[2].is_occupied);
    try testing.expect(slots[3].is_occupied);
    try testing.expectEqual(@as(usize, 0), intent.push.save_browser.selected_slot);

    defer {
        allocator.free(intent.push.save_browser.slots);
        browse.freeRomList(allocator, intent.push.save_browser.caller.roms);
    }
}

test "system_settings: KEY_A drill-in reads themes (missing branch)" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 1);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .push);
    try testing.expect(intent.push == .theme_browser);
    try testing.expectEqual(screen_mod.ThemeLoadResult.missing, intent.push.theme_browser.load_result);
    try testing.expectEqual(@as(usize, 0), intent.push.theme_browser.themes.len);
}

test "system_settings: KEY_B emits pop" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 1);
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B));

    try testing.expect(intent != null);
    try testing.expect(intent.? == .pop);
    try testing.expect(ctx.screen == .system_settings);

    try testing.expect(!@hasField(Ctx, "art_cache"));
    defer browse.freeConsoleList(allocator, consoles);
}

test "theme_browser: KEY_UP/DOWN previews theme into ctx.theme" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Argon Dark", "Amber" }, 0xff12101a, 0xff9d7fe8, &.{ 0xff445566, 0xffe94560 });
    ctx.screen = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };
    ctx.theme.background = 0xdeadbeef;
    ctx.theme.foreground = 0xcafebabe;
    ctx.theme.accent = 0x11223344;
    osd.card_tile_ready = true;
    osd.ff_badge_tile_ready = true;
    osd.strip_tile_ready = true;
    osd.hints_card_tile_ready = true;
    osd.settings_card_tile_ready = true;

    const up_intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expect(up_intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.theme_browser.selected);
    try testing.expectEqual(@as(u32, 0xff12101a), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xff9d7fe8), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xff445566), ctx.theme.accent);
    try testing.expect(!osd.card_tile_ready);
    try testing.expect(!osd.ff_badge_tile_ready);
    try testing.expect(!osd.strip_tile_ready);
    try testing.expect(!osd.hints_card_tile_ready);
    try testing.expect(!osd.settings_card_tile_ready);

    osd.card_tile_ready = true;
    osd.ff_badge_tile_ready = true;
    osd.strip_tile_ready = true;
    osd.hints_card_tile_ready = true;
    osd.settings_card_tile_ready = true;
    const down_intent = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expect(down_intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.selected);
    try testing.expectEqual(@as(u32, 0xff12101a), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xff9d7fe8), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xffe94560), ctx.theme.accent);
    try testing.expect(!osd.card_tile_ready);
    try testing.expect(!osd.ff_badge_tile_ready);
    try testing.expect(!osd.strip_tile_ready);
    try testing.expect(!osd.hints_card_tile_ready);
    try testing.expect(!osd.settings_card_tile_ready);
}

test "theme_browser: KEY_A persists selection" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Argon Dark", "Amber" }, 0xff12101a, 0xff9d7fe8, &.{ 0xff445566, 0xffe94560 });
    ctx.screen = .{ .theme_browser = .{
        .selected = 0,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };
    ctx.current_theme_name = null;
    ctx.saved_theme = .{};
    osd.card_tile_ready = true;
    osd.ff_badge_tile_ready = true;
    osd.strip_tile_ready = true;
    osd.hints_card_tile_ready = true;
    osd.settings_card_tile_ready = true;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    defer allocator.free(ctx.current_theme_name.?);

    try testing.expect(intent == .pop);
    try testing.expectEqualStrings("Argon Dark", ctx.current_theme_name.?);
    try testing.expectEqual(@as(u32, 0xff12101a), ctx.saved_theme.background);
    try testing.expectEqual(@as(u32, 0xffc5a8ff), ctx.saved_theme.foreground);
    try testing.expectEqual(@as(u32, 0xffe14b58), ctx.saved_theme.accent);
    try testing.expect(!osd.card_tile_ready);
    try testing.expect(!osd.ff_badge_tile_ready);
    try testing.expect(!osd.strip_tile_ready);
    try testing.expect(!osd.hints_card_tile_ready);
    try testing.expect(!osd.settings_card_tile_ready);
}

test "theme_browser: KEY_B reverts saved theme" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Argon Dark", "Amber" }, 0xff12101a, 0xff9d7fe8, &.{ 0xff445566, 0xffe94560 });
    ctx.screen = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };

    ctx.theme = .{ .background = 0xff12101a, .foreground = 0xff9d7fe8, .accent = 0xffe94560 };
    ctx.saved_theme = .{ .background = 0xff111111, .foreground = 0xff222222, .accent = 0xff3366cc };
    osd.card_tile_ready = true;
    osd.ff_badge_tile_ready = true;
    osd.strip_tile_ready = true;
    osd.hints_card_tile_ready = true;
    osd.settings_card_tile_ready = true;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .pop);

    try testing.expectEqual(@as(u32, 0xff111111), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xff222222), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xff3366cc), ctx.theme.accent);
    try testing.expect(!osd.card_tile_ready);
    try testing.expect(!osd.ff_badge_tile_ready);
    try testing.expect(!osd.strip_tile_ready);
    try testing.expect(!osd.hints_card_tile_ready);
    try testing.expect(!osd.settings_card_tile_ready);
}

test "save_browser: KEY_LEFT/RIGHT start lerp and vertical keys are ignored" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const slots = try makeSlots(allocator);
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 1,
        .scroll = 0,
        .slots = slots,
    } };
    ctx.current_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.frame_deadline = 1000;

    const left_intent = dispatch(&ctx, keyEvent(device.config.KEY_LEFT));
    try testing.expect(left_intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.save_browser.selected_slot);
    try testing.expectEqual(@as(f32, 1.0), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expect(ctx.animating);
    try testing.expect(ctx.frame_deadline >= 1000);

    const right_intent = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));
    try testing.expect(right_intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.save_browser.selected_slot);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expectEqual(@as(usize, 1), ctx.screen.save_browser.selected_slot);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expectEqual(@as(usize, 1), ctx.screen.save_browser.selected_slot);
}

test "save_browser: KEY_RIGHT while animating snaps to target (D-03)" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const slots = try makeSlots(allocator);
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };

    ctx.animating = true;
    ctx.current_pos = 1.0;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.frame_deadline = 1000;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.save_browser.selected_slot);

    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.anim_t);
    try testing.expect(!ctx.animating);

    try testing.expectEqual(@as(i64, 1000), ctx.frame_deadline);
}

test "save_browser: KEY_Y saves manual slot" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try makeSlots(allocator);
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    test_runner.last_save_result = true;
    const save_epoch = screenshot.save_epoch;
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y));

    try testing.expect(intent == null);
    try testing.expect(ctx.screen.save_browser.slots[0].is_occupied);
    try testing.expectEqual(save_epoch +% 1, screenshot.save_epoch);

    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_Y failed save does not mark slot occupied" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try makeSlots(allocator);
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    test_runner.last_save_result = false;
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y));

    try testing.expect(intent == null);
    try testing.expect(!ctx.screen.save_browser.slots[0].is_occupied);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_X deletes slot" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try makeSlots(allocator);
    slots[0].is_occupied = true;
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_X));

    try testing.expect(intent == null);
    try testing.expect(!ctx.screen.save_browser.slots[0].is_occupied);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_A emits manual slot request" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try makeSlots(allocator);
    slots[0].is_occupied = true;
    const save_screen = screen_mod.Screen{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
    } };
    ctx.applyIntent(.{ .push = save_screen });
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("Sonic.gb", intent.launch.explicit.rom_path);
    try testing.expect(intent.launch.explicit.autoload);
    try testing.expectEqual(@as(?u8, 1), intent.launch.explicit.manual_slot);
    try testing.expect(intent.launch.explicit.capture_restore);
    try testing.expect(intent.launch.explicit.return_to_caller);
    try testing.expect(ctx.screen == .save_browser);
    try testing.expectEqual(@as(usize, 1), ctx.return_stack.items.len);

    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_A loads Restore without replacing it" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 0, .is_occupied = true, .is_restore = true };
    const save_screen = screen_mod.Screen{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
    } };
    ctx.applyIntent(.{ .push = save_screen });
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("Sonic.gb", intent.launch.explicit.rom_path);
    try testing.expectEqual(@as(?u8, 0), intent.launch.explicit.manual_slot);
    try testing.expect(!intent.launch.explicit.capture_restore);
    try testing.expect(intent.launch.explicit.return_to_caller);
    try testing.expect(ctx.screen == .save_browser);

    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_A does not load an empty slot" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try makeSlots(allocator);
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A));

    try testing.expect(intent == null);

    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_Y does not save into Restore" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 0, .is_occupied = false, .is_restore = true };
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    test_runner.last_save_result = true;

    _ = dispatch(&ctx, keyEvent(device.config.KEY_Y));

    try testing.expect(!ctx.screen.save_browser.slots[0].is_occupied);

    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_X does not delete Restore" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 0, .is_occupied = true, .is_restore = true };
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };

    _ = dispatch(&ctx, keyEvent(device.config.KEY_X));

    try testing.expect(ctx.screen.save_browser.slots[0].is_occupied);

    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_A emits bundle request and stays in save_browser" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"/Roms/PSX/Final Fantasy.m3u"});
    const slots = try makeSlots(allocator);
    roms[0].is_bundle = true;
    slots[0].is_occupied = true;
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    try testing.expect(intent == .launch);
    try testing.expectEqualStrings("/Roms/PSX/Final Fantasy.m3u", intent.launch.explicit.rom_path);
    try testing.expect(intent.launch.explicit.autoload);
    try testing.expect(ctx.screen == .save_browser);

    defer browse.freeRomList(allocator, roms);
}

test "save_browser: KEY_B emits pop and preserves caller with teardown" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    const slots = try makeSlots(allocator);
    const save_screen = screen_mod.Screen{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 1.0,
            .target_pos = 1.0,
            .animating = true,
        },
        .selected_slot = 2,
        .scroll = 0,
        .slots = slots,
    } };
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];
    ctx.current_pos = 1.0;
    ctx.target_pos = 1.0;
    ctx.animating = true;
    ctx.applyIntent(.{ .push = save_screen });

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .pop);
    ctx.applyIntent(intent);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
    try testing.expect(ctx.animating);

    defer browse.freeRomList(allocator, roms);
}

test "global Menu resumes the latest autosave from every launcher screen" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeResumableAutosave(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const screens = [_]screen_mod.Screen{
        .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
        .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .selected = 0,
            .scroll = 0,
        } },
        .{ .system_settings = .{ .selected = 0, .scroll = 0 } },
        .{ .theme_browser = .{
            .selected = 0,
            .scroll = 0,
            .themes = &.{},
            .load_result = .missing,
        } },
        .{ .save_browser = .{
            .caller = undefined,
            .selected_slot = 0,
            .scroll = 0,
            .slots = &.{},
        } },
    };

    for (screens) |initial_screen| {
        var ctx = testCtx(&systems);
        defer ctx.deinit();
        try installResumableAutosave(&ctx, testing.allocator, fixture);
        ctx.screen = initial_screen;
        try expectLatestResume(&ctx, fixture.rom_path);
    }
}

test "global Menu is a silent no-op without an autosave identity" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];
    ctx.banner_msg = "preserved";

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_MENU));

    try testing.expect(intent == null);
    try testing.expect(ctx.screen == .console_list);
    try testing.expect(ctx.return_stack.items.len == 0);
    try testing.expectEqualStrings("preserved", ctx.banner_msg.?);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
}

test "global Menu rejects malformed or stale autosave identities silently" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeResumableAutosave(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];
    ctx.banner_msg = "preserved";

    ctx.latest_autosave = .{
        .system_tag = try testing.allocator.dupe(u8, "GB\n"),
        .rom_path = try testing.allocator.dupe(u8, fixture.rom_path),
    };
    try testing.expect(dispatch(&ctx, keyEvent(device.config.KEY_MENU)) == null);
    try testing.expect(ctx.return_stack.items.len == 0);
    try testing.expectEqualStrings("preserved", ctx.banner_msg.?);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
}

test "global Menu rejects a missing autosave state silently" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeResumableAutosave(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    try installResumableAutosave(&ctx, testing.allocator, fixture);
    const missing_root = try std.fmt.allocPrint(testing.allocator, "{s}/missing", .{fixture.state_root});
    defer testing.allocator.free(missing_root);
    ctx.autosave_state_path = missing_root;
    ctx.banner_msg = "preserved";
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_MENU));

    try testing.expect(intent == null);
    try testing.expect(ctx.return_stack.items.len == 0);
    try testing.expectEqualStrings("preserved", ctx.banner_msg.?);
}

test "global Select pushes settings from every non-settings screen" {
    const screens = [_]screen_mod.Screen{
        .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
        .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .selected = 0,
            .scroll = 0,
        } },
        .{ .theme_browser = .{
            .selected = 0,
            .scroll = 0,
            .themes = &.{},
            .load_result = .empty,
        } },
        .{ .save_browser = .{
            .caller = undefined,
            .selected_slot = 0,
            .scroll = 0,
            .slots = &.{},
        } },
    };

    for (screens) |initial_screen| {
        var ctx = testCtx(&.{});
        defer ctx.deinit();
        ctx.screen = initial_screen;
        const before = std.meta.activeTag(ctx.screen);

        const intent = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
        try testing.expect(intent == .push);
        try testing.expect(intent.push == .system_settings);
        try testing.expectEqual(@as(usize, 0), intent.push.system_settings.selected);
        try testing.expectEqual(@as(usize, 0), intent.push.system_settings.scroll);
        try testing.expectEqual(before, std.meta.activeTag(ctx.screen));

        ctx.applyIntent(intent);
        try testing.expect(ctx.screen == .system_settings);
        try testing.expectEqual(@as(usize, 1), ctx.return_stack.items.len);

        const back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
        try testing.expect(back == .pop);
        ctx.applyIntent(back);
        try testing.expectEqual(before, std.meta.activeTag(ctx.screen));
    }
}

test "global Select is inert while system settings is active" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_SELECT));

    try testing.expect(intent == null);
    try testing.expect(ctx.screen == .system_settings);
    try testing.expect(ctx.return_stack.items.len == 0);
}

test "global Select and Back restore the exact ROM browser frame" {
    const allocator = testing.allocator;
    var system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &system, &.{ "Sonic.gb", "Zelda.gb" });
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 2,
        .console_scroll = 1,
        .roms = roms,
        .roms_owned = true,
        .selected = 1,
        .scroll = 1,
        .is_recents = true,
    } };
    ctx.marquee_start_ns = 11;
    ctx.current_pos = 1.5;
    ctx.target_pos = 2.5;
    ctx.anim_t = 0.25;
    ctx.anim_start_pos = 0.5;
    ctx.animating = true;

    const select = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(select);
    const back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(back);

    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.roms_owned);
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.console_selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.console_scroll);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.scroll);
    try testing.expect(ctx.screen.rom_browse.is_recents);
    try testing.expectEqual(@as(i64, 11), ctx.marquee_start_ns);
    try testing.expectEqual(@as(f32, 1.5), ctx.current_pos);
    try testing.expectEqual(@as(f32, 2.5), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.25), ctx.anim_t);
    try testing.expectEqual(@as(f32, 0.5), ctx.anim_start_pos);
    try testing.expect(ctx.animating);
}

test "settings to theme uses nested stack restoration" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.theme = .{ .background = 0xff101010, .foreground = 0xffeeeeee, .accent = 0xffe94560 };
    ctx.screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } };

    const enter_settings = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(enter_settings);
    const enter_theme = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    try testing.expect(enter_theme == .push);
    try testing.expect(enter_theme.push == .theme_browser);
    try testing.expectEqual(screen_mod.ThemeLoadResult.missing, enter_theme.push.theme_browser.load_result);
    try testing.expect(!enter_theme.push.theme_browser.themes_owned);
    try testing.expectEqual(ctx.theme.background, ctx.saved_theme.background);
    try testing.expectEqual(ctx.theme.foreground, ctx.saved_theme.foreground);
    try testing.expectEqual(ctx.theme.accent, ctx.saved_theme.accent);
    ctx.applyIntent(enter_theme);
    try testing.expectEqual(@as(usize, 2), ctx.return_stack.items.len);

    const leave_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave_theme);
    try testing.expect(ctx.screen == .system_settings);
    const leave_settings = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave_settings);
    try testing.expect(ctx.screen == .console_list);
}

test "theme Select detour preserves preview and nested theme payload" {
    const allocator = testing.allocator;
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0 } };
    const themes = try makeThemes(allocator, &.{ "Dark", "Light" }, 0xff101010, 0xffeeeeee, &.{ 0xffe94560, 0xff0099cc });
    ctx.theme = .{ .background = 0xffeeeeee, .foreground = 0xff101010, .accent = 0xff0099cc };
    ctx.saved_theme = .{ .background = 0xff101010, .foreground = 0xffeeeeee, .accent = 0xffe94560 };
    ctx.applyIntent(.{ .push = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 1,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } } });

    const detour = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(detour);
    const detour_back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(detour_back);
    try testing.expect(ctx.screen == .theme_browser);
    try testing.expect(ctx.screen.theme_browser.themes.ptr == themes.ptr);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.scroll);
    try testing.expectEqual(@as(u32, 0xffeeeeee), ctx.theme.background);

    const leave_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave_theme);
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(@as(u32, 0xff101010), ctx.theme.background);
    try testing.expectEqual(@as(u32, 0xffeeeeee), ctx.theme.foreground);
    try testing.expectEqual(@as(u32, 0xffe94560), ctx.theme.accent);
}

test "nested theme detour restores each cancellation snapshot" {
    const allocator = testing.allocator;
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    const themes = try makeThemes(allocator, &.{ "Dark", "Light" }, 0xff101010, 0xffeeeeee, &.{ 0xffe94560, 0xff0099cc });
    ctx.theme = .{ .background = 0xffeeeeee, .foreground = 0xff101010, .accent = 0xff0099cc };
    const outer_preview = ctx.theme;
    ctx.saved_theme = .{ .background = 0xff111111, .foreground = 0xff222222, .accent = 0xff333333 };
    const original = ctx.saved_theme;
    ctx.screen = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 1,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } };

    const open_settings = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
    ctx.applyIntent(open_settings);
    try testing.expect(ctx.screen == .system_settings);

    const open_inner_theme = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    ctx.applyIntent(open_inner_theme);
    try testing.expect(ctx.screen == .theme_browser);

    const close_inner_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(close_inner_theme);
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(outer_preview, ctx.theme);

    const close_inner_settings = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(close_inner_settings);
    try testing.expect(ctx.screen == .theme_browser);
    try testing.expectEqual(original, ctx.saved_theme);

    const close_outer_theme = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(close_outer_theme);
    try testing.expectEqual(original, ctx.theme);
    try testing.expectEqual(@as(usize, 0), ctx.return_stack.items.len);
}

test "ROM browser Save States push retains owned ROM lists" {
    const allocator = testing.allocator;
    var system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &system, &.{"Sonic.gb"});
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .roms_owned = true,
        .selected = 0,
        .scroll = 0,
    } };

    const enter = dispatch(&ctx, keyEvent(device.config.KEY_X)) orelse return error.ExpectedIntent;
    try testing.expect(enter == .push);
    try testing.expectEqual(@as(usize, 0), enter.push.save_browser.selected_slot);
    try testing.expectEqual(@as(usize, 11), enter.push.save_browser.slots.len);
    try testing.expect(enter.push.save_browser.slots[0].is_restore);
    ctx.applyIntent(enter);
    try testing.expectEqual(@as(usize, 0), ctx.screen.save_browser.selected_slot);
    try testing.expectEqual(@as(usize, 11), ctx.screen.save_browser.slots.len);
    try testing.expect(ctx.screen.save_browser.slots[0].is_restore);
    try testing.expect(ctx.return_stack.items[0].screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.return_stack.items[0].screen.rom_browse.roms_owned);
    try testing.expect(ctx.screen.save_browser.caller.roms.ptr == roms.ptr);
    const leave = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.roms_owned);
}

test "ROM browser bundle navigation transfers list ownership" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Game Boy (GB)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Game Boy (GB)/Sonic.gb",
        .data = "rom",
    });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);

    var system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(testing.allocator, &system, &.{"Game Boy (GB)"});
    var roms_owned_by_ctx = false;
    errdefer if (!roms_owned_by_ctx) browse.freeRomList(testing.allocator, roms);
    const bundle_path = try std.fmt.allocPrint(testing.allocator, "{s}/Game Boy (GB)", .{root_buf[0..root_len]});
    var bundle_path_owned = true;
    errdefer if (bundle_path_owned) testing.allocator.free(bundle_path);
    testing.allocator.free(roms[0].file_path);
    roms[0].file_path = bundle_path;
    bundle_path_owned = false;
    roms[0].is_bundle = true;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .roms_owned = true,
        .selected = 0,
        .scroll = 0,
    } };
    roms_owned_by_ctx = true;

    const enter = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    ctx.applyIntent(enter);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.roms_owned);
    try testing.expect(ctx.screen.rom_browse.root_roms.?.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.root_roms_owned);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.roms.len);
    try testing.expectEqualStrings("Sonic", ctx.screen.rom_browse.roms[0].display_name);

    const leave = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.roms_owned);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
}

test "Save States actions do not clear the shared background" {
    const allocator = testing.allocator;
    var system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &system, &.{"Sonic.gb"});
    defer browse.freeRomList(allocator, roms);
    const slots = try makeSlots(allocator);
    slots[0].is_occupied = true;
    ctx.screen = .{ .save_browser = .{
        .caller = .{
            .screen = .rom_browse,
            .consoles = &.{},
            .selected = 0,
            .scroll = 0,
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .current_pos = 0,
            .target_pos = 0,
            .animating = false,
        },
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];
    test_runner.last_save_result = true;

    _ = dispatch(&ctx, keyEvent(device.config.KEY_A));
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_X));
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
    const back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    try testing.expect(back == .pop);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
}
