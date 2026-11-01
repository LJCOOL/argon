//! Owns launcher navigation, animation, shared state.

const std = @import("std");

const screen_mod = @import("screen");
const z2d = @import("z2d");
const browse_mod = @import("browse");
const argon_mod = @import("systems");
const autosave = @import("autosave");
const device = @import("device");

const theme_mod = @import("theme");
const osd = @import("osd");
const log = @import("log");
const recents = @import("recents");
const input_map = @import("input_map");
const view_mode = @import("view_mode");
const Layout = osd.Layout;

/// Longest theme name, in bytes, that `ThemeName` can store.
pub const max_theme_name = 255;

/// Stores the active theme name inline so no allocation is needed.
pub const ThemeName = struct {
    buf: [max_theme_name]u8 = undefined,
    len: u8 = 0,

    /// Returns the stored name, or null when none is set.
    pub fn slice(self: *const ThemeName) ?[]const u8 {
        if (self.len == 0) return null;
        return self.buf[0..self.len];
    }

    /// Replaces the stored name; leaves it unchanged when `name` does not fit.
    pub fn set(self: *ThemeName, name: []const u8) error{NameTooLong}!void {
        if (name.len > max_theme_name) return error.NameTooLong;
        @memcpy(self.buf[0..name.len], name);
        self.len = @intCast(name.len);
    }
};

const ReturnFrame = struct {
    screen: screen_mod.Screen,
    marquee_start_ns: i64,
    current_pos: f32,
    current_scroll: f32 = 0,
    anim_start_scroll: f32 = 0,
    target_pos: f32,
    anim_t: f32,
    anim_start_pos: f32,
    animating: bool,
    /// Preserves vertical cover positions and opacity through selection changes.
    cover_transition: view_mode.CoverTransition,
    frame_deadline: i64,
    saved_theme: theme_mod.Theme,
};

/// Owns launcher state, recent-entry lists, and return-stack screen payloads.
pub const Ctx = struct {
    screen: screen_mod.Screen,
    marquee_start_ns: i64,
    current_pos: f32,
    current_scroll: f32 = 0,
    anim_start_scroll: f32 = 0,
    target_pos: f32,
    anim_t: f32,
    anim_start_pos: f32,
    animating: bool,
    /// Preserves vertical cover positions and opacity through selection changes.
    cover_transition: view_mode.CoverTransition,
    frame_deadline: i64,
    banner_msg: ?[]const u8,
    /// Holds a logical-orientation background; the frame loop converts for presentation.
    bg_pixels: ?[]z2d.pixel.ARGB,
    background_revision: u64 = 0,
    /// Holds the unblended composed frame matching `bg_pixels`, or null when unavailable.
    bg_raw_pixels: ?[]z2d.pixel.ARGB = null,
    /// Provides storage for `bg_raw_pixels`; an empty slice disables raw retention.
    bg_raw_buf: []z2d.pixel.ARGB = &.{},

    allocator: std.mem.Allocator,
    io: std.Io,
    in_fd_int: i32,
    systems: []const argon_mod.System,
    max_visible: usize,
    ui_scale: u8,
    theme: theme_mod.Theme,
    current_theme_name: ThemeName,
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

    /// Stores the animation preference before previewing changes.
    saved_animations_enabled: bool = true,
    /// Restores the active font when preview is cancelled.
    saved_font: @import("atlas").Font = .exo2,

    /// Supplies initial state and borrowed dependencies.
    pub const BootArgs = struct {
        allocator: std.mem.Allocator,
        io: std.Io,
        in_fd_int: i32,
        systems: []const argon_mod.System,
        max_visible: usize,
        ui_scale: u8 = device.config.default_ui_scale,
        theme: theme_mod.Theme,
        current_theme_name: ThemeName,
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

    fn selectionIndex(screen: screen_mod.Screen) usize {
        return switch (screen) {
            .console_list => |state| state.selected,
            .rom_browse => |state| state.selected,
            .system_settings => |state| state.selected,
            .theme_browser => |state| state.selected,
            .button_layout => |state| state.selected,
            .animations => |state| state.selected,
            .font => |state| state.selected,
        };
    }

    fn scrollIndex(screen: screen_mod.Screen) usize {
        return switch (screen) {
            .rom_browse => |state| state.scroll,
            else => 0,
        };
    }

    /// Returns the active ROM list's target viewport offset.
    pub fn targetScroll(ctx: *const Ctx) f32 {
        return @floatFromInt(scrollIndex(ctx.screen));
    }

    /// Initializes launcher state and borrows boot dependencies.
    pub fn init(boot: BootArgs) Ctx {
        const initial_position: f32 = @floatFromInt(selectionIndex(boot.screen));
        return .{
            .screen = boot.screen,
            .marquee_start_ns = 0,
            .current_pos = initial_position,
            .current_scroll = @floatFromInt(scrollIndex(boot.screen)),
            .anim_start_scroll = @floatFromInt(scrollIndex(boot.screen)),
            .target_pos = initial_position,
            .anim_t = 1.0,
            .anim_start_pos = initial_position,
            .animating = false,
            .cover_transition = .settled(selectionIndex(boot.screen)),
            .frame_deadline = screen_mod.getMonotonicNs(),
            .banner_msg = null,
            .bg_pixels = null,
            .allocator = boot.allocator,
            .io = boot.io,
            .in_fd_int = boot.in_fd_int,
            .systems = boot.systems,
            .max_visible = boot.max_visible,
            .ui_scale = Layout.init(device.config.screen_width, device.config.screen_height, boot.ui_scale, device.config.default_ui_scale).scale,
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

    /// Reports whether launcher and runner UI motion is enabled.
    pub fn animationsEnabled(_: *const Ctx) bool {
        return osd.get().animations_enabled;
    }

    /// Starts interpolation from the current position to an index.
    pub fn startLerp(ctx: *Ctx, target_idx: usize) void {
        if (!osd.get().animations_enabled) {
            ctx.settleTo(target_idx);
            return;
        }
        if (ctx.view_mode == .vertical_coverflow and ctx.screen == .rom_browse) ctx.cover_transition.retarget(target_idx);
        ctx.anim_start_pos = ctx.current_pos;
        ctx.anim_start_scroll = ctx.current_scroll;
        ctx.target_pos = @as(f32, @floatFromInt(target_idx));
        ctx.anim_t = 0.0;
        ctx.animating = true;
        ctx.frame_deadline = screen_mod.getMonotonicNs();
    }

    /// Retargets interpolation from the current position, including during active animation.
    pub fn snapTo(ctx: *Ctx, target_idx: usize) void {
        ctx.startLerp(target_idx);
    }

    /// Aligns interpolation state with a settled selection.
    pub fn settleTo(ctx: *Ctx, target_idx: usize) void {
        const target: f32 = @floatFromInt(target_idx);
        ctx.current_pos = target;
        ctx.current_scroll = ctx.targetScroll();
        ctx.anim_start_scroll = ctx.current_scroll;
        ctx.target_pos = target;
        ctx.anim_start_pos = target;
        ctx.anim_t = 1.0;
        ctx.animating = false;
        ctx.cover_transition = .settled(target_idx);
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
        const next_position = selectionIndex(next);
        const frame = ReturnFrame{
            .screen = ctx.screen,
            .marquee_start_ns = ctx.marquee_start_ns,
            .current_pos = ctx.current_pos,
            .current_scroll = ctx.current_scroll,
            .anim_start_scroll = ctx.anim_start_scroll,
            .target_pos = ctx.target_pos,
            .anim_t = ctx.anim_t,
            .anim_start_pos = ctx.anim_start_pos,
            .animating = ctx.animating,
            .cover_transition = ctx.cover_transition,
            .frame_deadline = ctx.frame_deadline,
            .saved_theme = ctx.saved_theme,
        };
        ctx.return_stack.append(ctx.allocator, frame) catch {
            var rejected = next;
            rejected.deinitOwned(ctx.allocator);
            return;
        };
        ctx.screen = next;
        ctx.settleTo(next_position);
        ctx.frame_deadline = screen_mod.getMonotonicNs();
    }

    /// Pops one saved screen and restores its complete launcher navigation state.
    pub fn popScreen(ctx: *Ctx) void {
        const frame = ctx.return_stack.pop() orelse return;
        var discarded = ctx.screen;
        ctx.screen = frame.screen;
        ctx.marquee_start_ns = frame.marquee_start_ns;
        ctx.current_pos = frame.current_pos;
        ctx.current_scroll = frame.current_scroll;
        ctx.anim_start_scroll = frame.anim_start_scroll;
        ctx.target_pos = frame.target_pos;
        ctx.anim_t = frame.anim_t;
        ctx.anim_start_pos = frame.anim_start_pos;
        ctx.animating = frame.animating;
        ctx.cover_transition = frame.cover_transition;
        ctx.frame_deadline = frame.frame_deadline;
        ctx.saved_theme = frame.saved_theme;
        discarded.deinitOwned(ctx.allocator);
        if (!osd.get().animations_enabled) {
            ctx.settleTo(selectionIndex(ctx.screen));
            ctx.noteMarquee();
        }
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
                const next_position = selectionIndex(s);
                var discarded = ctx.screen;
                ctx.screen = s;
                ctx.settleTo(next_position);
                discarded.deinitOwned(ctx.allocator);
                if (!osd.get().animations_enabled) {
                    ctx.settleTo(selectionIndex(ctx.screen));
                    ctx.noteMarquee();
                }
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
    /// Carries a directly selected ROM and optional Restore capture.
    explicit: struct {
        /// Identifies the selected system metadata.
        system: *const argon_mod.System,
        /// Identifies the selected ROM or bundle path.
        rom_path: []const u8,
        /// Requests automatic core loading.
        autoload: bool,
        /// Requests preserving the current autosave in Restore.
        capture_restore: bool = false,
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const argon_mod = ModuleTestOwner.argon_mod;
    /// Provides the original declaration for regression tests.
    pub const autosave = ModuleTestOwner.autosave;
    /// Provides the original declaration for regression tests.
    pub const browse_mod = ModuleTestOwner.browse_mod;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const input_map = ModuleTestOwner.input_map;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
    /// Provides the original declaration for regression tests.
    pub const screen_mod = ModuleTestOwner.screen_mod;
    /// Provides the original private operation for regression tests.
    pub const refreshLatestAutosaveAt = ModuleTestOwner.Ctx.refreshLatestAutosaveAt;
} else struct {};
