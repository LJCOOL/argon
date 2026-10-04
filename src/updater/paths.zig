//! Defines release ownership and temporary update layout contracts.

const std = @import("std");
const Version = @import("version.zig").Version;

/// Names the Flip binary compatibility profile.
pub const flip_profile_id = "armv7-neon-gnueabihf-glibc217";

/// Formats the card-relative directory for one release version.
pub fn releasePath(buf: []u8, version: Version) ![]const u8 {
    if (version.beta) |beta| {
        return std.fmt.bufPrint(buf, ".argon/releases/{d}.{d}.{d}B{d}", .{ version.major, version.minor, version.patch, beta });
    }
    return std.fmt.bufPrint(buf, ".argon/releases/{d}.{d}.{d}", .{ version.major, version.minor, version.patch });
}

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
    if (std.mem.eql(u8, path, ".tmp_update/updater")) return true;
    if (std.mem.startsWith(u8, path, ".tmp_update/bootstrap/")) {
        var parts = std.mem.splitScalar(u8, path[".tmp_update/bootstrap/".len..], '/');
        const profile = parts.next() orelse return false;
        const file = parts.next() orelse return false;
        return validProfileId(profile) and std.mem.eql(u8, file, "argon-update") and parts.next() == null;
    }
    if (!std.mem.startsWith(u8, path, ".argon/releases/")) return false;
    var parts = std.mem.splitScalar(u8, path[".argon/releases/".len..], '/');
    const version_text = parts.next() orelse return false;
    _ = Version.parse(version_text) catch return false;
    const section = parts.next() orelse return false;
    if (std.mem.eql(u8, section, "devices.toml")) return parts.next() == null;
    if (std.mem.eql(u8, section, "common")) return parts.next() != null;
    if (!std.mem.eql(u8, section, "profiles")) return false;
    const profile = parts.next() orelse return false;
    return validProfileId(profile) and parts.next() != null;
}

fn validProfileId(profile: []const u8) bool {
    if (profile.len == 0) return false;
    for (profile) |char| {
        if (!std.ascii.isAlphanumeric(char) and char != '-' and char != '_') return false;
    }
    return true;
}
