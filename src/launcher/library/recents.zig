//! Loads and persists recent ROM entries.

const std = @import("std");
const argon_mod = @import("systems");
const browse = @import("browse");
const display = @import("display");

/// Limits returned recent entries.
pub const MAX_RECENTS: usize = 20;

const RECENTS_READ_BUF: usize = 32 * 1024;

/// Holds fields from one recent line.
pub const RecentLine = struct {
    system_tag: []const u8,
    rom_path: []const u8,
};

fn completeContentEnd(content: []const u8) usize {
    if (content.len == 0) return 0;
    if (content[content.len - 1] == '\n') return content.len;
    const last_nl = std.mem.lastIndexOfScalar(u8, content, '\n') orelse return 0;
    return last_nl + 1;
}

/// Appends complete records.
pub fn parseRecents(allocator: std.mem.Allocator, content: []const u8, out: *std.ArrayListUnmanaged(RecentLine)) void {
    const end = completeContentEnd(content);
    var line_start: usize = 0;
    while (line_start < end) {
        const nl = std.mem.indexOfScalarPos(u8, content, line_start, '\n') orelse break;
        const raw = std.mem.trimEnd(u8, content[line_start..nl], "\r\n ");
        if (raw.len > 0) {
            if (std.mem.indexOfScalar(u8, raw, '\t')) |tab| {
                const tag = raw[0..tab];
                const path = raw[tab + 1 ..];
                if (tag.len > 0 and path.len > 0) {
                    out.append(allocator, .{ .system_tag = tag, .rom_path = path }) catch return;
                }
            }
        }
        line_start = nl + 1;
    }
}

fn readRecentsFile(io: std.Io, recents_path: []const u8, buf: []u8) ?usize {
    var f = std.Io.Dir.openFileAbsolute(io, recents_path, .{}) catch return null;
    defer f.close(io);
    return f.readPositionalAll(io, buf, 0) catch null;
}

fn m3uParentDirExists(io: std.Io, rom_path: []const u8) bool {
    const ext = browse.getExtension(rom_path) orelse return false;
    if (!std.ascii.eqlIgnoreCase(ext, ".m3u")) return false;
    const parent = std.fs.path.dirname(rom_path) orelse return false;
    var d = std.Io.Dir.openDirAbsolute(io, parent, .{}) catch return false;
    d.close(io);
    return true;
}

/// Builds entries; drops stale records.
pub fn buildRecentsList(allocator: std.mem.Allocator, io: std.Io, recents_path: []const u8, systems: []const argon_mod.System) ![]browse.RomEntry {
    var buf: [RECENTS_READ_BUF]u8 = undefined;
    const n = readRecentsFile(io, recents_path, &buf) orelse return allocator.dupe(browse.RomEntry, &.{});
    const content = buf[0..n];

    var lines: std.ArrayListUnmanaged(RecentLine) = try .initCapacity(allocator, 0);
    defer lines.deinit(allocator);
    parseRecents(allocator, content, &lines);

    var list: std.ArrayList(browse.RomEntry) = .empty;
    errdefer browse.freeRomList(allocator, list.items);

    for (lines.items) |line| {
        const matched: ?*const argon_mod.System = for (systems) |*c| {
            if (std.ascii.eqlIgnoreCase(line.system_tag, c.tag)) break c;
        } else null;
        const system = matched orelse continue;

        const dir_exists = blk: {
            var d = std.Io.Dir.openDirAbsolute(io, line.rom_path, .{}) catch break :blk false;
            d.close(io);
            break :blk true;
        };
        const file_exists = if (dir_exists) false else blk: {
            var f = std.Io.Dir.openFileAbsolute(io, line.rom_path, .{}) catch break :blk false;
            f.close(io);
            break :blk true;
        };
        if (!dir_exists and !file_exists and !m3uParentDirExists(io, line.rom_path)) continue;

        const dn = try display.cleanDisplayName(allocator, std.fs.path.basename(line.rom_path));
        errdefer allocator.free(dn);
        const fp = try allocator.dupe(u8, line.rom_path);
        errdefer allocator.free(fp);

        if (list.items.len >= MAX_RECENTS) {
            allocator.free(dn);
            allocator.free(fp);
            break;
        }

        try list.append(allocator, .{
            .display_name = dn,
            .file_path = fp,
            .system = system,
            .is_bundle = dir_exists,
        });
    }

    return list.toOwnedSlice(allocator);
}

/// Prepends one record and removes duplicates.
pub fn recordRecent(io: std.Io, recents_path: []const u8, system_tag: []const u8, rom_path: []const u8) void {
    var buf: [RECENTS_READ_BUF]u8 = undefined;
    const content: []const u8 = if (readRecentsFile(io, recents_path, &buf)) |n| buf[0..n] else &.{};
    const end = completeContentEnd(content);

    var wf = std.Io.Dir.createFileAbsolute(io, recents_path, .{}) catch return;
    defer wf.close(io);

    wf.writeStreamingAll(io, system_tag) catch return;
    wf.writeStreamingAll(io, "\t") catch return;
    wf.writeStreamingAll(io, rom_path) catch return;
    wf.writeStreamingAll(io, "\n") catch return;

    var line_start: usize = 0;
    while (line_start < end) {
        const nl = std.mem.indexOfScalarPos(u8, content, line_start, '\n') orelse break;
        const raw = std.mem.trimEnd(u8, content[line_start..nl], "\r\n ");
        if (raw.len > 0) {
            if (std.mem.indexOfScalar(u8, raw, '\t')) |tab| {
                const tag = raw[0..tab];
                const path = raw[tab + 1 ..];
                if (tag.len == 0 or path.len == 0) {} else if (std.mem.eql(u8, tag, system_tag) and std.mem.eql(u8, path, rom_path)) {} else {
                    wf.writeStreamingAll(io, tag) catch return;
                    wf.writeStreamingAll(io, "\t") catch return;
                    wf.writeStreamingAll(io, path) catch return;
                    wf.writeStreamingAll(io, "\n") catch return;
                }
            }
        }
        line_start = nl + 1;
    }
}

/// Deep-copies names and paths; preserves references.
pub fn dupeRecentsList(allocator: std.mem.Allocator, list: []const browse.RomEntry) ![]browse.RomEntry {
    var out: std.ArrayList(browse.RomEntry) = .empty;
    errdefer browse.freeRomList(allocator, out.items);

    for (list) |entry| {
        const dn = try allocator.dupe(u8, entry.display_name);
        errdefer allocator.free(dn);
        const fp = try allocator.dupe(u8, entry.file_path);
        errdefer allocator.free(fp);
        try out.append(allocator, .{
            .display_name = dn,
            .file_path = fp,
            .system = entry.system,
            .is_bundle = entry.is_bundle,
        });
    }

    return out.toOwnedSlice(allocator);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const RECENTS_READ_BUF = ModuleTestOwner.RECENTS_READ_BUF;
    /// Provides the original declaration for regression tests.
    pub const argon_mod = ModuleTestOwner.argon_mod;
    /// Provides the original declaration for regression tests.
    pub const browse = ModuleTestOwner.browse;
} else struct {};
