//! Compares the per-profile core manifests that `cores` writes, so a
//! package never ships cores built from different sources on different devices.
//!
//!   argon-core-manifest <manifest A> <manifest B> [--allow-dirty]
//!
//! Each manifest line is `<core> <git rev> <dirty 0|1>`.

const std = @import("std");

/// Names the core a failed check is about.
pub const Problem = struct { core: []const u8 = "" };

/// Fails when the manifests name different cores or revisions, or when a core was built
/// from uncommitted source and `allow_dirty` is false.
pub fn check(a: []const u8, b: []const u8, allow_dirty: bool, problem: *Problem) !void {
    if (!hasEntries(a) or !hasEntries(b)) return error.CoreManifestEmpty;
    try covered(a, b, allow_dirty, problem);
    try covered(b, a, allow_dirty, problem);
}

/// Checks every entry of `from` against the matching entry of `to`.
fn covered(from: []const u8, to: []const u8, allow_dirty: bool, problem: *Problem) !void {
    var lines = std.mem.tokenizeScalar(u8, from, '\n');
    while (lines.next()) |line| {
        const entry = parseLine(line) orelse continue;
        problem.core = entry.core;
        const other = find(to, entry.core) orelse return error.CoreManifestMismatch;
        // A profile that cannot build a core lists it as skipped; the core still has to be listed.
        if (entry.skipped() or other.skipped()) continue;
        if (!std.mem.eql(u8, entry.rev, other.rev)) return error.CoreManifestMismatch;
        if (!allow_dirty and (entry.dirty or other.dirty)) return error.CoreSourceDirty;
    }
}

const Entry = struct {
    core: []const u8,
    rev: []const u8,
    dirty: bool,

    fn skipped(self: Entry) bool {
        return std.mem.eql(u8, self.rev, "skipped");
    }
};

fn parseLine(line: []const u8) ?Entry {
    var fields = std.mem.tokenizeAny(u8, line, " \t\r");
    const core = fields.next() orelse return null;
    const rev = fields.next() orelse return null;
    const dirty = fields.next() orelse return null;
    return .{ .core = core, .rev = rev, .dirty = !std.mem.eql(u8, dirty, "0") };
}

fn find(text: []const u8, core: []const u8) ?Entry {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const entry = parseLine(line) orelse continue;
        if (std.mem.eql(u8, entry.core, core)) return entry;
    }
    return null;
}

fn hasEntries(text: []const u8) bool {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (parseLine(line) != null) return true;
    return false;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3 and args.len != 4) return error.InvalidArguments;
    const allow_dirty = args.len == 4 and std.mem.eql(u8, args[3], "--allow-dirty");
    const alloc = init.arena.allocator();
    const limit = std.Io.Limit.limited(64 * 1024);
    const a = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], alloc, limit);
    const b = try std.Io.Dir.cwd().readFileAlloc(init.io, args[2], alloc, limit);
    var problem: Problem = .{};
    check(a, b, allow_dirty, &problem) catch |e| {
        std.debug.print("core manifests {s} and {s}: {s} ({s})\n", .{ args[1], args[2], @errorName(e), problem.core });
        std.process.exit(1);
    };
}
