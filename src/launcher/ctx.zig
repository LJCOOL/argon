//! Owns launcher navigation, animation, shared state.

const std = @import("std");

const screen_mod = @import("screen");
const z2d = @import("z2d");
const browse_mod = @import("browse");
const argon_mod = @import("argon");
const autosave = @import("autosave");
const device = @import("device");
const toml = @import("platform");
const theme_mod = @import("theme");
const osd = @import("osd");
const log = @import("log");
const recents = @import("recents");
const input_map = @import("input_map");
const view_mode = @import("view_mode");

const ReturnFrame = struct {
    screen: screen_mod.Screen,
    marquee_start_ns: i64,
    current_pos: f32,
    target_pos: f32,
    anim_t: f32,
    anim_start_pos: f32,
    animating: bool,
    frame_deadline: i64,
    saved_theme: theme_mod.Theme,
};

/// Owns launcher state, recent-entry lists, and return-stack screen payloads.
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

    allocator: std.mem.Allocator,
    io: std.Io,
    in_fd_int: i32,
    systems: []const argon_mod.System,
    max_visible: usize,
    theme: theme_mod.Theme,
    current_theme_name: ?[]const u8,
    saved_theme: theme_mod.Theme,
    /// Stores the active launcher face-button layout.
    button_layout: input_map.ButtonLayout,
    /// Stores the layout restored when preview selection is cancelled.
    saved_button_layout: input_map.ButtonLayout,
    /// Stores the active launcher browse view.
    view_mode: view_mode.BrowseView,
    osd_last_read: u8,
    brt_osd_last_read: u8,

    recents_roms: []browse_mod.RomEntry,

    /// Owns the latest validated autosave identity when one is loaded.
    latest_autosave: ?autosave.OwnedIdentity,
    recents_path: []const u8,
    /// Supplies the savestate root used by autosave validation.
    autosave_state_path: []const u8,

    /// Owns complete screens saved for one-level return navigation.
    return_stack: std.ArrayListUnmanaged(ReturnFrame),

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
        /// Sets the initial face-button layout.
        button_layout: input_map.ButtonLayout = .nintendo,
        /// Sets the initial launcher browse view.
        view_mode: view_mode.BrowseView,
        osd_last_read: u8,
        brt_osd_last_read: u8,

        recents_path: []const u8 = "",
        /// Supplies the savestate root used by autosave validation.
        autosave_state_path: []const u8 = device.savestates_path,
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
            .allocator = boot.allocator,
            .io = boot.io,
            .in_fd_int = boot.in_fd_int,
            .systems = boot.systems,
            .max_visible = boot.max_visible,
            .theme = boot.theme,
            .current_theme_name = boot.current_theme_name,
            .saved_theme = boot.saved_theme,
            .button_layout = boot.button_layout,
            .saved_button_layout = boot.button_layout,
            .view_mode = boot.view_mode,
            .osd_last_read = boot.osd_last_read,
            .brt_osd_last_read = boot.brt_osd_last_read,
            .recents_roms = &.{},
            .latest_autosave = null,
            .recents_path = boot.recents_path,
            .autosave_state_path = boot.autosave_state_path,
            .return_stack = .empty,
        };
    }

    /// Returns a borrowed latest-autosave identity while the context remains alive.
    pub fn latestAutosave(ctx: *const Ctx) ?autosave.Identity {
        const latest = ctx.latest_autosave orelse return null;
        return latest.borrowed();
    }

    /// Reloads latest-autosave metadata; transient read failures preserve the current identity.
    pub fn refreshLatestAutosave(ctx: *Ctx) void {
        ctx.refreshLatestAutosaveAt(device.last_autosave_path);
    }

    fn refreshLatestAutosaveAt(ctx: *Ctx, record_path: []const u8) void {
        const next = autosave.readOwned(
            ctx.allocator,
            ctx.io,
            record_path,
            ctx.autosave_state_path,
            ctx.systems,
        ) catch |err| {
            var err_buf: [128]u8 = undefined;
            const err_msg = std.fmt.bufPrint(&err_buf, "latest autosave refresh failed: {}", .{err}) catch "latest autosave refresh failed";
            log.warn(err_msg);
            return;
        };

        if (ctx.latest_autosave) |*identity| identity.deinit(ctx.allocator);
        ctx.latest_autosave = next;
    }

    /// Frees active and stacked screen resources, then releases recent entries.
    pub fn deinit(ctx: *Ctx) void {
        ctx.screen.deinitOwned(ctx.allocator);
        for (ctx.return_stack.items) |*frame| frame.screen.deinitOwned(ctx.allocator);
        ctx.return_stack.deinit(ctx.allocator);
        ctx.return_stack = .empty;
        if (ctx.recents_roms.len != 0) {
            browse_mod.freeRomList(ctx.allocator, ctx.recents_roms);
            ctx.recents_roms = &.{};
        }
        if (ctx.latest_autosave) |*identity| {
            identity.deinit(ctx.allocator);
            ctx.latest_autosave = null;
        }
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

    /// Selects a completed game's entry in the active ROM browser, when present.
    pub fn selectGame(ctx: *Ctx, identity: autosave.Identity) void {
        const payload = switch (ctx.screen) {
            .rom_browse => |*payload| payload,
            else => return,
        };
        const index = findIdentityIndex(payload.roms, identity) orelse return;
        const visible = if (ctx.max_visible == 0) index else if (index >= ctx.max_visible) index - ctx.max_visible + 1 else 0;
        payload.selected = index;
        payload.scroll = visible;
        ctx.noteMarquee();
        ctx.settleTo(index);
    }

    /// Resets marquee timing using the monotonic clock.
    pub fn noteMarquee(ctx: *Ctx) void {
        ctx.marquee_start_ns = screen_mod.getMonotonicNs();
    }

    /// Pushes the active screen and transfers ownership of the replacement payload.
    pub fn pushScreen(ctx: *Ctx, next: screen_mod.Screen) void {
        const frame = ReturnFrame{
            .screen = ctx.screen,
            .marquee_start_ns = ctx.marquee_start_ns,
            .current_pos = ctx.current_pos,
            .target_pos = ctx.target_pos,
            .anim_t = ctx.anim_t,
            .anim_start_pos = ctx.anim_start_pos,
            .animating = ctx.animating,
            .frame_deadline = ctx.frame_deadline,
            .saved_theme = ctx.saved_theme,
        };
        ctx.return_stack.append(ctx.allocator, frame) catch {
            var rejected = next;
            rejected.deinitOwned(ctx.allocator);
            return;
        };
        ctx.screen = next;
        ctx.frame_deadline = screen_mod.getMonotonicNs();
    }

    /// Pops one saved screen and restores its complete launcher navigation state.
    pub fn popScreen(ctx: *Ctx) void {
        const frame = ctx.return_stack.pop() orelse return;
        var discarded = ctx.screen;
        ctx.screen = frame.screen;
        ctx.marquee_start_ns = frame.marquee_start_ns;
        ctx.current_pos = frame.current_pos;
        ctx.target_pos = frame.target_pos;
        ctx.anim_t = frame.anim_t;
        ctx.anim_start_pos = frame.anim_start_pos;
        ctx.animating = frame.animating;
        ctx.frame_deadline = frame.frame_deadline;
        ctx.saved_theme = frame.saved_theme;
        discarded.deinitOwned(ctx.allocator);
    }

    /// Resets launch-boundary OSD state while retaining cached control values.
    pub fn beginLaunch(ctx: *Ctx) void {
        _ = ctx;
        osd.resetAnimState();
    }

    /// Refreshes autosave metadata and the recents list after a game returns.
    pub fn finishLaunch(ctx: *Ctx) void {
        ctx.refreshLatestAutosave();

        if (ctx.recents_path.len == 0) return;

        if (ctx.recents_roms.len != 0) browse_mod.freeRomList(ctx.allocator, ctx.recents_roms);

        ctx.recents_roms = recents.buildRecentsList(ctx.allocator, ctx.io, ctx.recents_path, ctx.systems) catch |err| err_blk: {
            var err_buf: [128]u8 = undefined;
            const err_msg = std.fmt.bufPrint(&err_buf, "recents refresh failed: {}", .{err}) catch @constCast("recents refresh failed");
            log.err(err_msg);
            break :err_blk ctx.allocator.dupe(browse_mod.RomEntry, &.{}) catch &.{};
        };
    }

    /// Applies ownership-aware navigation, launch side effects, or an inert refresh.
    pub fn applyIntent(ctx: *Ctx, intent: ?Intent) void {
        if (intent) |i| switch (i) {
            .navigate => |s| {
                var discarded = ctx.screen;
                ctx.screen = s;
                discarded.deinitOwned(ctx.allocator);
                ctx.frame_deadline = screen_mod.getMonotonicNs();
            },
            .push => |s| ctx.pushScreen(s),
            .pop => ctx.popScreen(),
            .launch => {
                ctx.beginLaunch();
                ctx.finishLaunch();
            },
            .refresh => {},
        };
    }
};

/// Describes explicit or autosave gameplay requests without launching immediately.
pub const LaunchRequest = union(enum) {
    /// Carries a directly selected ROM and optional save-slot metadata.
    explicit: struct {
        /// Identifies the selected system metadata.
        system: *const argon_mod.System,
        /// Identifies the selected ROM or bundle path.
        rom_path: []const u8,
        /// Requests automatic core loading.
        autoload: bool,
        /// Selects an optional manual save slot.
        manual_slot: ?u8 = null,
        /// Requests preserving the current autosave in Restore.
        capture_restore: bool = false,
        /// Requests popping back to the caller after materialization.
        return_to_caller: bool = false,
    },
    /// Identifies a validated latest autosave to resume.
    autosave: autosave.Identity,
};

/// Represents ownership-aware navigation, launch, or refresh handler output.
pub const Intent = union(enum) {
    navigate: screen_mod.Screen,
    /// Saves the active screen before entering a complete replacement payload.
    push: screen_mod.Screen,
    /// Restores the most recently saved screen payload and navigation state.
    pop: void,
    /// Carries a deferred gameplay launch request.
    launch: LaunchRequest,
    refresh: void,
};

const testing = @import("std").testing;

fn findIdentityIndex(roms: []const browse_mod.RomEntry, identity: autosave.Identity) ?usize {
    const identity_dir = std.fs.path.dirname(identity.rom_path);

    for (roms, 0..) |entry, index| {
        if (!std.ascii.eqlIgnoreCase(entry.system.tag, identity.system_tag)) continue;
        if (std.mem.eql(u8, entry.file_path, identity.rom_path)) return index;
        if (!entry.is_bundle) continue;
        const dir = identity_dir orelse continue;
        // A bundle's playlist name may differ from its directory name.
        if (std.mem.eql(u8, dir, entry.file_path)) return index;
    }
    return null;
}

fn initTestCtx(allocator: std.mem.Allocator, systems: []const argon_mod.System, autosave_state_path: []const u8) Ctx {
    return Ctx.init(.{
        .allocator = allocator,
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

test "screen payloads keep caller snapshots only for Save States" {
    const settings_state = @FieldType(screen_mod.Screen, "system_settings");
    const theme_state = @FieldType(screen_mod.Screen, "theme_browser");

    try testing.expect(!@hasField(settings_state, "caller"));
    try testing.expect(!@hasField(theme_state, "caller"));
    try testing.expect(@hasField(screen_mod.SaveState, "caller"));
}

test "Ctx init preserves the injected autosave state root" {
    var ctx = initTestCtx(testing.allocator, &.{}, "/tmp/autosaves");
    defer ctx.deinit();

    try testing.expectEqualStrings("/tmp/autosaves", ctx.autosave_state_path);
}

test "Ctx init preserves the boot button layout and saved layout" {
    var ctx = Ctx.init(.{
        .allocator = testing.allocator,
        .io = testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .button_layout = .playstation,
        .screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
    });
    defer ctx.deinit();

    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.button_layout);
    try testing.expectEqual(input_map.ButtonLayout.playstation, ctx.saved_button_layout);
}

test "Ctx BootArgs defaults autosave validation to the device state root" {
    var ctx = Ctx.init(.{
        .allocator = testing.allocator,
        .io = testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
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

    ctx.refreshLatestAutosaveAt(fixture.record_path);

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
    ctx.refreshLatestAutosaveAt(fixture.record_path);
    try testing.expect(ctx.latestAutosave() != null);

    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "last_autosave", .data = "invalid\n" });
    ctx.refreshLatestAutosaveAt(fixture.record_path);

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
    ctx.refreshLatestAutosaveAt(fixture.record_path);
    const old_identity = ctx.latestAutosave() orelse return error.TestUnexpectedResult;
    const old_rom_path = old_identity.rom_path;

    var failing_state = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const normal_allocator = ctx.allocator;
    ctx.allocator = failing_state.allocator();
    ctx.refreshLatestAutosaveAt(fixture.record_path);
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
    ctx.refreshLatestAutosaveAt(fixture.record_path);
    const old_identity = ctx.latestAutosave() orelse return error.TestUnexpectedResult;
    const old_rom_path = old_identity.rom_path;

    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "broken_record");
    var broken_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(testing.io, &broken_path_buf);
    const broken_path = try std.fmt.allocPrint(testing.allocator, "{s}/broken_record", .{broken_path_buf[0..root_len]});
    defer testing.allocator.free(broken_path);
    ctx.refreshLatestAutosaveAt(broken_path);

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

test "pop restores a borrowed Save States caller and frees only its slots" {
    const allocator = testing.allocator;
    var system = testSystem();
    var ctx = testCtx(&.{});
    defer ctx.deinit();

    const roms = try ownedRomList(allocator, &system, "Metroid", "/Roms/Metroid.gb");
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 2,
        .console_scroll = 1,
        .roms = roms,
        .roms_owned = true,
        .selected = 3,
        .scroll = 2,
        .is_recents = false,
    } };
    ctx.current_pos = 3.25;
    ctx.target_pos = 4.25;
    ctx.animating = true;
    const caller = screen_mod.CallerSnapshot{
        .screen = .rom_browse,
        .consoles = &.{},
        .selected = 3,
        .scroll = 2,
        .console_selected = 2,
        .console_scroll = 1,
        .roms = roms,
        .current_pos = 3.25,
        .target_pos = 4.25,
        .animating = true,
    };
    const slots = try allocator.alloc(screen_mod.SlotEntry, 2);
    slots[0] = .{ .slot_number = 0, .is_occupied = true, .is_restore = true };
    slots[1] = .{ .slot_number = 1, .is_occupied = false };

    ctx.applyIntent(.{ .push = .{ .save_browser = .{
        .caller = caller,
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } } });
    ctx.screen.save_browser.selected_slot = 1;
    ctx.screen.save_browser.scroll = 1;
    ctx.applyIntent(.pop);

    try testing.expect(ctx.screen == .rom_browse);
    try testing.expectEqual(@as(usize, 3), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.scroll);
    try testing.expect(ctx.screen.rom_browse.roms.ptr == roms.ptr);
    try testing.expectEqual(@as(f32, 3.25), ctx.current_pos);
    try testing.expectEqual(@as(f32, 4.25), ctx.target_pos);
    try testing.expect(ctx.animating);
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

    try testing.expect(ctx.frame_deadline >= 1000);
}

test "applyIntent: launch re-arms OSD from cached control values" {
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
    ctx.applyIntent(.{ .launch = .{ .autosave = .{ .system_tag = "GB", .rom_path = "x" } } });

    try testing.expectEqual(osd.OsdType.none, osd.active_osd);
    try testing.expectEqual(osd.OsdAnimState.idle, osd.anim_state);
    try testing.expectEqual(@as(f32, 0.0), osd.anim_t);
    try testing.expectEqual(@as(i64, 0), osd.anim_start_ns);
    try testing.expectEqual(@as(i64, 0), osd.hide_at_ns);
    try testing.expectEqual(@as(u8, 0), osd.osd_level_cache);
    try testing.expectEqual(@as(u8, 0), osd.disc_num_cache);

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
