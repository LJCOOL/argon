//! Persists markers and prepares ROM requests.

const std = @import("std");
const device = @import("device");
const argon_mod = @import("systems");
const autosave = @import("autosave");
const browse = @import("browse");
const runner = @import("runner");
const theme_mod = @import("theme");
const input = @import("input");
const console_settings = @import("console_settings");
const settings = @import("settings");
const tmpfs = @import("tmpfs");
const osd = @import("osd");
const log = @import("log");
const fs_util = @import("fs_util");
const recents = @import("recents");
const art_worker = @import("art_worker");
const linux = std.os.linux;
const input_map = @import("input_map");
var core_error_message: [320]u8 = undefined;

/// Writes resume marker; failures return silently.
pub fn writeLastGame(system_tag: []const u8, rom_path: []const u8) void {
    const fd_raw = linux.open(device.last_game_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    _ = linux.write(fd, system_tag.ptr, system_tag.len);
    _ = linux.write(fd, "\n", 1);
    _ = linux.write(fd, rom_path.ptr, rom_path.len);
    _ = linux.write(fd, "\n", 1);
}

/// Removes the resume marker without errors.
pub fn clearLastGame() void {
    _ = linux.unlinkat(linux.AT.FDCWD, device.last_game_path, 0);
}

/// Copies the current per-game autosave into the automatically maintained Restore slot.
pub fn saveRestore(allocator: std.mem.Allocator, system_tag: []const u8, stem: []const u8) bool {
    var auto_buf: [512]u8 = undefined;
    var screenshot_buf: [512]u8 = undefined;
    var slot_dir_buf: [512]u8 = undefined;
    const auto_path = std.fmt.bufPrintZ(&auto_buf, "{s}/{s}/{s}.auto", .{ device.savestates_path, system_tag, stem }) catch return false;
    const screenshot_path = std.fmt.bufPrintZ(&screenshot_buf, "{s}/{s}/{s}.screenshot.raw", .{ device.savestates_path, system_tag, stem }) catch return false;
    const slot_dir = std.fmt.bufPrintZ(&slot_dir_buf, "{s}/{s}/{s}/", .{ device.savestates_path, system_tag, stem }) catch return false;
    return runner.saveRestoreSlot(allocator, auto_path, screenshot_path, slot_dir);
}

/// Returns optional overlay path; disabled or invalid requests return null.
pub fn selectOverlayPath(buf: []u8, system: *const argon_mod.System, scale_mode: osd.ScaleMode, overlay_index: usize) ?[:0]const u8 {
    if (scale_mode == .stretch) return null;
    if (overlay_index == 0) return null;
    const array: []const []const u8 = if (osd.isIntegerFamily(scale_mode)) system.overlays_integer else system.overlays_fit;
    const real_idx = overlay_index - 1;
    if (real_idx >= array.len) return null;
    const path = device.release_paths.systemFile(buf[0 .. buf.len - 1], system.dir, array[real_idx]) catch return null;
    buf[path.len] = 0;
    return buf[0..path.len :0];
}

/// Returns an existing or generated playlist; failures return null.
pub fn generateM3u(
    allocator: std.mem.Allocator,
    io: std.Io,
    bundle_path: []const u8,
    folder_name: []const u8,
    system: *const argon_mod.System,
    m3u_path_buf: []u8,
) ?[:0]const u8 {
    var disc_names: std.ArrayList([]u8) = .empty;

    defer {
        for (disc_names.items) |d| allocator.free(d);
        disc_names.deinit(allocator);
    }

    var dir = std.Io.Dir.openDirAbsolute(io, bundle_path, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var iter = dir.iterate();
    while (iter.next(io) catch return null) |entry| {
        if (entry.kind != .file) continue;
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        const ext = browse.getExtension(entry.name) orelse continue;

        if (std.ascii.eqlIgnoreCase(ext, ".m3u")) {
            return std.fmt.bufPrintZ(m3u_path_buf, "{s}/{s}", .{ bundle_path, entry.name }) catch return null;
        }
        if (!browse.extensionMatchesSystem(ext, system)) continue;
        const MAX_DISCS: usize = 32;
        if (disc_names.items.len >= MAX_DISCS) {
            continue;
        }
        const name = allocator.dupe(u8, entry.name) catch return null;
        disc_names.append(allocator, name) catch {
            allocator.free(name);
            return null;
        };
    }

    if (disc_names.items.len == 0) return null;

    std.mem.sort([]u8, disc_names.items, {}, struct {
        fn lessThan(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lessThan);

    const m3u_path = std.fmt.bufPrintZ(m3u_path_buf, "{s}/{s}.m3u", .{ bundle_path, folder_name }) catch return null;

    const fd_raw = linux.open(m3u_path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return null;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    for (disc_names.items) |disc_name| {
        const w1: isize = @bitCast(linux.write(fd, disc_name.ptr, disc_name.len));
        const w2: isize = @bitCast(linux.write(fd, "\n", 1));
        if (w1 < 0 or @as(usize, @bitCast(w1)) != disc_name.len) return null;
        if (w2 < 0) return null;
    }

    return m3u_path;
}

/// Selects explicit, marker, or autosave launch input.
pub const LaunchSpec = union(enum) {
    explicit: struct {
        /// Target system metadata.
        system: *const argon_mod.System,
        /// Target ROM or bundle path.
        rom_path: []const u8,
        /// Requests automatic core loading.
        autoload: bool,
        /// Preserves the current autosave in Restore before launching.
        capture_restore: bool = false,
    },
    /// Selects validated marker launch.
    from_marker: ValidatedMarker,
    /// Selects a validated latest-autosave identity.
    from_autosave: autosave.Identity,
};

/// Borrows validated marker data.
pub const ValidatedMarker = struct {
    /// Validated system tag.
    tag: []const u8,
    /// Validated ROM path.
    rom: []const u8,
};

/// Validates persisted marker and copies fields into caller buffers.
pub fn readValidatedMarker(systems: []const argon_mod.System, tag_buf: []u8, rom_buf: []u8) ?ValidatedMarker {
    var marker_buf: [1100]u8 = undefined;
    const fd_raw = linux.open(device.last_game_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return null;
    const fd: i32 = @intCast(fd_i);
    const n: isize = @bitCast(linux.read(fd, &marker_buf, marker_buf.len));
    _ = linux.close(fd);
    if (n <= 0 or @as(usize, @intCast(n)) >= marker_buf.len) {
        clearLastGame();
        return null;
    }
    const content = marker_buf[0..@intCast(n)];
    if (content[content.len - 1] != '\n') {
        clearLastGame();
        return null;
    }
    const newline = std.mem.indexOfScalar(u8, content, '\n') orelse {
        clearLastGame();
        return null;
    };
    const tag = std.mem.trimEnd(u8, content[0..newline], "\r\n ");
    const rom = std.mem.trimEnd(u8, content[newline + 1 ..], "\r\n ");
    if (tag.len == 0 or rom.len == 0 or tag.len > tag_buf.len or rom.len > rom_buf.len) {
        clearLastGame();
        return null;
    }
    const system = for (systems) |*candidate| {
        if (std.ascii.eqlIgnoreCase(tag, candidate.tag)) break candidate;
    } else {
        clearLastGame();
        return null;
    };
    _ = system;
    @memcpy(tag_buf[0..tag.len], tag);
    @memcpy(rom_buf[0..rom.len], rom);
    return .{ .tag = tag_buf[0..tag.len], .rom = rom_buf[0..rom.len] };
}

const PersistencePaths = struct {
    stem: []const u8,
    save_path: [:0]const u8,
    savestate_path: [:0]const u8,
    savestate_slot_dir: [:0]const u8,
    screenshot_path: [:0]const u8,
};

/// Owns a background core and ROM prefetch for one launch.
pub const Prefetch = runner.launch_prefetch.Prefetch;

/// Resolves the system's core shared object into `buf`, checking it exists.
pub fn resolveCorePath(io: std.Io, system: *const argon_mod.System, buf: *[512]u8) error{ ProfileUnavailable, InvalidCorePath, CoreUnavailable }![:0]const u8 {
    var lower_buf: [256]u8 = undefined;
    if (system.core.len > lower_buf.len) return error.InvalidCorePath;
    const lower_core = std.ascii.lowerString(lower_buf[0..system.core.len], system.core);
    const roots = device.release_paths.Roots.fromEnvironment() catch return error.ProfileUnavailable;
    const core_path = switch (system.origin) {
        .builtin => roots.coreFile(buf[0 .. buf.len - 1], lower_core),
        .user => device.release_paths.userCoreFile(buf[0 .. buf.len - 1], system.dir, roots.profileName(), lower_core),
    } catch return error.InvalidCorePath;
    buf[core_path.len] = 0;
    const core_so_path: [:0]const u8 = buf[0..core_path.len :0];
    if (!device.release_paths.coreAvailable(io, core_so_path)) return error.CoreUnavailable;
    return core_so_path;
}

/// Starts prefetching a direct ROM's core and content; bundles and unresolved cores are skipped.
pub fn startPrefetch(prefetch: *Prefetch, allocator: std.mem.Allocator, io: std.Io, system: *const argon_mod.System, rom_path: []const u8) void {
    var core_buf: [512]u8 = undefined;
    const core_so_path = resolveCorePath(io, system, &core_buf) catch return;
    if (std.Io.Dir.openDirAbsolute(io, rom_path, .{})) |dir| {
        dir.close(io);
        return;
    } else |_| {}
    var rom_buf: [1024]u8 = undefined;
    const rom_z = std.fmt.bufPrintZ(&rom_buf, "{s}", .{rom_path}) catch return;
    prefetch.start(allocator, io, .{
        .core_name = system.core,
        .core_so_path = core_so_path,
        .rom_path = rom_z,
        .rom_extensions = system.extensions,
    });
}

/// Resolves direct ROMs and bundle directories into the path consumed by the runner.
pub fn resolveRunnerRomPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    system: *const argon_mod.System,
    rom_path: []const u8,
    path_buf: []u8,
) ?[:0]const u8 {
    var dir = std.Io.Dir.openDirAbsolute(io, rom_path, .{}) catch {
        return std.fmt.bufPrintZ(path_buf, "{s}", .{rom_path}) catch null;
    };
    dir.close(io);
    return generateM3u(allocator, io, rom_path, std.fs.path.basename(rom_path), system, path_buf);
}

/// Formats per-game persistence paths from the finalized runner ROM path.
fn persistencePaths(
    system_tag: []const u8,
    rom_z: [:0]const u8,
    save_path_buf: []u8,
    savestate_path_buf: []u8,
    savestate_slot_dir_buf: []u8,
    screenshot_path_buf: []u8,
) ?PersistencePaths {
    const stem = autosave.stemForRom(rom_z);
    return .{
        .stem = stem,
        .save_path = std.fmt.bufPrintZ(save_path_buf, "{s}/{s}/{s}.srm", .{ device.saves_path, system_tag, stem }) catch return null,
        .savestate_path = std.fmt.bufPrintZ(savestate_path_buf, "{s}/{s}/{s}.auto", .{ device.savestates_path, system_tag, stem }) catch return null,
        .savestate_slot_dir = std.fmt.bufPrintZ(savestate_slot_dir_buf, "{s}/{s}/{s}/", .{ device.savestates_path, system_tag, stem }) catch return null,
        .screenshot_path = std.fmt.bufPrintZ(screenshot_path_buf, "{s}/{s}/{s}.screenshot.raw", .{ device.savestates_path, system_tag, stem }) catch return null,
    };
}

fn publishAutosave(io: std.Io, record_path: []const u8, save_ok: bool, identity: autosave.Identity) void {
    if (!save_ok) return;
    if (!autosave.writeRecord(io, record_path, identity)) log.warn("latest autosave record unavailable");
}

/// Runs selected ROM, publishes successful autosaves, and returns marker data.
pub fn launchGame(
    allocator: std.mem.Allocator,
    io: std.Io,
    systems: []const argon_mod.System,
    in_fd_int: i32,
    theme_bg: u32,
    theme_fg: u32,
    theme_accent: u32,
    button_layout: input_map.ButtonLayout,
    banner_out: *?[]const u8,
    spec: LaunchSpec,
    prefetch: ?*Prefetch,
) ?ValidatedMarker {
    var marker_tag: []const u8 = &.{};
    var marker_rom: []const u8 = &.{};

    var target_system: *const argon_mod.System = undefined;
    var target_rom: []const u8 = &.{};
    var target_autoload = false;
    var target_capture_restore = false;
    var marker_arm = false;

    switch (spec) {
        .explicit => |e| {
            target_system = e.system;
            target_rom = e.rom_path;
            target_autoload = e.autoload;
            target_capture_restore = e.capture_restore;
        },
        .from_marker => |marker| {
            marker_arm = true;
            target_system = for (systems) |*candidate| {
                if (std.ascii.eqlIgnoreCase(marker.tag, candidate.tag)) break candidate;
            } else return null;
            target_rom = marker.rom;
            target_autoload = true;
            marker_tag = marker.tag;
            marker_rom = marker.rom;
        },
        .from_autosave => |identity| {
            target_system = for (systems) |*candidate| {
                if (std.ascii.eqlIgnoreCase(identity.system_tag, candidate.tag)) break candidate;
            } else return null;

            const canonical_identity = autosave.Identity{
                .system_tag = target_system.tag,
                .rom_path = identity.rom_path,
            };
            if (!autosave.isResumable(io, canonical_identity)) return null;
            target_rom = identity.rom_path;
            target_autoload = true;
        },
    }
    const system = target_system;
    if (system.core.len == 0) {
        if (marker_arm) clearLastGame();
        return null;
    }

    if (system.core.len > 256) {
        if (marker_arm) clearLastGame();
        return null;
    }

    var core_name_buf: [256]u8 = undefined;
    const core_name = std.fmt.bufPrintZ(&core_name_buf, "{s}", .{system.core}) catch {
        if (marker_arm) clearLastGame();
        return null;
    };

    var core_buf: [512]u8 = undefined;
    const core_so_path = resolveCorePath(io, system, &core_buf) catch |err| {
        switch (err) {
            error.ProfileUnavailable => banner_out.* = "Release profile is unavailable",
            error.InvalidCorePath => {
                if (marker_arm) clearLastGame();
                banner_out.* = "Core path is invalid";
            },
            error.CoreUnavailable => banner_out.* = std.fmt.bufPrint(&core_error_message, "Core {s} unavailable for {s}", .{ system.core, system.tag }) catch "Core unavailable",
        }
        return null;
    };
    var saves_dir_buf: [512]u8 = undefined;
    const saves_dir = std.fmt.bufPrintZ(&saves_dir_buf, "{s}/{s}/", .{ device.saves_path, system.tag }) catch {
        if (marker_arm) clearLastGame();
        return null;
    };
    var bios_dir_buf: [512]u8 = undefined;
    const bios_dir = std.fmt.bufPrintZ(&bios_dir_buf, "{s}/{s}/", .{ device.bios_path, system.tag }) catch {
        if (marker_arm) clearLastGame();
        return null;
    };
    {
        var save_dir_buf: [512]u8 = undefined;
        const save_dir = std.fmt.bufPrintZ(&save_dir_buf, "{s}/{s}", .{ device.saves_path, system.tag }) catch "";
        var ss_dir_buf: [512]u8 = undefined;
        const ss_dir = std.fmt.bufPrintZ(&ss_dir_buf, "{s}/{s}", .{ device.savestates_path, system.tag }) catch "";
        fs_util.ensureDir(io, device.saves_path);
        fs_util.ensureDir(io, device.data_path);
        fs_util.ensureDir(io, device.savestates_path);
        fs_util.ensureDir(io, save_dir);
        fs_util.ensureDir(io, ss_dir);
    }

    var rom_path_buf: [1024]u8 = undefined;
    const rom_z = resolveRunnerRomPath(allocator, io, system, target_rom, &rom_path_buf) orelse {
        if (marker_arm) clearLastGame();
        banner_out.* = "M3U path too long or no discs found";
        return null;
    };

    var save_path_buf: [512]u8 = undefined;
    var savestate_path_buf: [512]u8 = undefined;
    var savestate_slot_dir_buf: [512]u8 = undefined;
    var screenshot_path_buf: [512]u8 = undefined;
    const paths = persistencePaths(system.tag, rom_z, &save_path_buf, &savestate_path_buf, &savestate_slot_dir_buf, &screenshot_path_buf) orelse {
        if (marker_arm) clearLastGame();
        return null;
    };
    const stem = paths.stem;
    const save_path = paths.save_path;
    const savestate_path = paths.savestate_path;
    const savestate_slot_dir = paths.savestate_slot_dir;
    const screenshot_path = paths.screenshot_path;

    if (target_capture_restore and !saveRestore(allocator, system.tag, stem)) {
        log.warn("restore snapshot unavailable; continuing launch");
    }

    // Resume launch requires both ROM and savestate files.
    if (marker_arm) {
        const rc_rom_ok: bool = blk: {
            const fd_r: isize = @bitCast(linux.open(rom_z.ptr, .{ .ACCMODE = .RDONLY }, 0));
            if (fd_r < 0) break :blk false;
            _ = linux.close(@intCast(fd_r));
            break :blk true;
        };
        const rc_ss_ok: bool = blk: {
            const fd_r: isize = @bitCast(linux.open(savestate_path.ptr, .{ .ACCMODE = .RDONLY }, 0));
            if (fd_r < 0) break :blk false;
            _ = linux.close(@intCast(fd_r));
            break :blk true;
        };
        if (!rc_rom_ok or !rc_ss_ok) {
            clearLastGame();
            return null;
        }
    }

    if (!marker_arm) {
        writeLastGame(system.tag, rom_z);
        recents.recordRecent(io, device.recents_path, system.tag, rom_z);
    }

    var sm_fb_buf: [96]u8 = undefined;
    const default_scale_mode: ?osd.ScaleMode = if (system.scale_mode) |sm| blk: {
        if (!osd.isKnownScaleModeString(sm)) {
            const fb_msg = std.fmt.bufPrint(&sm_fb_buf, "scale_mode '{s}' not implemented; falling back to fit", .{sm}) catch "scale_mode not implemented; falling back to fit";
            log.warn(fb_msg);
        }
        break :blk osd.scaleModeFromString(sm);
    } else null;
    const native_effect = console_settings.nativeEffect(system.display_effect);
    var overrides = console_settings.readConsoleOverrides(io, allocator, system.tag, default_scale_mode, native_effect);
    overrides.scale_mode = osd.resolveScaleMode(overrides.scale_mode, system.overscale);
    var overlay_path_buf: [512]u8 = undefined;
    const overlay_path = selectOverlayPath(&overlay_path_buf, system, overrides.scale_mode, overrides.overlay_index);

    const prefetched = if (prefetch) |pending_prefetch| pending_prefetch.claim(core_so_path, rom_z) else null;
    art_worker.art_worker.park();
    const run_result = runner.runGame(allocator, .{
        .prefetched = prefetched,
        .core_name = core_name,
        .rom_path = rom_z,
        .rom_extensions = system.extensions,
        .core_so_path = core_so_path,
        .save_path = save_path,
        .saves_dir = saves_dir,
        .bios_dir = bios_dir,
        .savestate_path = savestate_path,
        .savestate_slot_dir = savestate_slot_dir,
        .screenshot_path = screenshot_path,
        .theme_background = theme_bg,
        .theme_foreground = theme_fg,
        .theme_accent = theme_accent,
        .button_layout = button_layout,
        .touch_controls = system.touch_controls,
        .n64_control_layouts = system.n64_control_layouts,
        .autoload = target_autoload,
        .console = overrides,
        .ui_scale = readUiScale(io, allocator),
        .aspect_ratio_override = system.aspect_ratio,
        .core_options = system.core_options,
        .requires_bios = system.requires_bios,
        .overlay_path = overlay_path,
        .overlay_enabled = overrides.overlay_index > 0,
        .overlay_fit_paths = system.overlays_fit,
        .overlay_integer_paths = system.overlays_integer,
        .overscale_allowed = system.overscale,
        .native_display_effect = native_effect,
        .system_tag = system.tag,
        .system_dir = system.dir,
        .io = io,
    });

    if (run_result.launch_error) |message| banner_out.* = message;

    publishAutosave(io, device.last_autosave_path, run_result.autosave_saved, .{ .system_tag = system.tag, .rom_path = rom_z });

    if (!art_worker.art_worker.@"resume"()) log.err("art worker resume failed");
    input.drainInput(in_fd_int);

    osd.resetAnimState();
    _ = tmpfs.readVolume();
    _ = tmpfs.readBrightness();

    if (!runner.wasShutdownRequested()) {
        clearLastGame();
    }

    if (marker_arm) {
        return .{ .tag = marker_tag, .rom = marker_rom };
    }
    return .{ .tag = system.tag, .rom = target_rom };
}

/// Reads the persisted UI scale at launch so mid-session changes apply.
fn readUiScale(io: std.Io, allocator: std.mem.Allocator) ?u8 {
    const content = settings.readFileAlloc(io, allocator, device.data_path ++ "/settings.toml") orelse return null;
    defer allocator.free(content);
    return settings.parseUiScale(content);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const argon_mod = ModuleTestOwner.argon_mod;
    /// Provides the original declaration for regression tests.
    pub const autosave = ModuleTestOwner.autosave;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const persistencePaths = ModuleTestOwner.persistencePaths;
    /// Provides the original declaration for regression tests.
    pub const publishAutosave = ModuleTestOwner.publishAutosave;
} else struct {};
