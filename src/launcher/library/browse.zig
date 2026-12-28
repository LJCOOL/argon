//! Builds console and ROM browsing lists.

const std = @import("std");
const archive_file = @import("archive_file");
const argon_mod = @import("systems");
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
            if (isArtworkSidecar(io, roms_path, entry.name, systems)) continue;
            if (findSystemForFile(io, dir, entry.name, systems) == null) continue;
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
            if (findSystemForFile(io, dir, entry.name, systems) == null) continue;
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

        const dn = try allocator.dupe(u8, matched_system.name);
        errdefer allocator.free(dn);

        const rom_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ roms_path, entry.name });
        errdefer allocator.free(rom_path);

        try list.append(allocator, ConsoleEntry{
            .display_name = dn,
            .system = matched_system,
            .rom_path = rom_path,
        });
    }

    // Rows sharing a system name are told apart by their folder.
    for (list.items, 0..) |*e, i| {
        const clashes = for (list.items, 0..) |other, j| {
            if (i != j and std.mem.eql(u8, e.system.name, other.system.name)) break true;
        } else false;
        if (!clashes) continue;
        const labelled = try std.fmt.allocPrint(allocator, "{s} ({s})", .{ e.system.name, std.fs.path.basename(e.rom_path) });
        allocator.free(e.display_name);
        e.display_name = labelled;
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
                findSystemForFile(io, dir, entry.name, systems);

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

fn findSystemByAlias(systems: []const argon_mod.System, tag: []const u8) ?*const argon_mod.System {
    for (systems) |*system| {
        for (system.tags) |alias| {
            if (std.ascii.eqlIgnoreCase(tag, alias)) return system;
        }
    }
    return null;
}

fn findSystemByName(systems: []const argon_mod.System, name: []const u8) ?*const argon_mod.System {
    for (systems) |*system| {
        if (std.ascii.eqlIgnoreCase(name, system.name)) return system;
    }
    return null;
}

/// Finds the console for a ROM, preferring the folder that holds it when several folders share the system tag.
pub fn findConsoleIndexForRom(consoles: []const ConsoleEntry, tag: []const u8, rom: []const u8) ?usize {
    var first: ?usize = null;
    for (consoles, 0..) |console, index| {
        if (!std.ascii.eqlIgnoreCase(console.system.tag, tag)) continue;
        if (first == null) first = index;
        if (rom.len > console.rom_path.len and std.mem.startsWith(u8, rom, console.rom_path) and rom[console.rom_path.len] == '/') return index;
    }
    return first;
}

/// Resolves a folder tag or name to system metadata.
pub fn findConsoleFolderSystem(systems: []const argon_mod.System, folder_name: []const u8) ?*const argon_mod.System {
    if (extractLastTag(folder_name)) |tag| {
        if (findSystemByTag(systems, tag)) |system| return system;
        if (findSystemByAlias(systems, tag)) |system| return system;
        if (findSystemByName(systems, tag)) |system| return system;
    }
    if (findSystemByTag(systems, folder_name)) |system| return system;
    if (findSystemByAlias(systems, folder_name)) |system| return system;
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
            const console_index = findConsoleIndexForRom(input.consoles, candidate.tag, candidate.rom) orelse return .clear_marker;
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

fn findSystemForFile(io: std.Io, dir: std.Io.Dir, filename: []const u8, systems: []const argon_mod.System) ?*const argon_mod.System {
    const ext = getExtension(filename) orelse return null;
    if (!std.ascii.eqlIgnoreCase(ext, ".zip")) return findSystemByExtension(systems, ext);
    const file = dir.openFile(io, filename, .{}) catch return null;
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = archive_file.reader(file, io, &buffer) catch return null;
    var iterator = std.zip.Iterator.init(&reader) catch return null;
    var name_buf: [std.fs.max_path_bytes]u8 = undefined;
    var matched: ?*const argon_mod.System = null;
    while (iterator.next() catch return null) |entry| {
        if (entry.filename_len == 0 or entry.filename_len > name_buf.len) return null;
        const name = name_buf[0..entry.filename_len];
        reader.seekTo(entry.header_zip_offset + @sizeOf(std.zip.CentralDirectoryFileHeader)) catch return null;
        reader.interface.readSliceAll(name) catch return null;
        if (name[name.len - 1] == '/') continue;
        const base = std.fs.path.basename(name);
        if (base[0] == '.' or std.mem.startsWith(u8, name, "__MACOSX/")) continue;
        const inner_ext = getExtension(base) orelse continue;
        if (std.ascii.eqlIgnoreCase(inner_ext, ".zip")) continue;
        for (systems) |*system| {
            if (!extensionMatchesSystem(".zip", system) or !extensionMatchesSystem(inner_ext, system)) continue;
            if (matched != null) return null;
            matched = system;
            break;
        }
    }
    return matched;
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
            findSystemForFile(io, dir, entry.name, systems);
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const BundleOpenFailure = ModuleTestOwner.BundleOpenFailure;
    /// Provides the original declaration for regression tests.
    pub const MAX_SCAN_COUNT = ModuleTestOwner.MAX_SCAN_COUNT;
    /// Provides the original declaration for regression tests.
    pub const ScanFaults = ModuleTestOwner.ScanFaults;
    /// Provides the original declaration for regression tests.
    pub const argon_mod = ModuleTestOwner.argon_mod;
    /// Provides the original declaration for regression tests.
    pub const buildRomListWithFaults = ModuleTestOwner.buildRomListWithFaults;
    /// Provides the original declaration for regression tests.
    pub const scanMatchableEntries = ModuleTestOwner.scanMatchableEntries;
} else struct {};
