//! Parses libretro `.cht` cheat files stored beside a ROM.
const std = @import("std");
const builtin = @import("builtin");
const argonrun_log = if (builtin.is_test) @import("log") else @import("runner_log");

/// Upper bound on cheat entries read from one file.
pub const max_cheats = 512;
/// Upper bound on the size of a cheat file that will be read.
pub const max_file_bytes = 512 * 1024;

/// One selectable cheat; both slices borrow from the owning `Cht`.
pub const Cheat = struct { desc: []const u8, code: []const u8 };

/// Owns the file bytes and the cheat list that borrows from them.
pub const Cht = struct {
    cheats: []Cheat,
    bytes: []u8,

    /// Frees the cheat list and the backing file bytes.
    pub fn deinit(self: *Cht, allocator: std.mem.Allocator) void {
        allocator.free(self.cheats);
        allocator.free(self.bytes);
    }
};

fn unquote(v: []const u8) []const u8 {
    var s = std.mem.trim(u8, v, " \t\r");
    if (s.len > 0 and s[0] == '"') s = s[1..];
    if (s.len > 0 and s[s.len - 1] == '"') s = s[0 .. s.len - 1];
    return s;
}

/// Parses `.cht` text, taking ownership of `bytes` on success only.
pub fn parse(allocator: std.mem.Allocator, bytes: []u8) error{ OutOfMemory, Malformed }!Cht {
    var count: ?usize = null;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t\r");
        if (!std.mem.eql(u8, key, "cheats")) continue;
        const n = std.fmt.parseInt(usize, unquote(line[eq + 1 ..]), 10) catch return error.Malformed;
        count = @min(n, max_cheats);
        break;
    }
    const total = count orelse return error.Malformed;

    var descs: [max_cheats]?[]const u8 = @splat(null);
    var codes: [max_cheats]?[]const u8 = @splat(null);
    it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t\r");
        if (!std.mem.startsWith(u8, key, "cheat")) continue;
        const rest = key["cheat".len..];
        const us = std.mem.indexOfScalar(u8, rest, '_') orelse continue;
        const idx = std.fmt.parseInt(usize, rest[0..us], 10) catch continue;
        if (idx >= total) continue;
        const field = rest[us + 1 ..];
        const val = unquote(line[eq + 1 ..]);
        if (std.mem.eql(u8, field, "desc")) {
            descs[idx] = val;
        } else if (std.mem.eql(u8, field, "code")) {
            codes[idx] = val;
        }
    }

    var kept: usize = 0;
    for (0..total) |k| {
        if (codes[k] != null and codes[k].?.len > 0) kept += 1;
    }
    const cheats = try allocator.alloc(Cheat, kept);
    errdefer allocator.free(cheats);
    var out: usize = 0;
    for (0..total) |k| {
        const code = codes[k] orelse continue;
        if (code.len == 0) continue;
        const desc = descs[k] orelse "";
        cheats[out] = .{ .desc = desc, .code = code };
        if (desc.len == 0) cheats[out].desc = fallbackName(k);
        out += 1;
    }
    return .{ .cheats = cheats, .bytes = bytes };
}

/// Returns a static name `Cheat N` for slot `k` (1-based display), sized to `max_cheats`.
fn fallbackName(k: usize) []const u8 {
    return fallback_names[k];
}

const fallback_names = blk: {
    @setEvalBranchQuota(100_000);
    var names: [max_cheats][]const u8 = undefined;
    for (0..max_cheats) |i| {
        names[i] = std.fmt.comptimePrint("Cheat {d}", .{i + 1});
    }
    break :blk names;
};

/// Builds `<dirname>/Cheats/<stem>.cht` for a ROM path.
pub fn chtPath(buf: []u8, rom_path: []const u8) ?[:0]const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, rom_path, '/');
    const dir = if (slash) |s| rom_path[0..s] else "";
    const base = if (slash) |s| rom_path[s + 1 ..] else rom_path;
    const stem = if (std.mem.lastIndexOfScalar(u8, base, '.')) |d| (if (d == 0) base else base[0..d]) else base;
    if (stem.len == 0) return null;
    return std.fmt.bufPrintZ(buf, "{s}/Cheats/{s}.cht", .{ dir, stem }) catch null;
}

/// Reads and parses the cheat file for a ROM; null when absent, malformed, or empty.
pub fn load(allocator: std.mem.Allocator, io: std.Io, rom_path: []const u8) ?Cht {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = chtPath(&path_buf, rom_path) orelse {
        argonrun_log.warn("cheats: cheat file path too long");
        return null;
    };
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch |e| {
        logFailure("cheats: open failed", path, e);
        return null;
    };
    defer file.close(io);
    const size = file.length(io) catch |e| {
        logFailure("cheats: size failed", path, e);
        return null;
    };
    if (size == 0 or size > max_file_bytes) {
        argonrun_log.warn("cheats: cheat file empty or too large");
        return null;
    }
    const bytes = allocator.alloc(u8, @intCast(size)) catch return null;
    const n = file.readPositionalAll(io, bytes, 0) catch |e| blk: {
        logFailure("cheats: read failed", path, e);
        break :blk 0;
    };
    if (n != bytes.len) {
        allocator.free(bytes);
        argonrun_log.warn("cheats: short read");
        return null;
    }
    var cht = parse(allocator, bytes) catch |e| {
        allocator.free(bytes);
        if (e == error.Malformed) argonrun_log.warn("cheats: malformed .cht file");
        return null;
    };
    if (cht.cheats.len == 0) {
        argonrun_log.warn("cheats: cheat file has no cheats with codes");
        cht.deinit(allocator);
        return null;
    }
    return cht;
}

fn logFailure(what: []const u8, path: []const u8, e: anyerror) void {
    var buf: [std.fs.max_path_bytes + 96]u8 = undefined;
    argonrun_log.warn(std.fmt.bufPrint(&buf, "{s}: {s} ({s})", .{ what, @errorName(e), path }) catch what);
}
