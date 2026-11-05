//! Reads stored ZIP32 entries, including directory entries the updater rejects, for seed tests.

const std = @import("std");

/// Describes one central-directory entry and its stored bytes.
pub const Entry = struct {
    name: []const u8,
    mode: u32,
    compression: u16,
    data: []const u8,
};

/// Owns archive bytes and the entries that slice into them.
pub const Archive = struct {
    bytes: []u8,
    entries: []Entry,

    /// Releases the archive bytes and entry list.
    pub fn deinit(self: *Archive, allocator: std.mem.Allocator) void {
        allocator.free(self.entries);
        allocator.free(self.bytes);
    }
};

/// Parses an archive without a trailing comment, as written by `zip_writer`.
pub fn read(allocator: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8) !Archive {
    const bytes = try dir.readFileAlloc(io, path, allocator, .limited(64 * 1024 * 1024));
    errdefer allocator.free(bytes);
    if (bytes.len < 22) return error.InvalidArchive;
    const end = bytes[bytes.len - 22 ..];
    if (!std.mem.eql(u8, end[0..4], "PK\x05\x06")) return error.InvalidArchive;
    const count = std.mem.readInt(u16, end[10..12], .little);
    var offset: usize = std.mem.readInt(u32, end[16..20], .little);
    const entries = try allocator.alloc(Entry, count);
    errdefer allocator.free(entries);
    for (entries) |*entry| {
        const header = bytes[offset..][0..46];
        if (!std.mem.eql(u8, header[0..4], "PK\x01\x02")) return error.InvalidArchive;
        const name_len = std.mem.readInt(u16, header[28..30], .little);
        const extra_len = std.mem.readInt(u16, header[30..32], .little);
        const comment_len = std.mem.readInt(u16, header[32..34], .little);
        const size = std.mem.readInt(u32, header[20..24], .little);
        const local: usize = std.mem.readInt(u32, header[42..46], .little);
        const data_start = local + 30 + std.mem.readInt(u16, bytes[local + 26 ..][0..2], .little) +
            std.mem.readInt(u16, bytes[local + 28 ..][0..2], .little);
        entry.* = .{
            .name = bytes[offset + 46 ..][0..name_len],
            .mode = (std.mem.readInt(u32, header[38..42], .little) >> 16) & 0o7777,
            .compression = std.mem.readInt(u16, header[10..12], .little),
            .data = bytes[data_start..][0..size],
        };
        offset += 46 + name_len + extra_len + comment_len;
    }
    return .{ .bytes = bytes, .entries = entries };
}
