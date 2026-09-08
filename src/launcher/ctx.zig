//! Owns launcher navigation, animation, shared state.

const std = @import("std");

const screen_mod = @import("screen");
const z2d = @import("z2d");
const browse_mod = @import("browse");
const argon_mod = @import("argon");
const theme_mod = @import("theme");
const osd = @import("osd");
const tmpfs = @import("tmpfs");
const log = @import("log");
const recents = @import("recents");

/// Owns launcher state and allocated recent-entry lists.
pub const Ctx = struct {
    screen: screen_mod.Screen,
    marquee_start_ns: i64,
    current_pos: f32,
    target_pos: f32,
    anim_t: f32,
    anim_start_pos: f32,
    animating: bool,
    frame_deadline: i64,
    banner_msg: ?[]const u8,
    bg_pixels: ?[]z2d.pixel.ARGB,
    last_ss_idx: usize,

    allocator: std.mem.Allocator,
    io: std.Io,
    in_fd_int: i32,
    systems: []const argon_mod.System,
    max_visible: usize,
    theme: theme_mod.Theme,
    current_theme_name: ?[]const u8,
    saved_theme: theme_mod.Theme,
    show_art: bool,
    osd_last_read: u8,
    brt_osd_last_read: u8,

    recents_roms: []browse_mod.RomEntry,

    recents_path: []const u8,

    /// Supplies initial state and borrowed dependencies.
    pub const BootArgs = struct {
        allocator: std.mem.Allocator,
        io: std.Io,
        in_fd_int: i32,
        systems: []const argon_mod.System,
        max_visible: usize,
        theme: theme_mod.Theme,
        current_theme_name: ?[]const u8,
        saved_theme: theme_mod.Theme,
        show_art: bool,
        osd_last_read: u8,
        brt_osd_last_read: u8,

        recents_path: []const u8 = "",
        screen: screen_mod.Screen,
    };

    /// Initializes launcher state and borrows boot dependencies.
    pub fn init(boot: BootArgs) Ctx {
        return .{
            .screen = boot.screen,
            .marquee_start_ns = 0,
            .current_pos = 0.0,
            .target_pos = 0.0,
            .anim_t = 1.0,
            .anim_start_pos = 0.0,
            .animating = false,
            .frame_deadline = screen_mod.getMonotonicNs(),
            .banner_msg = null,
            .bg_pixels = null,
            .last_ss_idx = std.math.maxInt(usize),
            .allocator = boot.allocator,
            .io = boot.io,
            .in_fd_int = boot.in_fd_int,
            .systems = boot.systems,
            .max_visible = boot.max_visible,
            .theme = boot.theme,
            .current_theme_name = boot.current_theme_name,
            .saved_theme = boot.saved_theme,
            .show_art = boot.show_art,
            .osd_last_read = boot.osd_last_read,
            .brt_osd_last_read = boot.brt_osd_last_read,
            .recents_roms = &.{},
            .recents_path = boot.recents_path,
        };
    }

    /// Frees recent entries owned by launcher state.
    pub fn deinit(ctx: *Ctx) void {
        if (ctx.recents_roms.len != 0) browse_mod.freeRomList(ctx.allocator, ctx.recents_roms);
    }

    /// Starts interpolation from the current position to an index.
    pub fn startLerp(ctx: *Ctx, target_idx: usize) void {
        ctx.anim_start_pos = ctx.current_pos;
        ctx.target_pos = @as(f32, @floatFromInt(target_idx));
        ctx.anim_t = 0.0;
        ctx.animating = true;
        ctx.frame_deadline = screen_mod.getMonotonicNs();
    }

    /// Completes active animation or starts interpolation.
    pub fn snapTo(ctx: *Ctx, target_idx: usize) void {
        const target: f32 = @floatFromInt(target_idx);
        if (ctx.animating) {
            ctx.current_pos = target;
            ctx.target_pos = target;
            ctx.anim_t = 1.0;
            ctx.animating = false;
        } else {
            ctx.startLerp(target_idx);
        }
    }

    /// Aligns interpolation state with a settled selection.
    pub fn settleTo(ctx: *Ctx, target_idx: usize) void {
        const target: f32 = @floatFromInt(target_idx);
        ctx.current_pos = target;
        ctx.target_pos = target;
        ctx.anim_start_pos = target;
        ctx.anim_t = 1.0;
        ctx.animating = false;
    }

    /// Resets marquee timing using the monotonic clock.
    pub fn noteMarquee(ctx: *Ctx) void {
        ctx.marquee_start_ns = screen_mod.getMonotonicNs();
    }

    /// Restores caller screen, selections, and animation without taking ownership.
    pub fn restoreCaller(ctx: *Ctx, caller: screen_mod.CallerSnapshot) void {
        switch (caller.screen) {
            .console_list => {
                ctx.screen = screen_mod.Screen{ .console_list = .{
                    .consoles = caller.consoles,
                    .selected = caller.selected,
                    .scroll = caller.scroll,
                } };
            },
            .rom_browse => {
                ctx.screen = screen_mod.Screen{ .rom_browse = .{
                    .consoles = caller.consoles,
                    .console_selected = caller.console_selected,
                    .console_scroll = caller.console_scroll,
                    .roms = caller.roms,
                    .selected = caller.selected,
                    .scroll = caller.scroll,
                    .is_recents = caller.is_recents,
                    .root_roms = caller.root_roms,
                    .root_selected = caller.root_selected,
                    .root_scroll = caller.root_scroll,
                } };
            },
        }
        ctx.current_pos = caller.current_pos;
        ctx.target_pos = caller.target_pos;
        ctx.animating = caller.animating;
    }

    /// Applies navigation and launch side effects; refresh is inert.
    pub fn applyIntent(ctx: *Ctx, intent: ?Intent) void {
        if (intent) |i| switch (i) {
            .navigate => |s| {
                ctx.screen = s;
                ctx.frame_deadline = screen_mod.getMonotonicNs();
            },
            .launch => launch_blk: {
                osd.resetAnimState();
                ctx.osd_last_read = tmpfs.readVolume();
                ctx.brt_osd_last_read = tmpfs.readBrightness();
                ctx.last_ss_idx = std.math.maxInt(usize);

                if (ctx.recents_path.len == 0) break :launch_blk;

                if (ctx.recents_roms.len != 0) browse_mod.freeRomList(ctx.allocator, ctx.recents_roms);

                ctx.recents_roms = recents.buildRecentsList(ctx.allocator, ctx.io, ctx.recents_path, ctx.systems) catch |err| err_blk: {
                    var err_buf: [128]u8 = undefined;
                    const err_msg = std.fmt.bufPrint(&err_buf, "recents refresh failed: {}", .{err}) catch @constCast("recents refresh failed");
                    log.err(err_msg);
                    break :err_blk ctx.allocator.dupe(browse_mod.RomEntry, &.{}) catch &.{};
                };
            },
            .refresh => {},
        };
    }
};

/// Represents navigation, launch, or refresh handler output.
pub const Intent = union(enum) {
    navigate: screen_mod.Screen,
    launch: struct {
        entry: *const browse_mod.RomEntry,
        autoload: bool,
    },
    refresh: void,
};

const testing = @import("std").testing;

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
        .show_art = true,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .recents_path = "",
        .screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
    });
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

test "snapTo: mid-animation press jumps to target without re-arming deadline" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.animating = true;
    ctx.current_pos = 1.0;
    ctx.target_pos = 99.0;
    ctx.anim_t = 0.7;
    ctx.frame_deadline = 1000;

    ctx.snapTo(3);

    try testing.expectEqual(@as(f32, 3.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 3.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.anim_t);
    try testing.expect(!ctx.animating);
    try testing.expectEqual(@as(i64, 1000), ctx.frame_deadline);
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

test "restoreCaller: console_list restores state without any art reset" {
    try testing.expect(!@hasField(Ctx, "art_cache"));
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    const allocator = testing.allocator;
    var system = testSystem();

    var consoles = try allocator.alloc(browse_mod.ConsoleEntry, 1);
    consoles[0] = .{
        .display_name = try allocator.dupe(u8, "Game Boy"),
        .system = &system,
        .rom_path = try allocator.dupe(u8, "/Roms/GB (Game Boy)"),
    };
    defer browse_mod.freeConsoleList(allocator, consoles);

    const caller = screen_mod.CallerSnapshot{
        .screen = .console_list,
        .consoles = consoles,
        .selected = 2,
        .scroll = 1,
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &.{},
        .current_pos = 3.5,
        .target_pos = 4.0,
        .animating = true,
        .is_recents = false,
    };
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0, .caller = caller } };
    ctx.current_pos = 0.0;
    ctx.target_pos = 0.0;
    ctx.animating = false;

    ctx.restoreCaller(caller);

    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(usize, 2), ctx.screen.console_list.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.scroll);
    try testing.expectEqual(@as(f32, 3.5), ctx.current_pos);
    try testing.expectEqual(@as(f32, 4.0), ctx.target_pos);
    try testing.expect(ctx.animating);

    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.consoles.len);
}

test "restoreCaller: console_list with empty consoles still restores" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    const caller = screen_mod.CallerSnapshot{
        .screen = .console_list,
        .consoles = &.{},
        .selected = 0,
        .scroll = 0,
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &.{},
        .current_pos = 0.0,
        .target_pos = 0.0,
        .animating = false,
        .is_recents = false,
    };
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0, .caller = caller } };

    ctx.restoreCaller(caller);

    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(usize, 0), ctx.screen.console_list.consoles.len);
}

test "restoreCaller: rom_browse restores state with no art state to touch" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    const allocator = testing.allocator;
    var system = testSystem();

    var roms = try allocator.alloc(browse_mod.RomEntry, 1);
    roms[0] = .{
        .display_name = try allocator.dupe(u8, "Sonic"),
        .file_path = try allocator.dupe(u8, "/Roms/GB (Game Boy)/Sonic.gb"),
        .system = &system,
        .is_bundle = false,
    };
    defer browse_mod.freeRomList(allocator, roms);

    const caller = screen_mod.CallerSnapshot{
        .screen = .rom_browse,
        .consoles = &.{},
        .selected = 1,
        .scroll = 0,
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .current_pos = 1.0,
        .target_pos = 1.0,
        .animating = true,
        .is_recents = false,
    };
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0, .caller = caller } };

    ctx.restoreCaller(caller);

    try testing.expect(ctx.screen == .rom_browse);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expect(ctx.animating);

    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.roms.len);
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

    try testing.expect(ctx.frame_deadline >= 1000);
}

test "applyIntent: launch re-arms OSD, tmpfs reads, and ss index" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    osd.resetAnimState();
    osd.active_osd = .volume;
    osd.anim_state = .visible;
    osd.anim_t = 0.8;
    osd.anim_start_ns = 1000;
    osd.hide_at_ns = 5000;
    osd.osd_level_cache = 75;
    osd.disc_num_cache = 2;

    ctx.osd_last_read = 42;
    ctx.brt_osd_last_read = 42;
    ctx.last_ss_idx = 7;

    ctx.applyIntent(.{ .launch = .{ .entry = undefined, .autoload = true } });

    try testing.expectEqual(osd.OsdType.none, osd.active_osd);
    try testing.expectEqual(osd.OsdAnimState.idle, osd.anim_state);
    try testing.expectEqual(@as(f32, 0.0), osd.anim_t);
    try testing.expectEqual(@as(i64, 0), osd.anim_start_ns);
    try testing.expectEqual(@as(i64, 0), osd.hide_at_ns);
    try testing.expectEqual(@as(u8, 0), osd.osd_level_cache);
    try testing.expectEqual(@as(u8, 0), osd.disc_num_cache);

    try testing.expectEqual(tmpfs.readVolume(), ctx.osd_last_read);
    try testing.expectEqual(tmpfs.readBrightness(), ctx.brt_osd_last_read);
    try testing.expectEqual(std.math.maxInt(usize), ctx.last_ss_idx);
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

test "restoreCaller: rom_browse forwards is_recents" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    const caller = screen_mod.CallerSnapshot{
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
        .is_recents = true,
    };
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0, .caller = caller } };

    ctx.restoreCaller(caller);

    try testing.expect(ctx.screen == .rom_browse);
    try testing.expect(ctx.screen.rom_browse.is_recents);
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

    ctx.applyIntent(.{ .launch = .{ .entry = undefined, .autoload = true } });

    try testing.expectEqual(@as(usize, 1), ctx.recents_roms.len);
    try testing.expect(std.mem.endsWith(u8, ctx.recents_roms[0].file_path, "Sonic.gb"));
    try testing.expectEqualStrings("GB", ctx.recents_roms[0].system.tag);
}
