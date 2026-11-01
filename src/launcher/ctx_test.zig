//! Exercises ctx behavior and regression cases.

const subject = @import("ctx.zig");
const refreshLatestAutosaveAt = subject.TestAccess.refreshLatestAutosaveAt;
const Ctx = subject.Ctx;
const argon_mod = subject.TestAccess.argon_mod;
const autosave = subject.TestAccess.autosave;
const browse_mod = subject.TestAccess.browse_mod;
const device = subject.TestAccess.device;
const input_map = subject.TestAccess.input_map;
const osd = subject.TestAccess.osd;
const screen_mod = subject.TestAccess.screen_mod;
const std = @import("std");

const toml = @import("toml");

test "Ctx normalizes an invalid saved UI scale to device default" {
    var ctx = Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .ui_scale = 255,
        .theme = .{},
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .system_settings = .{ .selected = 2, .scroll = 0 } },
    });
    defer ctx.deinit();
    try std.testing.expectEqual(device.config.default_ui_scale, ctx.ui_scale);
}

const testing = @import("std").testing;

fn initTestCtx(allocator: std.mem.Allocator, systems: []const argon_mod.System, autosave_state_path: []const u8) Ctx {
    return Ctx.init(.{
        .allocator = allocator,
        .io = testing.io,
        .in_fd_int = 0,
        .systems = systems,
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .recents_path = "",
        .autosave_state_path = autosave_state_path,
        .screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
    });
}

fn testCtx(systems: []const argon_mod.System) Ctx {
    return initTestCtx(testing.allocator, systems, "");
}

fn testSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

const AutosaveFixture = struct {
    allocator: std.mem.Allocator,
    record_path: []u8,
    rom_path: []u8,
    state_root: []u8,

    fn deinit(self: *AutosaveFixture) void {
        self.allocator.free(self.record_path);
        self.allocator.free(self.rom_path);
        self.allocator.free(self.state_root);
    }
};

fn makeAutosaveFixture(allocator: std.mem.Allocator, tmp: anytype) !AutosaveFixture {
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "Roms/GB");
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/GB/Metroid.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "states/GB");
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "states/GB/Metroid.auto", .data = "state" });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const record_path = try std.fmt.allocPrint(allocator, "{s}/last_autosave", .{root});
    errdefer allocator.free(record_path);
    const rom_path = try std.fmt.allocPrint(allocator, "{s}/Roms/GB/Metroid.gb", .{root});
    errdefer allocator.free(rom_path);
    const state_root = try std.fmt.allocPrint(allocator, "{s}/states", .{root});
    errdefer allocator.free(state_root);

    if (!autosave.writeRecord(testing.io, record_path, .{ .system_tag = "GB", .rom_path = rom_path })) return error.WriteFailed;
    return .{ .allocator = allocator, .record_path = record_path, .rom_path = rom_path, .state_root = state_root };
}

fn ownedRomList(allocator: std.mem.Allocator, system: *const argon_mod.System, name: []const u8, path: []const u8) ![]browse_mod.RomEntry {
    const display_name = try allocator.dupe(u8, name);
    errdefer allocator.free(display_name);
    const file_path = try allocator.dupe(u8, path);
    errdefer allocator.free(file_path);
    const roms = try allocator.alloc(browse_mod.RomEntry, 1);
    roms[0] = .{ .display_name = display_name, .file_path = file_path, .system = system, .is_bundle = false };
    return roms;
}

fn ownedThemes(allocator: std.mem.Allocator) ![]toml.Theme {
    const themes = try allocator.alloc(toml.Theme, 2);
    errdefer allocator.free(themes);
    themes[0] = .{
        .name = try allocator.dupe(u8, "Dark"),
        .background = 0xff101010,
        .foreground = 0xffeeeeee,
        .accent = 0xffe94560,
    };
    errdefer allocator.free(themes[0].name);
    themes[1] = .{
        .name = try allocator.dupe(u8, "Light"),
        .background = 0xffeeeeee,
        .foreground = 0xff101010,
        .accent = 0xff0099cc,
    };
    return themes;
}

test "startLerp: sets anim fields and re-arms deadline" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.current_pos = 5.0;
    ctx.target_pos = 99.0;
    ctx.anim_t = 0.7;
    ctx.animating = false;
    ctx.frame_deadline = 1000;

    ctx.startLerp(3);

    try testing.expectEqual(@as(f32, 5.0), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 3.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.anim_t);
    try testing.expect(ctx.animating);

    try testing.expect(ctx.frame_deadline >= 1000);
}

test "startLerp: target 0 from non-zero position" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.current_pos = 2.5;
    ctx.animating = false;

    ctx.startLerp(0);

    try testing.expectEqual(@as(f32, 2.5), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.anim_t);
    try testing.expect(ctx.animating);
}

test "snapTo: repeated selection changes preserve position and retarget animation" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.animating = true;
    ctx.current_pos = 1.5;
    ctx.target_pos = 2.0;
    ctx.anim_t = 0.7;
    ctx.frame_deadline = 1000;

    for ([_]usize{ 3, 4, 0 }) |target| {
        ctx.snapTo(target);

        try testing.expectEqual(@as(f32, 1.5), ctx.current_pos);
        try testing.expectEqual(ctx.current_pos, ctx.anim_start_pos);
        try testing.expectEqual(@as(f32, @floatFromInt(target)), ctx.target_pos);
        try testing.expectEqual(@as(f32, 0.0), ctx.anim_t);
        try testing.expect(ctx.animating);
        try testing.expect(ctx.frame_deadline >= 1000);
    }
}

test "settleTo: aligns active lerp with the selected item" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    ctx.current_pos = 0.6;
    ctx.target_pos = 1.0;
    ctx.anim_start_pos = 0.0;
    ctx.anim_t = 0.5;
    ctx.animating = true;

    ctx.settleTo(1);

    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.anim_t);
    try testing.expect(!ctx.animating);
}

test "selectGame matches a canonical playlist identity to its bundle entry" {
    var system = testSystem();
    var roms = [_]browse_mod.RomEntry{
        .{ .display_name = @constCast("Other"), .file_path = @constCast("/Roms/Other"), .system = &system, .is_bundle = true },
        .{ .display_name = @constCast("Disc Collection"), .file_path = @constCast("/Roms/Disc Collection"), .system = &system, .is_bundle = true },
    };
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx.current_pos = 0.5;
    ctx.animating = true;

    ctx.selectGame(.{ .system_tag = "GB", .rom_path = "/Roms/Disc Collection/Disc One.m3u" });

    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.scroll);
    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expect(!ctx.animating);
}

test "snapTo: idle press delegates to startLerp" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.current_pos = 5.0;
    ctx.target_pos = 99.0;
    ctx.anim_t = 0.7;
    ctx.animating = false;
    ctx.frame_deadline = 1000;

    ctx.snapTo(3);

    try testing.expectEqual(@as(f32, 5.0), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 3.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.anim_t);
    try testing.expect(ctx.animating);

    try testing.expect(ctx.frame_deadline >= 1000);
}

test "noteMarquee: stamps a non-zero monotonic timestamp" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.marquee_start_ns = 0;

    ctx.noteMarquee();

    try testing.expect(ctx.marquee_start_ns > 0);
}

test "Ctx init preserves the injected autosave state root" {
    var ctx = initTestCtx(testing.allocator, &.{}, "/tmp/autosaves");
    defer ctx.deinit();

    try testing.expectEqualStrings("/tmp/autosaves", ctx.autosave_state_path);
}

test "Ctx init preserves the boot button layout and settles the selected row" {
    var ctx = Ctx.init(.{
        .allocator = testing.allocator,
        .io = testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .button_layout = .playstation,
        .screen = .{ .system_settings = .{ .selected = 1, .scroll = 0 } },
    });
    defer ctx.deinit();

    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.saved_button_layout);
    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expect(!ctx.animating);
}

test "Ctx BootArgs defaults autosave validation to the device state root" {
    var ctx = Ctx.init(.{
        .allocator = testing.allocator,
        .io = testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
    });
    defer ctx.deinit();

    try testing.expectEqualStrings(device.savestates_path, ctx.autosave_state_path);
}

test "Ctx refresh loads and exposes the owned latest autosave identity" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeAutosaveFixture(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = initTestCtx(testing.allocator, &systems, fixture.state_root);
    defer ctx.deinit();

    refreshLatestAutosaveAt(&ctx, fixture.record_path);

    const identity = ctx.latestAutosave() orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("GB", identity.system_tag);
    try testing.expectEqualStrings(fixture.rom_path, identity.rom_path);
}

test "Ctx refresh clears an identity after a definitive invalid record" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeAutosaveFixture(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = initTestCtx(testing.allocator, &systems, fixture.state_root);
    defer ctx.deinit();
    refreshLatestAutosaveAt(&ctx, fixture.record_path);
    try testing.expect(ctx.latestAutosave() != null);

    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "last_autosave", .data = "invalid\n" });
    refreshLatestAutosaveAt(&ctx, fixture.record_path);

    try testing.expect(ctx.latestAutosave() == null);
}

test "Ctx refresh retains the current identity when replacement allocation fails" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeAutosaveFixture(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = initTestCtx(testing.allocator, &systems, fixture.state_root);
    defer ctx.deinit();
    refreshLatestAutosaveAt(&ctx, fixture.record_path);
    const old_identity = ctx.latestAutosave() orelse return error.TestUnexpectedResult;
    const old_rom_path = old_identity.rom_path;

    var failing_state = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const normal_allocator = ctx.allocator;
    ctx.allocator = failing_state.allocator();
    refreshLatestAutosaveAt(&ctx, fixture.record_path);
    ctx.allocator = normal_allocator;

    const retained = ctx.latestAutosave() orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings(old_rom_path, retained.rom_path);
}

test "Ctx refresh retains the current identity when the record read fails" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeAutosaveFixture(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = initTestCtx(testing.allocator, &systems, fixture.state_root);
    defer ctx.deinit();
    refreshLatestAutosaveAt(&ctx, fixture.record_path);
    const old_identity = ctx.latestAutosave() orelse return error.TestUnexpectedResult;
    const old_rom_path = old_identity.rom_path;

    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "broken_record");
    var broken_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(testing.io, &broken_path_buf);
    const broken_path = try std.fmt.allocPrint(testing.allocator, "{s}/broken_record", .{broken_path_buf[0..root_len]});
    defer testing.allocator.free(broken_path);
    refreshLatestAutosaveAt(&ctx, broken_path);

    const retained = ctx.latestAutosave() orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings(old_rom_path, retained.rom_path);
}

test "Ctx deinit releases its owned autosave identity" {
    const allocator = testing.allocator;
    var ctx = testCtx(&.{});
    ctx.latest_autosave = .{
        .system_tag = try allocator.dupe(u8, "GB"),
        .rom_path = try allocator.dupe(u8, "/Roms/Game.gb"),
    };

    ctx.deinit();
}

test "push and pop restore nested payloads and every navigation field" {
    const allocator = testing.allocator;
    var system = testSystem();
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    const roms = try ownedRomList(allocator, &system, "Sonic", "/Roms/Sonic.gb");
    const root_roms = try ownedRomList(allocator, &system, "Root", "/Roms/Root.gb");
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 4,
        .console_scroll = 3,
        .roms = roms,
        .roms_owned = true,
        .selected = 2,
        .scroll = 1,
        .is_recents = true,
        .root_roms = root_roms,
        .root_roms_owned = true,
        .root_selected = 6,
        .root_scroll = 5,
    } };
    ctx.marquee_start_ns = 11;
    ctx.current_pos = 2.5;
    ctx.target_pos = 7.5;
    ctx.anim_t = 0.25;
    ctx.anim_start_pos = 1.5;
    ctx.animating = true;
    ctx.frame_deadline = 99;

    ctx.applyIntent(.{ .push = .{ .system_settings = .{ .selected = 3, .scroll = 2 } } });
    try testing.expectEqual(@as(usize, 1), ctx.return_stack.items.len);
    try testing.expect(ctx.return_stack.items[0].screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.return_stack.items[0].screen.rom_browse.root_roms.?.ptr == root_roms.ptr);
    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(@as(usize, 3), ctx.screen.system_settings.selected);
    try testing.expectEqual(@as(usize, 2), ctx.screen.system_settings.scroll);
    try testing.expectEqual(@as(f32, 3.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 3.0), ctx.target_pos);
    try testing.expect(!ctx.animating);

    ctx.marquee_start_ns = 22;
    ctx.current_pos = 4.5;
    ctx.target_pos = 5.5;
    ctx.anim_t = 0.75;
    ctx.anim_start_pos = 3.5;
    ctx.animating = false;
    ctx.frame_deadline = 199;

    const themes = try ownedThemes(allocator);
    ctx.applyIntent(.{ .push = .{ .theme_browser = .{
        .selected = 1,
        .scroll = 1,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } } });
    try testing.expectEqual(@as(usize, 2), ctx.return_stack.items.len);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.theme_browser.scroll);
    try testing.expect(ctx.screen.theme_browser.themes.ptr == themes.ptr);
    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expect(!ctx.animating);

    ctx.marquee_start_ns = 33;
    ctx.current_pos = 8.5;
    ctx.target_pos = 9.5;
    ctx.anim_t = 0.5;
    ctx.anim_start_pos = 7.5;
    ctx.animating = true;
    ctx.frame_deadline = 299;
    ctx.applyIntent(.pop);

    try testing.expect(ctx.screen == .system_settings);
    try testing.expectEqual(@as(usize, 3), ctx.screen.system_settings.selected);
    try testing.expectEqual(@as(usize, 2), ctx.screen.system_settings.scroll);
    try testing.expectEqual(@as(i64, 22), ctx.marquee_start_ns);
    try testing.expectEqual(@as(f32, 4.5), ctx.current_pos);
    try testing.expectEqual(@as(f32, 5.5), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.75), ctx.anim_t);
    try testing.expectEqual(@as(f32, 3.5), ctx.anim_start_pos);
    try testing.expect(!ctx.animating);
    try testing.expectEqual(@as(i64, 199), ctx.frame_deadline);

    ctx.applyIntent(.pop);

    try testing.expect(ctx.return_stack.items.len == 0);
    try testing.expect(ctx.screen == .rom_browse);
    try testing.expectEqual(@as(usize, 4), ctx.screen.rom_browse.console_selected);
    try testing.expectEqual(@as(usize, 3), ctx.screen.rom_browse.console_scroll);
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.scroll);
    try testing.expect(ctx.screen.rom_browse.is_recents);
    try testing.expect(ctx.screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expect(ctx.screen.rom_browse.root_roms.?.ptr == root_roms.ptr);
    try testing.expectEqual(@as(usize, 6), ctx.screen.rom_browse.root_selected);
    try testing.expectEqual(@as(usize, 5), ctx.screen.rom_browse.root_scroll);
    try testing.expectEqual(@as(i64, 11), ctx.marquee_start_ns);
    try testing.expectEqual(@as(f32, 2.5), ctx.current_pos);
    try testing.expectEqual(@as(f32, 7.5), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.25), ctx.anim_t);
    try testing.expectEqual(@as(f32, 1.5), ctx.anim_start_pos);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(i64, 99), ctx.frame_deadline);
}

test "navigate discards owned payloads without freeing borrowed boot lists" {
    const allocator = testing.allocator;
    var system = testSystem();
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    const owned_roms = try ownedRomList(allocator, &system, "Owned", "/Roms/Owned.gb");
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = owned_roms,
        .roms_owned = true,
        .selected = 0,
        .scroll = 0,
    } };
    const themes = try ownedThemes(allocator);
    ctx.applyIntent(.{ .navigate = .{ .theme_browser = .{
        .selected = 0,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } } });
    try testing.expect(ctx.screen == .theme_browser);

    const boot_roms = try ownedRomList(allocator, &system, "Boot", "/Roms/Boot.gb");
    ctx.applyIntent(.{ .navigate = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = boot_roms,
        .roms_owned = false,
        .selected = 0,
        .scroll = 0,
    } } });
    try testing.expect(ctx.screen.rom_browse.roms.ptr == boot_roms.ptr);
    browse_mod.freeRomList(allocator, boot_roms);
}

test "push failure deinitializes the rejected owned screen" {
    var failing_state = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const failing_allocator = failing_state.allocator();
    var ctx = initTestCtx(failing_allocator, &.{}, "");
    defer ctx.deinit();

    const themes = try ownedThemes(testing.allocator);
    ctx.pushScreen(.{ .theme_browser = .{
        .selected = 0,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } });

    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(usize, 0), ctx.return_stack.items.len);
}

test "empty pop leaves the active screen and navigation state unchanged" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.marquee_start_ns = 44;
    ctx.current_pos = 1.25;
    ctx.target_pos = 2.25;
    ctx.anim_t = 0.5;
    ctx.anim_start_pos = 0.75;
    ctx.animating = true;
    ctx.frame_deadline = 404;

    ctx.applyIntent(.pop);

    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(i64, 44), ctx.marquee_start_ns);
    try testing.expectEqual(@as(f32, 1.25), ctx.current_pos);
    try testing.expectEqual(@as(f32, 2.25), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.5), ctx.anim_t);
    try testing.expectEqual(@as(f32, 0.75), ctx.anim_start_pos);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(i64, 404), ctx.frame_deadline);
}

test "deinit releases active and stacked owned screens" {
    const allocator = testing.allocator;
    var system = testSystem();
    var ctx = testCtx(&.{});
    errdefer ctx.deinit();

    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = try ownedRomList(allocator, &system, "Active", "/Roms/Active.gb"),
        .roms_owned = true,
        .selected = 0,
        .scroll = 0,
    } };
    const themes = try ownedThemes(allocator);
    ctx.pushScreen(.{ .theme_browser = .{
        .selected = 0,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } });

    ctx.deinit();
}

test "applyIntent: navigate swaps screen and re-arms deadline" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.frame_deadline = 1000;

    const ready = screen_mod.Screen{ .console_list = .{ .consoles = &.{}, .selected = 3, .scroll = 1 } };
    ctx.applyIntent(.{ .navigate = ready });

    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(usize, 3), ctx.screen.console_list.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.scroll);
    try testing.expectEqual(@as(f32, 3.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 3.0), ctx.target_pos);
    try testing.expect(!ctx.animating);

    try testing.expect(ctx.frame_deadline >= 1000);
}

test "applyIntent: launch re-arms OSD from cached control values" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    osd.resetAnimState();
    osd.get().active_osd = .volume;
    osd.get().anim_state = .visible;
    osd.get().anim_t = 0.8;
    osd.get().anim_start_ns = 1000;
    osd.get().hide_at_ns = 5000;
    osd.get().osd_level_cache = 75;
    osd.get().disc_num_cache = 2;

    ctx.osd_last_read = 42;
    ctx.brt_osd_last_read = 42;
    ctx.applyIntent(.{ .launch = .{ .autosave = .{ .system_tag = "GB", .rom_path = "x" } } });

    try testing.expectEqual(osd.OsdType.none, osd.get().active_osd);
    try testing.expectEqual(osd.OsdAnimState.idle, osd.get().anim_state);
    try testing.expectEqual(@as(f32, 0.0), osd.get().anim_t);
    try testing.expectEqual(@as(i64, 0), osd.get().anim_start_ns);
    try testing.expectEqual(@as(i64, 0), osd.get().hide_at_ns);
    try testing.expectEqual(@as(u8, 0), osd.get().osd_level_cache);
    try testing.expectEqual(@as(u8, 0), osd.get().disc_num_cache);

    try testing.expectEqual(@as(u8, 42), ctx.osd_last_read);
    try testing.expectEqual(@as(u8, 42), ctx.brt_osd_last_read);
}

test "launch context does not read control files while resetting OSD" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.osd_last_read = 73;
    ctx.brt_osd_last_read = 41;

    ctx.beginLaunch();

    try testing.expectEqual(@as(u8, 73), ctx.osd_last_read);
    try testing.expectEqual(@as(u8, 41), ctx.brt_osd_last_read);
}

test "applyIntent: refresh is a no-op" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.frame_deadline = 1000;

    ctx.applyIntent(.refresh);

    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(i64, 1000), ctx.frame_deadline);
}

test "applyIntent: null intent is a no-op" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.frame_deadline = 1000;

    ctx.applyIntent(null);

    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(i64, 1000), ctx.frame_deadline);
}

test "applyIntent: launch refreshes recents_roms from fixture" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/GB (Game Boy)/Sonic.gb", .data = "x" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const recents_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/recents", .{abs_buf[0..n]});
    defer std.testing.allocator.free(recents_path);
    const file_content = try std.fmt.allocPrint(std.testing.allocator, "GB\t{s}/Roms/GB (Game Boy)/Sonic.gb\n", .{abs_buf[0..n]});
    defer std.testing.allocator.free(file_content);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "recents", .data = file_content });

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.recents_path = recents_path;

    ctx.applyIntent(.{ .launch = .{ .autosave = .{ .system_tag = "GB", .rom_path = "x" } } });

    try testing.expectEqual(@as(usize, 1), ctx.recents_roms.len);
    try testing.expect(std.mem.endsWith(u8, ctx.recents_roms[0].file_path, "Sonic.gb"));
    try testing.expectEqualStrings("GB", ctx.recents_roms[0].system.tag);
}

test "settling a resumed selection resets vertical cover state" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.view_mode = .vertical_coverflow;
    ctx.cover_transition.retarget(2);
    ctx.cover_transition.sample(0.5);
    ctx.settleTo(7);
    try std.testing.expect(ctx.cover_transition.cards[0] == null);
    try std.testing.expectEqual(@as(usize, 7), ctx.cover_transition.cards[1].?.index);
    try std.testing.expectEqual(@as(f32, 0), ctx.cover_transition.cards[1].?.position);
    try std.testing.expectEqual(@as(f32, 1), ctx.cover_transition.cards[1].?.opacity);
}

test "ThemeName set and slice round-trip" {
    var name: subject.ThemeName = .{};
    try name.set("Midnight");
    try std.testing.expectEqualStrings("Midnight", name.slice().?);
}

test "ThemeName empty slice is null" {
    const name: subject.ThemeName = .{};
    try std.testing.expect(name.slice() == null);
}

test "ThemeName at limit" {
    var name: subject.ThemeName = .{};
    const long = "x" ** subject.max_theme_name;
    try name.set(long);
    try std.testing.expectEqualStrings(long, name.slice().?);
}

test "ThemeName accepts a 100 byte name" {
    var name: subject.ThemeName = .{};
    const mid = "y" ** 100;
    try name.set(mid);
    try std.testing.expectEqualStrings(mid, name.slice().?);
}

test "ThemeName over limit keeps previous" {
    var name: subject.ThemeName = .{};
    try name.set("A");
    const too_long = "x" ** (subject.max_theme_name + 1);
    try std.testing.expectError(error.NameTooLong, name.set(too_long));
    try std.testing.expectEqualStrings("A", name.slice().?);
}
