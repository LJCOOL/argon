//! Tracks which cheats are enabled and persists them by description.
const std = @import("std");
const linux = std.os.linux;
const cht = @import("cht.zig");
const savestate = @import("../savestate/root.zig");

const max_sidecar_bytes = 64 * 1024;

/// One enabled flag per `Cht.cheats` index.
pub const Set = struct {
    on: []bool,

    /// Allocates `n` flags, all off.
    pub fn init(allocator: std.mem.Allocator, n: usize) !Set {
        const on = try allocator.alloc(bool, n);
        @memset(on, false);
        return .{ .on = on };
    }

    /// Frees the flags.
    pub fn deinit(self: *Set, allocator: std.mem.Allocator) void {
        allocator.free(self.on);
    }

    /// Flips cheat `i`; out of range is ignored.
    pub fn toggle(self: *Set, i: usize) void {
        if (i < self.on.len) self.on[i] = !self.on[i];
    }

    /// Turns every cheat off.
    pub fn clear(self: *Set) void {
        @memset(self.on, false);
    }

    /// True when at least one cheat is enabled.
    pub fn anyOn(self: *const Set) bool {
        for (self.on) |v| if (v) return true;
        return false;
    }
};

/// Serializes enabled descriptions, one per line, in index order.
pub fn encode(allocator: std.mem.Allocator, c: *const cht.Cht, set: *const Set) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (c.cheats, 0..) |cheat, i| {
        if (i >= set.on.len or !set.on[i]) continue;
        try out.appendSlice(allocator, cheat.desc);
        try out.append(allocator, '\n');
    }
    return out.toOwnedSlice(allocator);
}

/// Clears `set`, then enables cheats whose descriptions appear in `bytes`; Nth duplicate line matches the Nth duplicate cheat.
pub fn decodeInto(c: *const cht.Cht, set: *Set, bytes: []const u8) void {
    set.clear();
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) continue;
        // Occurrence index of this line among earlier identical lines.
        var seen: usize = 0;
        var prev = std.mem.splitScalar(u8, bytes, '\n');
        while (prev.next()) |p| {
            if (p.ptr == raw.ptr) break;
            if (std.mem.eql(u8, std.mem.trimEnd(u8, p, "\r"), line)) seen += 1;
        }
        var nth: usize = 0;
        for (c.cheats, 0..) |cheat, i| {
            if (i >= set.on.len) break;
            if (!std.mem.eql(u8, cheat.desc, line)) continue;
            if (nth == seen) {
                set.on[i] = true;
                break;
            }
            nth += 1;
        }
    }
}

/// Maps `x.state` to `x.cheats`, otherwise appends `.cheats`.
pub const sidecarPath = savestate.sidecarPath;

/// Builds `<slot_dir>/cheats.enabled`.
pub fn enabledPath(buf: []u8, slot_dir: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintZ(buf, "{s}/cheats.enabled", .{slot_dir}) catch null;
}

/// Reads a small file; null when absent, unreadable, or oversized.
pub fn readFile(allocator: std.mem.Allocator, path: [:0]const u8) ?[]u8 {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return null;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    var out: std.ArrayList(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n: isize = @bitCast(linux.pread(fd, &chunk, chunk.len, @intCast(out.items.len)));
        if (n < 0 or out.items.len + @as(usize, @intCast(@max(n, 0))) > max_sidecar_bytes) {
            out.deinit(allocator);
            return null;
        }
        if (n == 0) break;
        out.appendSlice(allocator, chunk[0..@intCast(n)]) catch {
            out.deinit(allocator);
            return null;
        };
    }
    return out.toOwnedSlice(allocator) catch null;
}

/// Writes `bytes` to `path` atomically.
pub fn writeFile(path: [:0]const u8, bytes: []const u8) bool {
    return savestate.writeBytesAtomically(path, bytes);
}

/// True when the file exists and holds at least one non-blank line; any file size.
pub fn sidecarHasCheats(path: [:0]const u8) bool {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw < 0) return false;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    var chunk: [4096]u8 = undefined;
    var offset: usize = 0;
    while (true) {
        const n: isize = @bitCast(linux.pread(fd, &chunk, chunk.len, @intCast(offset)));
        if (n <= 0) return false;
        for (chunk[0..@intCast(n)]) |c| {
            if (c != '\n' and c != '\r') return true;
        }
        offset += @intCast(n);
    }
}
