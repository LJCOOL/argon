//! Defines release ownership and temporary update layout contracts.

const std = @import("std");

/// Names the archive consumed from the SD-card root.
pub const archive_name = "argon.zip";

/// Lists the only installed paths an update may replace.
pub const release_paths = [_][]const u8{
    ".bin/argon",
    ".system",
    ".systems",
    ".tmp_update/updater",
    ".tmp_update/argon-update",
};

/// Describes an update state tree rooted at a caller-selected directory.
pub const Layout = struct {
    /// Stores the absolute or test-specific card root.
    root: []const u8,

    /// Initializes a layout without touching the filesystem.
    pub fn init(root: []const u8) Layout {
        return .{ .root = root };
    }
};

/// Reports whether a normalized relative path belongs to release ownership.
pub fn isAllowedPayloadPath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    if (std.mem.eql(u8, path, ".") or std.mem.eql(u8, path, "..")) return false;
    if (std.mem.startsWith(u8, path, "./") or std.mem.startsWith(u8, path, "../")) return false;
    if (std.mem.indexOf(u8, path, "/../") != null or std.mem.endsWith(u8, path, "/..")) return false;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| {
        if (component.len == 0 or std.mem.eql(u8, component, ".") or std.mem.eql(u8, component, "..")) return false;
    }
    for (release_paths) |owned| {
        if (std.mem.eql(u8, path, owned)) return true;
        const directory_owned = std.mem.eql(u8, owned, ".system") or std.mem.eql(u8, owned, ".systems");
        if (directory_owned and std.mem.startsWith(u8, path, owned) and path.len > owned.len and path[owned.len] == '/') return true;
    }
    return false;
}
