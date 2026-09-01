//! Builds console and ROM browsing lists.

const std = @import("std");
const argon_mod = @import("argon");
const display = @import("display");
const log = @import("log");

const MATCHABLE_THRESHOLD: usize = 10;
const MAX_SCAN_COUNT: usize = MATCHABLE_THRESHOLD + 1;

const WarningSink = *const fn ([]const u8) void;

const ScanFaults = struct {
    root_open_failure: bool = false,
    root_iteration_failure_after: ?usize = null,
    bundle_open_failure: ?[]const u8 = null,
    bundle_open_failure_all: bool = false,
    bundle_iteration_failure: ?[]const u8 = null,
    bundle_iteration_failure_all: bool = false,
    direct_file_read_failure: ?[]const u8 = null,
    direct_file_read_failure_all: bool = false,
    bundle_child_read_failure: ?[]const u8 = null,
    bundle_child_read_failure_all: bool = false,
    bundle_path_alloc_failure: bool = false,
};

const ScanResult = struct {
    count: usize = 0,
    ignored: usize = 0,
    visited: usize = 0,
    incomplete: bool = false,
};

const ProjectionFaults = struct {
    unavailable_entry: ?[]const u8 = null,
    bundle_open_failure: ?BundleOpenFailure = null,
};

const BundleOpenFailure = enum { file_not_found, not_dir, access_denied, unexpected };

/// Represents startup restoration without mutating launcher state.
pub const RestoreAction = union(enum) {
    noop,
    clear_marker,
    free_then_clear_marker,
    flat: usize,
    console: struct { console_index: usize, rom_index: usize },
};

/// Borrows projections and marker data for startup restoration.
pub const RestoreInput = struct {
    /// Browse layout used for restoration.
    mode: BrowseMode,
    /// Borrowed console projection.
    consoles: []const ConsoleEntry,
    /// Borrowed flat ROM projection.
    flat_roms: []const RomEntry,
    /// Persisted system tag.
    resume_tag: []const u8,
    /// Persisted ROM path.
    resume_rom: []const u8,
    /// Borrowed console-folder projection.
    console_roms: ?[]const RomEntry = null,
};

/// Carries validated marker values for restoration.
pub const ResumeCandidate = struct {
    /// Validated system tag.
    tag: []const u8,
    /// Validated ROM path.
    rom: []const u8,
};

/// Selects the launcher browsing layout.
pub const BrowseMode = enum { console_folder, flat_list };

/// Owns one console entry and its allocated paths.
pub const ConsoleEntry = struct {
    /// Allocated display label.
    display_name: []u8,
    /// Borrowed system metadata.
    system: *const argon_mod.System,
    /// Allocated console directory path.
    rom_path: []u8,
};

/// Owns one ROM or bundle entry and paths.
pub const RomEntry = struct {
    /// Allocated display label.
    display_name: []u8,
    /// Allocated ROM or bundle path.
    file_path: []u8,
    /// Borrowed system metadata.
    system: *const argon_mod.System,
    /// Bundle classification flag.
    is_bundle: bool,
};

/// Scans matchable ROMs; incomplete or over-cap scans select folders.
pub fn detectMode(allocator: std.mem.Allocator, io: std.Io, roms_path: []const u8, systems: []const argon_mod.System) BrowseMode {
    const result = scanMatchableEntries(allocator, io, roms_path, systems, .{}, log.warn);
    const mode: BrowseMode = if (result.incomplete or result.count > MATCHABLE_THRESHOLD)
        .console_folder
    else
        .flat_list;
    var buf: [128]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "browse mode scan: roms={d} ignored={d} incomplete={} mode={s}", .{
        result.count,
        result.ignored,
        result.incomplete,
        @tagName(mode),
    }) catch "browse mode scan complete";
    log.info(msg);
    return mode;
}

fn scanMatchableEntries(
    allocator: std.mem.Allocator,
    io: std.Io,
    roms_path: []const u8,
    systems: []const argon_mod.System,
    faults: ScanFaults,
    warning_sink: WarningSink,
) ScanResult {
    var result = ScanResult{};
    if (faults.root_open_failure) {
        recordIgnored(&result);
        emitScanWarning(result, warning_sink);
        return result;
    }

    var dir = std.Io.Dir.openDirAbsolute(io, roms_path, .{ .iterate = true }) catch {
        recordIgnored(&result);
        emitScanWarning(result, warning_sink);
        return result;
    };
    defer dir.close(io);

    var iter = dir.iterate();
    while (true) {
        const next = iter.next(io) catch {
            result.incomplete = true;
            break;
        };
        const entry = next orelse break;
        if (faults.root_iteration_failure_after) |after| {
            if (result.visited >= after) {
                result.incomplete = true;
                break;
            }
        }
        // Cap scan counters to bound diagnostic work.
        result.visited = @min(MAX_SCAN_COUNT, result.visited + 1);
        if (entry.name.len == 0 or entry.name[0] == '.') continue;

        if (entry.kind == .directory) {
            const bundle_open_failed = faults.bundle_open_failure_all or if (faults.bundle_open_failure) |name| blk: {
                break :blk std.mem.eql(u8, name, entry.name);
            } else false;
            if (bundle_open_failed) {
                recordIgnored(&result);
                continue;
            }
            if (faults.bundle_path_alloc_failure) {
                recordIgnored(&result);
                continue;
            }
            const bundle_path = std.fmt.allocPrint(allocator, "{s}/{s}", .{ roms_path, entry.name }) catch {
                recordIgnored(&result);
                continue;
            };
            defer allocator.free(bundle_path);
            result.count = @min(MAX_SCAN_COUNT, result.count + scanBundle(
                allocator,
                io,
                bundle_path,
                entry.name,
                systems,
                findConsoleFolderSystem(systems, entry.name),
                faults,
                &result,
            ));
        } else {
            const ext = getExtension(entry.name) orelse continue;
            if (isArtworkSidecar(io, roms_path, entry.name, systems)) continue;
            if (findSystemByExtension(systems, ext) == null) continue;
            const direct_file_failed = faults.direct_file_read_failure_all or if (faults.direct_file_read_failure) |name| blk: {
                break :blk std.mem.eql(u8, name, entry.name);
            } else false;
            if (direct_file_failed) {
                recordIgnored(&result);
                continue;
            }
            var file = dir.openFile(io, entry.name, .{}) catch {
                recordIgnored(&result);
                continue;
            };
            file.close(io);
            result.count = @min(MAX_SCAN_COUNT, result.count + 1);
        }
        if (result.count == MAX_SCAN_COUNT) break;
    }
    emitScanWarning(result, warning_sink);
    return result;
}

fn scanBundle(
    allocator: std.mem.Allocator,
    io: std.Io,
    bundle_path: []const u8,
    bundle_name: []const u8,
    systems: []const argon_mod.System,
    bundle_system: ?*const argon_mod.System,
    faults: ScanFaults,
    result: *ScanResult,
) usize {
    _ = allocator;
    const bundle_iteration_failed = faults.bundle_iteration_failure_all or if (faults.bundle_iteration_failure) |name| blk: {
        break :blk std.mem.eql(u8, name, bundle_name);
    } else false;
    if (bundle_iteration_failed) {
        recordIgnored(result);
        return 0;
    }
    var dir = std.Io.Dir.openDirAbsolute(io, bundle_path, .{ .iterate = true }) catch {
        recordIgnored(result);
        return 0;
    };
    defer dir.close(io);
    var iter = dir.iterate();
    var count: usize = 0;
    while (iter.next(io) catch {
        recordIgnored(result);
        return count;
    }) |entry| {
        if (entry.kind != .file or entry.name.len == 0 or entry.name[0] == '.') continue;
        const ext = getExtension(entry.name) orelse continue;
        if (bundle_system) |system| {
            if (!extensionMatchesSystem(ext, system)) continue;
        } else {
            if (isArtworkSidecar(io, bundle_path, entry.name, systems)) continue;
            if (findSystemByExtension(systems, ext) == null) continue;
        }
        const bundle_child_failed = faults.bundle_child_read_failure_all or if (faults.bundle_child_read_failure) |name| blk: {
            break :blk std.mem.eql(u8, name, entry.name);
        } else false;
        if (bundle_child_failed) {
            recordIgnored(result);
            continue;
        }
        var file = dir.openFile(io, entry.name, .{}) catch {
            recordIgnored(result);
            continue;
        };
        file.close(io);
        count += 1;
        if (count == MAX_SCAN_COUNT) break;
    }
    return count;
}

fn recordIgnored(result: *ScanResult) void {
    result.ignored = @min(MAX_SCAN_COUNT, result.ignored + 1);
}

fn emitScanWarning(result: ScanResult, warning_sink: WarningSink) void {
    if (result.ignored == 0 and !result.incomplete) return;
    var buf: [128]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "browse scan: ignored={d} visited={d} incomplete={}", .{ result.ignored, result.visited, result.incomplete }) catch "browse scan warning";
    warning_sink(msg);
}

fn extractLastTag(name: []const u8) ?[]const u8 {
    const lparen = std.mem.lastIndexOfScalar(u8, name, '(') orelse return null;
    const rparen = std.mem.indexOfScalarPos(u8, name, lparen + 1, ')') orelse return null;
    return name[lparen + 1 .. rparen];
}

/// Builds sorted console entries; known directory errors return empty.
pub fn buildConsoleList(allocator: std.mem.Allocator, io: std.Io, roms_path: []const u8, systems: []const argon_mod.System) ![]ConsoleEntry {
    var dir = std.Io.Dir.openDirAbsolute(io, roms_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir, error.AccessDenied => return allocator.dupe(ConsoleEntry, &.{}),
        else => return err,
    };
    defer dir.close(io);

    var list: std.ArrayList(ConsoleEntry) = .empty;
    errdefer {
        for (list.items) |*e| freeConsoleEntry(allocator, e);
        list.deinit(allocator);
    }

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        if (entry.name.len == 0 or entry.name[0] == '.') continue;

        const matched_system = findConsoleFolderSystem(systems, entry.name) orelse continue;

        const dn = try display.cleanDisplayName(allocator, entry.name);
        errdefer allocator.free(dn);

        const rom_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ roms_path, entry.name });
        errdefer allocator.free(rom_path);

        try list.append(allocator, ConsoleEntry{
            .display_name = dn,
            .system = matched_system,
            .rom_path = rom_path,
        });
    }

    std.mem.sort(ConsoleEntry, list.items, {}, struct {
        fn lessThan(_: void, a: ConsoleEntry, b: ConsoleEntry) bool {
            return std.mem.lessThan(u8, a.display_name, b.display_name);
        }
    }.lessThan);

    return list.toOwnedSlice(allocator);
}

fn freeConsoleEntry(allocator: std.mem.Allocator, e: *ConsoleEntry) void {
    allocator.free(e.display_name);
    allocator.free(e.rom_path);
}

/// Frees console entries and their allocated fields.
pub fn freeConsoleList(allocator: std.mem.Allocator, list: []ConsoleEntry) void {
    for (list) |*e| freeConsoleEntry(allocator, @constCast(e));
    allocator.free(list);
}

/// Builds sorted ROM entries and flattens recognized console folders.
pub fn buildRomList(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir_path: []const u8,
    systems: []const argon_mod.System,
    console_system: ?*const argon_mod.System,
) ![]RomEntry {
    return buildRomListWithFaults(allocator, io, dir_path, systems, console_system, .{});
}

fn buildRomListWithFaults(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir_path: []const u8,
    systems: []const argon_mod.System,
    console_system: ?*const argon_mod.System,
    faults: ProjectionFaults,
) ![]RomEntry {
    var dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir, error.AccessDenied => return allocator.dupe(RomEntry, &.{}),
        else => return err,
    };
    defer dir.close(io);

    var list: std.ArrayList(RomEntry) = .empty;
    errdefer {
        for (list.items) |*e| freeRomEntry(allocator, e);
        list.deinit(allocator);
    }

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;

        if (entry.kind == .directory) {
            if (faults.unavailable_entry) |name| {
                if (std.mem.eql(u8, name, entry.name)) continue;
            }
            const bundle_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
            errdefer allocator.free(bundle_path);

            if (console_system == null) {
                if (findConsoleFolderSystem(systems, entry.name)) |folder_system| {
                    var child_roms = try buildRomListWithFaults(allocator, io, bundle_path, systems, folder_system, faults);
                    var transferred: usize = 0;
                    errdefer {
                        for (child_roms[transferred..]) |*rom| freeRomEntry(allocator, rom);
                        allocator.free(child_roms);
                    }
                    // Transfer child entries before freeing their slice.
                    for (child_roms) |rom| {
                        try list.append(allocator, rom);
                        transferred += 1;
                    }
                    allocator.free(child_roms);
                    allocator.free(bundle_path);
                    continue;
                }
            }

            const matched: ?*const argon_mod.System = if (console_system) |cc|
                (if (try bundleContainsSystem(io, bundle_path, cc, systems, faults)) cc else null)
            else
                try findSystemForBundleWithFaults(allocator, io, bundle_path, systems, faults);

            if (matched == null) {
                allocator.free(bundle_path);
                continue;
            }

            const dn = try display.cleanDisplayName(allocator, entry.name);
            errdefer allocator.free(dn);

            try list.append(allocator, RomEntry{
                .display_name = dn,
                .file_path = bundle_path,
                .system = matched.?,
                .is_bundle = true,
            });
        } else {
            const ext = getExtension(entry.name) orelse continue;
            if (isArtworkSidecar(io, dir_path, entry.name, systems)) continue;

            const matched_system = if (console_system) |cc|
                (if (extensionMatchesSystem(ext, cc)) cc else null)
            else
                findSystemByExtension(systems, ext);

            if (matched_system == null) continue;

            if (faults.unavailable_entry) |name| {
                if (std.mem.eql(u8, name, entry.name)) continue;
            }

            var file = dir.openFile(io, entry.name, .{}) catch continue;
            file.close(io);

            const file_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
            errdefer allocator.free(file_path);

            const dn = try display.cleanDisplayName(allocator, entry.name);
            errdefer allocator.free(dn);

            try list.append(allocator, RomEntry{
                .display_name = dn,
                .file_path = file_path,
                .system = matched_system.?,
                .is_bundle = false,
            });
        }
    }

    std.mem.sort(RomEntry, list.items, {}, struct {
        fn lessThan(_: void, a: RomEntry, b: RomEntry) bool {
            return std.mem.lessThan(u8, a.display_name, b.display_name);
        }
    }.lessThan);

    return list.toOwnedSlice(allocator);
}

fn freeRomEntry(allocator: std.mem.Allocator, e: *RomEntry) void {
    allocator.free(e.display_name);
    allocator.free(e.file_path);
}

/// Frees ROM entries and their allocated fields.
pub fn freeRomList(allocator: std.mem.Allocator, list: []RomEntry) void {
    for (list) |*e| freeRomEntry(allocator, @constCast(e));
    allocator.free(list);
}

fn findSystemByTag(systems: []const argon_mod.System, tag: []const u8) ?*const argon_mod.System {
    for (systems) |*system| {
        if (std.ascii.eqlIgnoreCase(tag, system.tag)) return system;
    }
    return null;
}

fn findSystemByName(systems: []const argon_mod.System, name: []const u8) ?*const argon_mod.System {
    for (systems) |*system| {
        if (std.ascii.eqlIgnoreCase(name, system.name)) return system;
    }
    return null;
}

/// Finds a console by case-insensitive system tag.
pub fn findConsoleIndexByTag(consoles: []const ConsoleEntry, tag: []const u8) ?usize {
    for (consoles, 0..) |console, index| {
        if (std.ascii.eqlIgnoreCase(console.system.tag, tag)) return index;
    }
    return null;
}

/// Resolves a folder tag or name to system metadata.
pub fn findConsoleFolderSystem(systems: []const argon_mod.System, folder_name: []const u8) ?*const argon_mod.System {
    if (extractLastTag(folder_name)) |tag| {
        if (findSystemByTag(systems, tag)) |system| return system;
        if (findSystemByName(systems, tag)) |system| return system;
    }
    if (findSystemByTag(systems, folder_name)) |system| return system;
    return findSystemByName(systems, folder_name);
}

/// Returns whether a bundle names a tagged console folder.
pub fn isConsoleFolderEntry(systems: []const argon_mod.System, entry: RomEntry) bool {
    if (!entry.is_bundle) return false;
    return findConsoleFolderSystem(systems, std.fs.path.basename(entry.file_path)) != null;
}

/// Finds a ROM by exact stored path; returns null when absent.
pub fn findExactRomIndex(roms: []const RomEntry, path: []const u8) ?usize {
    for (roms, 0..) |rom, index| {
        if (std.mem.eql(u8, rom.file_path, path)) return index;
    }
    return null;
}

/// Selects restoration for the persisted marker and current mode.
pub fn restoreNavigation(input: RestoreInput) RestoreAction {
    return preflightResume(input, .{ .tag = input.resume_tag, .rom = input.resume_rom });
}

/// Selects a mode-compatible action without changing launcher state.
pub fn preflightResume(input: RestoreInput, candidate: ResumeCandidate) RestoreAction {
    return switch (input.mode) {
        .flat_list => {
            for (input.flat_roms, 0..) |rom, index| {
                if (std.mem.eql(u8, rom.file_path, candidate.rom) and std.ascii.eqlIgnoreCase(rom.system.tag, candidate.tag)) {
                    return .{ .flat = index };
                }
            }
            return .clear_marker;
        },
        .console_folder => {
            const console_index = findConsoleIndexByTag(input.consoles, candidate.tag) orelse return .clear_marker;
            const roms = input.console_roms orelse return .clear_marker;
            for (roms, 0..) |rom, index| {
                if (std.mem.eql(u8, rom.file_path, candidate.rom) and std.ascii.eqlIgnoreCase(rom.system.tag, candidate.tag)) {
                    return .{ .console = .{ .console_index = console_index, .rom_index = index } };
                }
            }
            return .free_then_clear_marker;
        },
    };
}

fn findSystemByExtension(systems: []const argon_mod.System, ext: []const u8) ?*const argon_mod.System {
    for (systems) |*system| {
        if (extensionMatchesSystem(ext, system)) return system;
    }
    return null;
}

/// Returns whether an extension matches system metadata.
pub fn extensionMatchesSystem(ext: []const u8, system: *const argon_mod.System) bool {
    for (system.extensions) |system_ext| {
        if (std.ascii.eqlIgnoreCase(ext, system_ext)) return true;
    }
    return false;
}

/// Returns the final dot-prefixed extension, when present.
pub fn getExtension(name: []const u8) ?[]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    return name[dot..];
}

fn isArtworkSidecar(io: std.Io, dir_path: []const u8, file_name: []const u8, systems: []const argon_mod.System) bool {
    const ext = getExtension(file_name) orelse return false;
    if (!std.ascii.eqlIgnoreCase(ext, ".png")) return false;

    if (findConsoleFolderSystem(systems, std.fs.path.basename(dir_path))) |system| {
        if (!extensionMatchesSystem(ext, system)) return true;
    }

    var dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{}) catch return false;
    defer dir.close(io);

    const stem = file_name[0 .. file_name.len - ext.len];
    var sibling_buf: [std.fs.max_path_bytes]u8 = undefined;
    for (systems) |system| {
        for (system.extensions) |system_ext| {
            if (std.ascii.eqlIgnoreCase(system_ext, ".png")) continue;
            const sibling = std.fmt.bufPrint(&sibling_buf, "{s}{s}", .{ stem, system_ext }) catch continue;
            var file = dir.openFile(io, sibling, .{}) catch continue;
            file.close(io);
            return true;
        }
    }
    return false;
}

fn bundleContainsSystem(
    io: std.Io,
    bundle_path: []const u8,
    system: *const argon_mod.System,
    systems: []const argon_mod.System,
    faults: ProjectionFaults,
) !bool {
    var dir = openBundleDirectory(io, bundle_path, faults.bundle_open_failure) catch |err| switch (err) {
        error.FileNotFound, error.NotDir, error.AccessDenied => return false,
        else => return err,
    };
    defer dir.close(io);
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        if (isArtworkSidecar(io, bundle_path, entry.name, systems)) continue;
        const ext = getExtension(entry.name) orelse continue;
        if (!extensionMatchesSystem(ext, system)) continue;
        if (faults.unavailable_entry) |name| {
            if (std.mem.eql(u8, name, entry.name)) continue;
        }
        var file = dir.openFile(io, entry.name, .{}) catch continue;
        file.close(io);
        return true;
    }
    return false;
}

fn findSystemForBundle(allocator: std.mem.Allocator, io: std.Io, bundle_path: []const u8, systems: []const argon_mod.System) !?*const argon_mod.System {
    return findSystemForBundleWithFaults(allocator, io, bundle_path, systems, .{});
}

fn findSystemForBundleWithFaults(
    allocator: std.mem.Allocator,
    io: std.Io,
    bundle_path: []const u8,
    systems: []const argon_mod.System,
    faults: ProjectionFaults,
) !?*const argon_mod.System {
    _ = allocator;
    var dir = openBundleDirectory(io, bundle_path, faults.bundle_open_failure) catch |err| switch (err) {
        error.FileNotFound, error.NotDir, error.AccessDenied => return null,
        else => return err,
    };
    defer dir.close(io);

    const bundle_system = findConsoleFolderSystem(systems, std.fs.path.basename(bundle_path));
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        if (faults.unavailable_entry) |name| {
            if (std.mem.eql(u8, name, entry.name)) continue;
        }
        if (isArtworkSidecar(io, bundle_path, entry.name, systems)) continue;
        const ext = getExtension(entry.name) orelse continue;
        const matched = if (bundle_system) |system|
            if (extensionMatchesSystem(ext, system)) system else null
        else
            findSystemByExtension(systems, ext);
        if (matched == null) continue;
        var file = dir.openFile(io, entry.name, .{}) catch continue;
        file.close(io);
        return matched;
    }
    return null;
}

fn openBundleDirectory(io: std.Io, bundle_path: []const u8, failure: ?BundleOpenFailure) !std.Io.Dir {
    if (failure) |fault| {
        return switch (fault) {
            .file_not_found => error.FileNotFound,
            .not_dir => error.NotDir,
            .access_denied => error.AccessDenied,
            .unexpected => error.UnexpectedBundleOpen,
        };
    }
    return std.Io.Dir.openDirAbsolute(io, bundle_path, .{ .iterate = true });
}

var browse_test_ext = [_][]u8{@constCast(".gb")};
var browse_pico_ext = [_][]u8{ @constCast(".p8"), @constCast(".png") };
var browse_warning_calls: usize = 0;
var browse_warning_buf: [128]u8 = undefined;
var browse_warning_len: usize = 0;

fn recordBrowseWarning(message: []const u8) void {
    browse_warning_calls += 1;
    browse_warning_len = @min(message.len, browse_warning_buf.len);
    @memcpy(browse_warning_buf[0..browse_warning_len], message[0..browse_warning_len]);
}

fn browseTestSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = browse_test_ext[0..],
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

fn browsePicoSystem() argon_mod.System {
    return .{
        .tag = @constCast("PICO8"),
        .name = @constCast("PICO-8"),
        .core = @constCast("fake08_miyoomini"),
        .extensions = browse_pico_ext[0..],
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

fn browseTestRoot(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    const n = try tmp.dir.realPath(std.testing.io, buf);
    return buf[0..n];
}

fn writeBrowseFiles(tmp: *std.testing.TmpDir, count: usize) !void {
    var name_buf: [32]u8 = undefined;
    for (0..count) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "game-{d}.gb", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = name, .data = "rom" });
    }
}

fn writeBrowseBundles(tmp: *std.testing.TmpDir, count: usize, with_child: bool) !void {
    var name_buf: [32]u8 = undefined;
    var child_buf: [64]u8 = undefined;
    for (0..count) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "bundle-{d}", .{i});
        try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, name);
        if (with_child) {
            const child = try std.fmt.bufPrint(&child_buf, "{s}/game.gb", .{name});
            try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = child, .data = "rom" });
        }
    }
}

fn writeTaggedBrowseFolders(tmp: *std.testing.TmpDir, count: usize) !void {
    var name_buf: [32]u8 = undefined;
    var child_buf: [64]u8 = undefined;
    for (0..count) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "Console {d} (GB)", .{i});
        try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, name);
        const child = try std.fmt.bufPrint(&child_buf, "{s}/game.gb", .{name});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = child, .data = "rom" });
    }
}

fn writeBrowseBundleFiles(tmp: *std.testing.TmpDir, count: usize) !void {
    var child_buf: [64]u8 = undefined;
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Console (GB)");
    for (0..count) |i| {
        const child = try std.fmt.bufPrint(&child_buf, "Console (GB)/game-{d}.gb", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = child, .data = "rom" });
    }
}

fn writeBrowseArtworkBundles(tmp: *std.testing.TmpDir, count: usize) !void {
    var rom_buf: [64]u8 = undefined;
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GB (Game Boy)");
    for (0..count) |i| {
        const rom = try std.fmt.bufPrint(&rom_buf, "GB (Game Boy)/game-{d}.gb", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = rom, .data = "rom" });
        const art = try std.fmt.bufPrint(&rom_buf, "GB (Game Boy)/cover-{d}.png", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = art, .data = "art" });
    }
}

fn expectBoundedIgnoredScan(faults: ScanFaults, with_bundles: bool) !void {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    if (with_bundles) {
        try writeBrowseBundles(&tmp, MAX_SCAN_COUNT + 5, faults.bundle_child_read_failure_all);
    } else {
        try writeBrowseFiles(&tmp, MAX_SCAN_COUNT + 5);
    }
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, faults, recordBrowseWarning);
    try std.testing.expectEqual(MAX_SCAN_COUNT, result.ignored);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "ignored=11") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "visited=11") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "bundle-") == null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "game-") == null);
}

test "browse detection uses the ten-entry boundary" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};

    var ten_tmp = std.testing.tmpDir(.{});
    defer ten_tmp.cleanup();
    try writeBrowseFiles(&ten_tmp, 10);
    var ten_buf: [std.fs.max_path_bytes]u8 = undefined;
    const ten_root = try browseTestRoot(&ten_tmp, &ten_buf);
    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, ten_root, &systems));

    var eleven_tmp = std.testing.tmpDir(.{});
    defer eleven_tmp.cleanup();
    try writeBrowseFiles(&eleven_tmp, 11);
    var eleven_buf: [std.fs.max_path_bytes]u8 = undefined;
    const eleven_root = try browseTestRoot(&eleven_tmp, &eleven_buf);
    try std.testing.expectEqual(.console_folder, detectMode(std.testing.allocator, std.testing.io, eleven_root, &systems));
}

test "browse detection keeps nine tagged folders flat" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTaggedBrowseFolders(&tmp, 9);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, root, &systems));
}

test "browse detection counts ROM files inside a console folder" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};

    var nine_tmp = std.testing.tmpDir(.{});
    defer nine_tmp.cleanup();
    try writeBrowseBundleFiles(&nine_tmp, 9);
    var nine_buf: [std.fs.max_path_bytes]u8 = undefined;
    const nine_root = try browseTestRoot(&nine_tmp, &nine_buf);
    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, nine_root, &systems));

    var eleven_tmp = std.testing.tmpDir(.{});
    defer eleven_tmp.cleanup();
    try writeBrowseBundleFiles(&eleven_tmp, 11);
    var eleven_buf: [std.fs.max_path_bytes]u8 = undefined;
    const eleven_root = try browseTestRoot(&eleven_tmp, &eleven_buf);
    try std.testing.expectEqual(.console_folder, detectMode(std.testing.allocator, std.testing.io, eleven_root, &systems));
}

test "browse detection ignores artwork PNG sidecars" {
    const gb = browseTestSystem();
    const pico = browsePicoSystem();
    const systems = [_]argon_mod.System{ gb, pico };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeBrowseArtworkBundles(&tmp, 10);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, root, &systems));

    const roms = try buildRomList(std.testing.allocator, std.testing.io, root, &systems, null);
    defer freeRomList(std.testing.allocator, roms);
    try std.testing.expectEqual(@as(usize, 10), roms.len);
    for (roms) |rom| {
        try std.testing.expectEqualStrings("GB", rom.system.tag);
        try std.testing.expect(!rom.is_bundle);
    }

    var pico_tmp = std.testing.tmpDir(.{});
    defer pico_tmp.cleanup();
    try std.Io.Dir.writeFile(pico_tmp.dir, std.testing.io, .{ .sub_path = "cart.p8.png", .data = "cart" });
    var pico_buf: [std.fs.max_path_bytes]u8 = undefined;
    const pico_root = try browseTestRoot(&pico_tmp, &pico_buf);
    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, pico_root, &systems));
}

test "browse detection keeps mixed roots flat" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTaggedBrowseFolders(&tmp, 1);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "direct.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, root, &systems));
}

test "browse scanner preserves visible matching semantics" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "visible.GB", .data = "rom" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = ".hidden.gb", .data = "rom" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "notes.txt", .data = "text" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle/nested");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/nested/deeper.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "nested-only/deeper");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "nested-only/deeper/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{}, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 2), result.count);
    try std.testing.expectEqual(@as(usize, 0), browse_warning_calls);
}

test "browse scanner applies bounded warning policy to failures" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "good.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{
        .direct_file_read_failure = "good.gb",
        .bundle_iteration_failure = "bundle",
    }, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 0), result.count);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "ignored=2") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "visited=2") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "good.gb") == null);

    browse_warning_calls = 0;
    const incomplete = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{
        .root_iteration_failure_after = 0,
    }, recordBrowseWarning);
    try std.testing.expect(incomplete.incomplete);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
}

test "browse scanner bounds ignored diagnostics for every failure category" {
    try expectBoundedIgnoredScan(.{ .direct_file_read_failure_all = true }, false);
    try expectBoundedIgnoredScan(.{ .bundle_open_failure_all = true }, true);
    try expectBoundedIgnoredScan(.{ .bundle_path_alloc_failure = true }, true);
    try expectBoundedIgnoredScan(.{ .bundle_iteration_failure_all = true }, true);
    try expectBoundedIgnoredScan(.{ .bundle_child_read_failure_all = true }, true);
}

test "browse scanner bounds root-open diagnostics" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, "/missing", &systems, .{ .root_open_failure = true }, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 1), result.ignored);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
}

test "browse scanner ignores inaccessible bundle children" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{
        .bundle_child_read_failure = "game.gb",
    }, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 0), result.count);
    try std.testing.expectEqual(@as(usize, 1), result.ignored);
}

test "restoreNavigation requires exact mode-compatible membership" {
    const system = browseTestSystem();
    var consoles = [_]ConsoleEntry{.{
        .display_name = @constCast("Game Boy"),
        .system = &system,
        .rom_path = @constCast("/Roms/GB"),
    }};
    var roms = [_]RomEntry{.{
        .display_name = @constCast("Game"),
        .file_path = @constCast("/Roms/GB/Game.gb"),
        .system = &system,
        .is_bundle = false,
    }};
    const flat = restoreNavigation(.{
        .mode = .flat_list,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/GB/Game.gb",
    });
    try std.testing.expectEqualDeep(RestoreAction{ .flat = 0 }, flat);
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, restoreNavigation(.{
        .mode = .flat_list,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/GB/Missing.gb",
    }));
    try std.testing.expectEqualDeep(RestoreAction{ .console = .{ .console_index = 0, .rom_index = 0 } }, restoreNavigation(.{
        .mode = .console_folder,
        .consoles = consoles[0..],
        .flat_roms = &.{},
        .resume_tag = "gb",
        .resume_rom = "/Roms/GB/Game.gb",
        .console_roms = roms[0..],
    }));
    try std.testing.expectEqualDeep(RestoreAction.free_then_clear_marker, restoreNavigation(.{
        .mode = .console_folder,
        .consoles = consoles[0..],
        .flat_roms = &.{},
        .resume_tag = "GB",
        .resume_rom = "/Roms/GB/Missing.gb",
        .console_roms = roms[0..],
    }));
}

test "preflightResume permits only one exact compatible launch" {
    const system = browseTestSystem();
    var roms = [_]RomEntry{.{
        .display_name = @constCast("Game"),
        .file_path = @constCast("/Roms/Game.gb"),
        .system = &system,
        .is_bundle = false,
    }};
    const input = RestoreInput{
        .mode = .flat_list,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/Game.gb",
    };
    var launch_calls: usize = 0;
    const compatible = preflightResume(input, .{ .tag = "gb", .rom = "/Roms/Game.gb" });
    if (compatible == .flat) launch_calls += 1;
    try std.testing.expectEqual(@as(usize, 1), launch_calls);

    const wrong_mode = preflightResume(.{
        .mode = .console_folder,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/Game.gb",
    }, .{ .tag = "GB", .rom = "/Roms/Game.gb" });
    if (wrong_mode == .flat or wrong_mode == .console) launch_calls += 1;
    try std.testing.expectEqual(@as(usize, 1), launch_calls);
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, wrong_mode);
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, preflightResume(input, .{ .tag = "MD", .rom = "/Roms/Game.gb" }));
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, preflightResume(input, .{ .tag = "GB", .rom = "/Roms/Missing.gb" }));
}

test "detected mode remains stable when a matched entry disappears before projection build" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "gone.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    const mode = detectMode(std.testing.allocator, std.testing.io, root, &systems);
    const list = try buildRomListWithFaults(std.testing.allocator, std.testing.io, root, &systems, null, .{ .unavailable_entry = "gone.gb" });
    defer freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(.flat_list, mode);
    try std.testing.expectEqual(@as(usize, 0), list.len);
}

test "detected mode remains stable when a matched entry becomes inaccessible before projection build" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "blocked.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    const mode = detectMode(std.testing.allocator, std.testing.io, root, &systems);
    const list = try buildRomListWithFaults(std.testing.allocator, std.testing.io, root, &systems, null, .{ .unavailable_entry = "blocked.gb" });
    defer freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(.flat_list, mode);
    try std.testing.expectEqual(@as(usize, 0), list.len);
}

test "projection omits expected bundle open failures" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    for ([_]BundleOpenFailure{ .file_not_found, .not_dir, .access_denied }) |failure| {
        for ([_]?*const argon_mod.System{ null, &system }) |console_system| {
            const list = try buildRomListWithFaults(std.testing.allocator, std.testing.io, root, &systems, console_system, .{ .bundle_open_failure = failure });
            defer freeRomList(std.testing.allocator, list);
            try std.testing.expectEqual(@as(usize, 0), list.len);
        }
    }
}

test "projection propagates unexpected bundle open failures" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    for ([_]?*const argon_mod.System{ null, &system }) |console_system| {
        try std.testing.expectError(error.UnexpectedBundleOpen, buildRomListWithFaults(
            std.testing.allocator,
            std.testing.io,
            root,
            &systems,
            console_system,
            .{ .bundle_open_failure = .unexpected },
        ));
    }
}

test "console folder entry requires a tagged bundle" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    const tagged = RomEntry{
        .display_name = @constCast("Game Boy"),
        .file_path = @constCast("/Roms/Game Boy (GB)"),
        .system = &systems[0],
        .is_bundle = true,
    };
    try std.testing.expect(isConsoleFolderEntry(&systems, tagged));

    var untagged = tagged;
    untagged.file_path = @constCast("/Roms/Game Collection");
    try std.testing.expect(!isConsoleFolderEntry(&systems, untagged));

    var file = tagged;
    file.is_bundle = false;
    try std.testing.expect(!isConsoleFolderEntry(&systems, file));
}
