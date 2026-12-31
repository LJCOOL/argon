//! Stores a game's rewind states beside its saves, named by the play time at which each was taken.

const std = @import("std");
const linux = std.os.linux;
const savestate = @import("savestate.zig");
const RewindId = @import("rewind_clock.zig").RewindId;

/// Rewind states kept for each game.
const max_states = 3;
const prefix = "rewind_";
const digit_count = 20;
const state_suffix = ".state";
const frame_suffix = ".screenshot.raw";
/// Lacks the prefix, so pruning never matches it.
const play_time_name = "rewind.playtime";

/// The newest rewind states of one game, oldest first.
pub const Listing = struct {
    /// Holds the IDs; only the first `len` are set.
    ids: [max_states]RewindId = @splat(0),
    /// Counts the listed states.
    len: usize = 0,

    /// Gives the listed IDs, oldest first.
    pub fn slice(self: *const Listing) []const RewindId {
        return self.ids[0..self.len];
    }

    fn contains(self: *const Listing, id: RewindId) bool {
        return std.mem.indexOfScalar(RewindId, self.slice(), id) != null;
    }

    /// Adds `id` in order, dropping the oldest when full.
    fn insert(self: *Listing, id: RewindId) void {
        if (self.len == max_states) {
            if (id < self.ids[0]) return;
            std.mem.copyForwards(RewindId, self.ids[0 .. max_states - 1], self.ids[1..]);
            self.len -= 1;
        }
        var at = self.len;
        while (at > 0 and self.ids[at - 1] > id) : (at -= 1) self.ids[at] = self.ids[at - 1];
        self.ids[at] = id;
        self.len += 1;
    }
};

fn pathWithSuffix(buf: []u8, dir: []const u8, id: RewindId, suffix: []const u8) ?[:0]const u8 {
    if (id == 0) return null;
    var name_buf: [prefix.len + digit_count + frame_suffix.len]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, prefix ++ "{d:0>20}{s}", .{ id, suffix }) catch return null;
    return savestate.pathWithName(buf, dir, name);
}

/// Formats a rewind state's path.
pub fn statePath(buf: []u8, dir: []const u8, id: RewindId) ?[:0]const u8 {
    return pathWithSuffix(buf, dir, id, state_suffix);
}

/// Formats a rewind state's preview path.
pub fn framePath(buf: []u8, dir: []const u8, id: RewindId) ?[:0]const u8 {
    return pathWithSuffix(buf, dir, id, frame_suffix);
}

/// Parses exactly twenty digits; null for anything else or a value over 64 bits.
fn parseDigits(digits: []const u8) ?u64 {
    if (digits.len != digit_count) return null;
    for (digits) |digit| if (!std.ascii.isDigit(digit)) return null;
    return std.fmt.parseInt(u64, digits, 10) catch null;
}

const Name = struct { id: RewindId, suffix: []const u8 };

/// Splits the name of any file belonging to a rewind state, temporary files included.
fn parseName(name: []const u8) ?Name {
    if (name.len < prefix.len + digit_count or !std.mem.startsWith(u8, name, prefix)) return null;
    const id = parseDigits(name[prefix.len..][0..digit_count]) orelse return null;
    return .{ .id = id, .suffix = name[prefix.len + digit_count ..] };
}

fn parseStateName(name: []const u8) ?RewindId {
    const parsed = parseName(name) orelse return null;
    if (parsed.id == 0 or !std.mem.eql(u8, parsed.suffix, state_suffix)) return null;
    return parsed.id;
}

const Lister = struct {
    listing: *Listing,

    /// Keeps the ID of a committed state's name.
    pub fn visit(self: Lister, name: []const u8) !void {
        if (parseStateName(name)) |id| self.listing.insert(id);
    }
};

/// Lists the newest states; a folder that cannot be read lists what was found.
pub fn newest(dir: [:0]const u8) Listing {
    var listing: Listing = .{};
    savestate.scanDirectory(dir, Lister{ .listing = &listing }) catch {}; // best-effort: an unread folder shows no rewind states
    return listing;
}

/// Writes one state: preview first, then sidecar, then the state under its final name, so a listed
/// state is complete. A preview that cannot be written is left out; a failed state leaves no files.
pub fn write(
    allocator: std.mem.Allocator,
    dir: [:0]const u8,
    id: RewindId,
    state: []const u8,
    frame: ?[]const u8,
    sidecar: ?[]const u8,
) bool {
    var state_buf: [1024]u8 = undefined;
    var frame_buf: [1024]u8 = undefined;
    var staged_buf: [1056]u8 = undefined;
    const state_path = statePath(&state_buf, dir, id) orelse return false;
    const frame_path = framePath(&frame_buf, dir, id) orelse return false;
    const staged = std.fmt.bufPrintZ(&staged_buf, "{s}.pending", .{state_path}) catch return false;
    _ = linux.mkdir(dir.ptr, 0o755);

    if (frame) |bytes| _ = savestate.writeBytesAtomically(frame_path, bytes);
    if (savestate.writeSparse(allocator, staged, state) and
        savestate.commitWithSidecar(staged, state_path, sidecar)) return true;
    _ = linux.unlinkat(linux.AT.FDCWD, staged.ptr, 0);
    _ = linux.unlinkat(linux.AT.FDCWD, frame_path.ptr, 0);
    return false;
}

const Pruner = struct {
    allocator: std.mem.Allocator,
    keep: *const Listing,
    doomed: *std.ArrayList([:0]u8),

    /// Collects each rewind file that is not a whole part of a kept state.
    pub fn visit(self: Pruner, name: []const u8) !void {
        const parsed = parseName(name) orelse return;
        if (self.keep.contains(parsed.id)) {
            for ([_][]const u8{ state_suffix, frame_suffix, ".cheats" }) |suffix| {
                if (std.mem.eql(u8, parsed.suffix, suffix)) return;
            }
        }
        const owned = try self.allocator.dupeZ(u8, name);
        errdefer self.allocator.free(owned);
        try self.doomed.append(self.allocator, owned);
    }
};

/// Removes states older than the newest three, and files left by an interrupted write.
/// Removes nothing if the folder cannot be read completely. Never run it during `write`.
pub fn prune(allocator: std.mem.Allocator, dir: [:0]const u8) void {
    var keep: Listing = .{};
    savestate.scanDirectory(dir, Lister{ .listing = &keep }) catch return;

    var doomed: std.ArrayList([:0]u8) = .empty;
    defer {
        for (doomed.items) |name| allocator.free(name);
        doomed.deinit(allocator);
    }
    savestate.scanDirectory(dir, Pruner{ .allocator = allocator, .keep = &keep, .doomed = &doomed }) catch return;
    for (doomed.items) |name| {
        var path_buf: [1024]u8 = undefined;
        const path = savestate.pathWithName(&path_buf, dir, name) orelse continue;
        _ = linux.unlinkat(linux.AT.FDCWD, path.ptr, 0);
    }
}

/// Reads the game's saved play time; null when it is missing or damaged.
pub fn loadPlayMs(dir: [:0]const u8) ?u64 {
    var path_buf: [1024]u8 = undefined;
    const path = savestate.pathWithName(&path_buf, dir, play_time_name) orelse return null;
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return null;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    // One byte over, so a longer file is rejected.
    var digits: [digit_count + 1]u8 = undefined;
    const read: isize = @bitCast(linux.read(fd, &digits, digits.len));
    if (read < 0) return null;
    return parseDigits(digits[0..@intCast(read)]);
}

/// Saves the game's play time.
pub fn savePlayMs(dir: [:0]const u8, ms: u64) bool {
    var path_buf: [1024]u8 = undefined;
    const path = savestate.pathWithName(&path_buf, dir, play_time_name) orelse return false;
    var digits: [digit_count]u8 = undefined;
    const text = std.fmt.bufPrint(&digits, "{d:0>20}", .{ms}) catch return false;
    _ = linux.mkdir(dir.ptr, 0o755);
    return savestate.writeBytesAtomically(path, text);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Supplies the committed state name parser.
    pub const parseStateName = ModuleTestOwner.parseStateName;
} else struct {};
