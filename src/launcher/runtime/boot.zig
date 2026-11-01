//! Prepares launcher settings, browse state, and startup resume data.

const std = @import("std");
const device = @import("device");
const linux = std.os.linux;
const z2d = @import("z2d");
const argon_mod = @import("systems");
const browse = @import("browse");
const autosave = @import("autosave");
const game_launch = @import("game_launch");
const screenshot = @import("screenshot");
const runner = @import("runner");
const console_settings = @import("console_settings");
const osd = @import("osd");
const settings = @import("settings");
const theme_mod = @import("theme");
const input_map = @import("input_map");
const atlas = @import("atlas");
const render_frame = @import("render_frame");
const input_dispatch = @import("input_dispatch");
const screen_mod = @import("screen");
const toml = @import("toml");
const log = @import("log");
const view_mode = @import("view_mode");

/// Holds boot-loaded settings until the launcher context takes ownership.
pub const Settings = struct {
    /// Stores parsed theme colors and display settings.
    saved_theme: toml.ThemeResult = .{},
    /// Owns the allocated current theme name until transferred.
    current_theme_name: ?[]u8 = null,
    /// Selects the persisted launcher browse view.
    view_mode: view_mode.BrowseView = .list,
    /// Selects the configured physical button arrangement.
    button_layout: input_map.ButtonLayout = .nintendo,
    /// Positive preferred UI scale; Layout checks panel fit.
    ui_scale: ?u8 = null,

    /// Transfers the allocated theme name and clears this structure's ownership.
    pub fn takeThemeName(self: *Settings) ?[]u8 {
        const name = self.current_theme_name;
        self.current_theme_name = null;
        return name;
    }

    /// Releases the allocated theme name retained by these settings.
    pub fn deinit(self: *Settings, allocator: std.mem.Allocator) void {
        if (self.current_theme_name) |name| allocator.free(name);
        self.current_theme_name = null;
    }
};

/// Contains the detected browse mode and launcher lists prepared at boot.
pub const BrowseState = struct {
    /// Selects console-folder or flat-list browsing.
    mode: browse.BrowseMode,
    /// Owns console entries when console-folder mode is active.
    consoles: []browse.ConsoleEntry,
    /// Owns ROM entries when flat-list mode is active.
    flat_roms: []browse.RomEntry,
};

/// Owns fixed buffers used while validating and canonicalizing a resume marker.
pub const ResumeBuffers = struct {
    /// Stores the persisted system tag during marker validation.
    tag_buf: [256]u8 = undefined,
    /// Stores the persisted ROM path during marker validation.
    rom_buf: [512]u8 = undefined,
    /// Stores a canonical ROM path during identity resolution.
    canonical_rom_buf: [std.fs.max_path_bytes + 1]u8 = undefined,
};

/// Describes resume selection and any console ROM list transferred to the caller.
pub const ResumePlan = struct {
    /// Selects the startup resume action.
    action: browse.RestoreAction = .noop,
    /// Holds the validated marker when launch can resume.
    marker: ?game_launch.ValidatedMarker = null,
    /// Holds the recovered console ROM list.
    console_roms: []browse.RomEntry = &.{},
    /// Indicates whether the caller must free console_roms.
    console_roms_owned: bool = false,
};

const BootSetting = struct {
    present: bool = false,
    value: []const u8 = "",
};

fn parseBootSetting(content: []const u8, key: []const u8) BootSetting {
    var inside_section = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            inside_section = true;
            continue;
        }
        if (inside_section) continue;
        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (!std.mem.eql(u8, existing_key, key)) continue;

        const trimmed_value = std.mem.trim(u8, line[eq_idx + 1 ..], " \t\r");
        const value = if (trimmed_value.len >= 2 and
            trimmed_value[0] == '"' and trimmed_value[trimmed_value.len - 1] == '"')
            trimmed_value[1 .. trimmed_value.len - 1]
        else
            trimmed_value;
        return .{ .present = true, .value = value };
    }
    return .{};
}

fn parseViewMode(content: []const u8) view_mode.BrowseView {
    const view_setting = parseBootSetting(content, "view_mode");
    if (view_setting.present) {
        if (view_mode.BrowseView.fromSetting(view_setting.value)) |parsed| return parsed;
    }
    return .list;
}

/// Loads persisted theme, artwork, and button-layout settings.
pub fn loadSettings(io: std.Io, allocator: std.mem.Allocator) Settings {
    var result = Settings{};
    osd.setAnimationsEnabled(true);
    atlas.setFont(.exo2);
    const settings_path = device.data_path ++ "/settings.toml";
    const settings_content = settings.readFileAlloc(io, allocator, settings_path);
    if (settings_content) |content| {
        defer allocator.free(content);
        if (content.len > 0) {
            const theme_name = toml.parseSettings(content);
            if (theme_name) |name| {
                result.current_theme_name = allocator.dupe(u8, name) catch @panic("OOM");

                var themes_path_buf: [512]u8 = undefined;
                const roots = device.release_paths.Roots.fromEnvironment() catch return result;
                const themes_path = roots.themeFile(&themes_path_buf) catch return result;
                var themes_buf: [4096]u8 = undefined;
                const themes_file = std.Io.Dir.openFileAbsolute(io, themes_path, .{}) catch null;
                if (themes_file) |tf| {
                    defer tf.close(io);
                    const tn = tf.readPositionalAll(io, &themes_buf, 0) catch 0;
                    if (tn > 0) {
                        const themes = toml.parseThemesArray(allocator, themes_buf[0..tn]) catch null;
                        if (themes) |ts| {
                            defer toml.freeThemes(allocator, ts);

                            const m = theme_mod.resolveByName(name, ts);
                            result.saved_theme = m.theme;
                        }
                    }
                }
            }
            result.view_mode = parseViewMode(content);
            result.button_layout = input_map.parseSetting(content);
            result.ui_scale = settings.parseUiScale(content);
            osd.setAnimationsEnabled(settings.parseAnimations(content));
            atlas.setFont(atlas.fontFromName(settings.parseFont(content)));
        }
    }
    return result;
}

/// Scans system metadata and renders the existing fatal screen on failure.
pub fn scanSystems(allocator: std.mem.Allocator, io: std.Io, surface: *z2d.Surface, fd_int: i32) ![]argon_mod.System {
    const roots = try device.release_paths.Roots.fromEnvironment();
    var systems_path_buf: [512]u8 = undefined;
    const systems_path = try roots.systemsDir(&systems_path_buf);
    return argon_mod.scanSystems(allocator, io, systems_path) catch |e| {
        log.err("scanSystems failed");
        showFatalError(surface, io, allocator, fd_int, "scanSystems failed");
        return e;
    };
}

/// Detects browse mode, builds its lists, and renders boot failures consistently.
pub fn buildBrowseState(allocator: std.mem.Allocator, io: std.Io, systems: []const argon_mod.System, surface: *z2d.Surface, fd_int: i32) !BrowseState {
    const mode = browse.detectMode(allocator, io, device.roms_path, systems);
    if (mode == .console_folder) {
        log.info("browse mode: console_folder");
    } else {
        log.info("browse mode: flat_list");
    }

    var result = BrowseState{ .mode = mode, .consoles = &.{}, .flat_roms = &.{} };
    if (mode == .console_folder) {
        result.consoles = browse.buildConsoleList(allocator, io, device.roms_path, systems) catch |e| {
            log.err("buildConsoleList failed");
            showFatalError(surface, io, allocator, fd_int, "buildConsoleList failed");
            return e;
        };
        log.info("console list built");
    } else {
        result.flat_roms = browse.buildRomList(allocator, io, device.roms_path, systems, null) catch |e| {
            log.err("buildRomList failed");
            showFatalError(surface, io, allocator, fd_int, "buildRomList failed");
            return e;
        };
    }
    return result;
}

/// Validates the persisted marker and prepares any console ROM list for resuming.
pub fn prepareResume(allocator: std.mem.Allocator, io: std.Io, systems: []const argon_mod.System, mode: browse.BrowseMode, consoles: []browse.ConsoleEntry, flat_roms: []browse.RomEntry, buffers: *ResumeBuffers) ResumePlan {
    var result = ResumePlan{};
    if (game_launch.readValidatedMarker(systems, &buffers.tag_buf, &buffers.rom_buf)) |marker| {
        if (mode == .console_folder) {
            if (browse.findConsoleIndexByTag(consoles, marker.tag)) |console_index| {
                if (browse.buildRomList(allocator, io, consoles[console_index].rom_path, systems, consoles[console_index].system)) |roms| {
                    result.console_roms = roms;
                    result.console_roms_owned = true;
                } else |_| {
                    game_launch.clearLastGame();
                }
            }
        }
        result.action = browse.preflightResume(.{
            .mode = mode,
            .consoles = consoles,
            .flat_roms = flat_roms,
            .resume_tag = marker.tag,
            .resume_rom = marker.rom,
            .console_roms = if (mode == .console_folder) result.console_roms else null,
        }, .{ .tag = marker.tag, .rom = marker.rom });
        switch (result.action) {
            .flat, .console => result.marker = marker,
            .clear_marker, .free_then_clear_marker => game_launch.clearLastGame(),
            .noop => {},
        }
    }
    return result;
}

/// Creates the initial console-list screen with no owned ROM allocation.
pub fn initialScreen() screen_mod.Screen {
    return .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } };
}

/// Creates a ROM-browse screen that owns its recovered ROM list.
pub fn consoleResumeScreen(consoles: []const browse.ConsoleEntry, console_index: usize, roms: []browse.RomEntry, rom_index: usize) screen_mod.Screen {
    return .{ .rom_browse = .{
        .consoles = consoles,
        .console_selected = console_index,
        .console_scroll = 0,
        .roms = roms,
        .roms_owned = true,
        .selected = rom_index,
        .scroll = rom_index,
        .is_recents = false,
    } };
}

/// Resolves a resume marker's ROM path against the matching system metadata.
pub fn canonicalResumeIdentity(allocator: std.mem.Allocator, io: std.Io, systems: []const argon_mod.System, marker: game_launch.ValidatedMarker, rom_path_buf: []u8) autosave.Identity {
    const system = for (systems) |*candidate| {
        if (std.ascii.eqlIgnoreCase(marker.tag, candidate.tag)) break candidate;
    } else return .{ .system_tag = marker.tag, .rom_path = marker.rom };
    const rom_path = game_launch.resolveRunnerRomPath(allocator, io, system, marker.rom, rom_path_buf) orelse marker.rom;
    return .{ .system_tag = system.tag, .rom_path = rom_path };
}

/// Drops the composed backdrop so the plain theme background renders.
pub fn clearBackground(ctx: *input_dispatch.Ctx) void {
    ctx.background_revision +%= 1;
    ctx.bg_pixels = null;
    ctx.bg_raw_pixels = null;
}

/// Composes the saved raw core frame into launcher memory for the supplied game.
pub fn reloadBackground(ctx: *input_dispatch.Ctx, identity: autosave.Identity, bg_pixels_buf: []z2d.pixel.ARGB) void {
    clearBackground(ctx);
    var path_buf: [512]u8 = undefined;
    const core_frame_path = autosave.screenshotPath(&path_buf, ctx.autosave_state_path, identity) orelse {
        log.err("launcher: core-frame background path is too long");
        return;
    };

    var preview_settings: runner.CorePreviewSettings = .{ .scale_mode = .fit };
    var overlay_path_buf: [512]u8 = undefined;
    const system = for (ctx.systems) |*candidate| {
        if (std.ascii.eqlIgnoreCase(candidate.tag, identity.system_tag)) break candidate;
    } else null;
    if (system) |game_system| {
        const default_scale_mode: ?osd.ScaleMode = if (game_system.scale_mode) |mode|
            if (osd.isKnownScaleModeString(mode)) osd.scaleModeFromString(mode) else null
        else
            null;
        const overrides = console_settings.readConsoleOverrides(
            ctx.io,
            ctx.allocator,
            game_system.tag,
            default_scale_mode,
        );
        preview_settings = .{
            .scale_mode = overrides.scale_mode,
            .aspect_ratio_override = game_system.aspect_ratio,
            .display_effect = overrides.display_effect,
            .scaling_filter = overrides.scaling_filter,
            .overlay_path = game_launch.selectOverlayPath(
                &overlay_path_buf,
                game_system,
                overrides.scale_mode,
                overrides.overlay_index,
            ),
        };
    }

    var frame_record = screenshot.loadCoreFrameRecord(ctx.allocator, ctx.io, core_frame_path) catch |err| {
        var err_buf: [256]u8 = undefined;
        log.warn(std.fmt.bufPrint(&err_buf, "launcher: invalid core-frame background ({s})", .{@errorName(err)}) catch "launcher: invalid core-frame background");
        return;
    };
    if (frame_record) |*record| {
        defer record.deinit();
        const keep_raw = ctx.bg_raw_buf.len == bg_pixels_buf.len;
        const composed = if (keep_raw) ctx.bg_raw_buf else bg_pixels_buf;
        const destination = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(composed));
        if (!runner.renderCorePreviewWithSettings(
            ctx.allocator,
            destination,
            .{ .x = 0, .y = 0, .width = device.config.screen_width, .height = device.config.screen_height },
            record.frame,
            preview_settings,
        )) {
            log.warn("launcher: failed to compose raw core-frame background");
            return;
        }
        if (keep_raw) {
            if (!screenshot.blendRenderedBackgroundInto(bg_pixels_buf, composed, ctx.theme.background)) return;
            ctx.bg_raw_pixels = composed;
        } else if (!screenshot.blendRenderedBackground(bg_pixels_buf, ctx.theme.background)) return;
        ctx.bg_pixels = bg_pixels_buf;
        var msg_buf: [640]u8 = undefined;
        log.info(std.fmt.bufPrint(&msg_buf, "launcher: composed background from raw core frame {s}", .{core_frame_path}) catch "launcher: composed background from raw core frame");
        return;
    }

    // Fixed-size legacy captures contain only the old display framebuffer.
    if (screenshot.loadScreenshotBg(ctx.allocator, bg_pixels_buf, core_frame_path, ctx.theme.background)) {
        ctx.bg_pixels = bg_pixels_buf;
        var msg_buf: [640]u8 = undefined;
        log.info(std.fmt.bufPrint(&msg_buf, "launcher: loaded legacy background from {s}", .{core_frame_path}) catch "launcher: loaded legacy background");
        return;
    }

    var msg_buf: [640]u8 = undefined;
    log.warn(std.fmt.bufPrint(&msg_buf, "launcher: no readable background image for {s}/{s}", .{ identity.system_tag, autosave.stemForRom(identity.rom_path) }) catch "launcher: no readable background image");
}

/// Restores the latest available autosave background, or clears the current one.
pub fn reloadLatestBackground(ctx: *input_dispatch.Ctx, bg_pixels_buf: []z2d.pixel.ARGB) void {
    const identity = ctx.latestAutosave() orelse {
        ctx.background_revision +%= 1;
        ctx.bg_pixels = null;
        ctx.bg_raw_pixels = null;
        log.info("launcher: no validated latest autosave; background image unavailable");
        return;
    };
    reloadBackground(ctx, identity, bg_pixels_buf);
}

/// Draws the fatal boot message to the framebuffer and pauses before returning.
pub fn showFatalError(surface: *z2d.Surface, io: std.Io, allocator: std.mem.Allocator, fd_int: i32, message: []const u8) void {
    _ = io;
    _ = allocator;

    const buf_size = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
    const err_bg: z2d.pixel.ARGB = .{ .b = 0x1a, .g = 0x1a, .r = 0x2e, .a = 0xff };
    @memset(surface.image_surface_argb.buf, @bitCast(err_bg));

    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    const screen_width = device.config.screen_width;
    const atl = atlas.getAtlas(.regular, render_frame.FONT_SIZE);
    atlas.drawText(atl, pixels, screen_width, "FATAL ERROR:", 20.0, @floatCast(20.0 + render_frame.FONT_ASCENT_OFFSET), 0xFF0000FF);
    atlas.drawText(atl, pixels, screen_width, message, 20.0, @floatCast(44.0 + render_frame.FONT_ASCENT_OFFSET), 0xFFFFFFFF);
    const raw_bytes = std.mem.sliceAsBytes(surface.image_surface_argb.buf);
    _ = linux.pwrite(fd_int, raw_bytes.ptr, buf_size, 0);
    const sleep_ts: linux.timespec = .{ .sec = 3, .nsec = 0 };
    _ = linux.clock_nanosleep(.MONOTONIC, .{ .ABSTIME = false }, &sleep_ts, null);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const input_dispatch = ModuleTestOwner.input_dispatch;
    /// Provides the original declaration for regression tests.
    pub const parseViewMode = ModuleTestOwner.parseViewMode;
    /// Provides the original declaration for regression tests.
    pub const runner = ModuleTestOwner.runner;
    /// Provides the original declaration for regression tests.
    pub const screen_mod = ModuleTestOwner.screen_mod;
    /// Provides the original declaration for regression tests.
    pub const view_mode = ModuleTestOwner.view_mode;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
