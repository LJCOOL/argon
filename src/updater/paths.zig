//! Defines release ownership and temporary update layout contracts.

const std = @import("std");

/// Names the Flip binary compatibility profile.
pub const flip_profile_id = "armv7-neon-gnueabihf-glibc217";

/// Formats the card-relative directory for one release version.
pub fn releasePath(buf: []u8, version: anytype) ![]const u8 {
    return std.fmt.bufPrint(buf, ".argon/releases/{f}", .{version});
}

/// Lists bootstrap files in publication order, with the asynchronous hook last.
pub const bootstrap_files = [_][]const u8{
    "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update",
    "boot/argon-supervisor",
    "boot/argon-early-start",
    "boot/00-argon-miyoo-loop.ko",
    ".tmp_update/runtime.sh",
    "boot/10-argon-early.ko",
};

/// Returns the required permissions for a bootstrap payload.
pub fn bootstrapMode(path: []const u8) u32 {
    return if (std.mem.endsWith(u8, path, ".ko")) 0o644 else 0o755;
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

/// Names the release-local record of format 4 bootstrap publication order.
pub const bootstrap_order_name = ".bootstrap-order";

/// Lists card-root entries no release may write: updater state, the update archive, and user data.
const protected_roots = [_][]const u8{ ".argon", ".updates", archive_name, bootstrap_order_name, "Roms", "Saves", "Bios", ".data", ".config", ".logs" };

/// Reports whether a payload path is normalized, relative, and outside every protected card root.
pub fn isSafePayloadPath(path: []const u8) bool {
    if (!isNormalizedRelative(path)) return false;
    const first = path[0 .. std.mem.indexOfScalar(u8, path, '/') orelse path.len];
    for (protected_roots) |root| if (std.ascii.eqlIgnoreCase(first, root)) return false;
    return true;
}

fn isNormalizedRelative(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| {
        if (component.len == 0 or std.mem.eql(u8, component, ".") or std.mem.eql(u8, component, "..")) return false;
    }
    return true;
}

/// Reports whether a normalized relative path belongs to release ownership in formats 1 to 3.
pub fn isAllowedPayloadPath(path: []const u8) bool {
    if (!isNormalizedRelative(path)) return false;
    for (bootstrap_files) |allowed| if (std.mem.eql(u8, path, allowed)) return true;
    if (std.mem.eql(u8, path, ".tmp_update/updater") or
        std.mem.eql(u8, path, ".tmp_update/argon-miyoo-loop.ko")) return true;
    if (std.mem.startsWith(u8, path, ".tmp_update/bootstrap/")) {
        var parts = std.mem.splitScalar(u8, path[".tmp_update/bootstrap/".len..], '/');
        const profile = parts.next() orelse return false;
        const file = parts.next() orelse return false;
        return validProfileId(profile) and std.mem.eql(u8, file, "argon-update") and parts.next() == null;
    }
    if (std.mem.eql(u8, path, "devices.toml") or std.mem.eql(u8, path, "runtime.sqfs")) return true;
    var parts = std.mem.splitScalar(u8, path, '/');
    const section = parts.next() orelse return false;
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
