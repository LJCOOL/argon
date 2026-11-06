//! Finds per-mode overlay images by filename, preferring SD card overrides.

const std = @import("std");

/// Names the screen-size modes that can carry an overlay.
pub const Mode = enum { fit, integer };

/// Returns the owned absolute path of the overlay for one mode, or null when none exists.
/// Checks `<user_root>/<TAG>/<W>x<H>.<mode>.png` (tag folder matched case-insensitively),
/// then `<system_dir>/overlays/<W>x<H>.<mode>.png`.
pub fn resolve(
    allocator: std.mem.Allocator,
    io: std.Io,
    user_root: []const u8,
    system_dir: []const u8,
    tag: []const u8,
    width: u32,
    height: u32,
    mode: Mode,
) !?[:0]u8 {
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "{d}x{d}.{s}.png", .{ width, height, @tagName(mode) });

    if (try userTagFolder(io, user_root, tag)) |folder| {
        const path = try std.fmt.allocPrintSentinel(allocator, "{s}/{s}/{s}", .{ user_root, folder.slice(), name }, 0);
        if (exists(io, path)) return path;
        allocator.free(path);
    }

    const path = try std.fmt.allocPrintSentinel(allocator, "{s}/overlays/{s}", .{ system_dir, name }, 0);
    if (exists(io, path)) return path;
    allocator.free(path);
    return null;
}

const FolderName = struct {
    buf: [std.fs.max_name_bytes]u8 = undefined,
    len: usize = 0,

    fn slice(self: *const FolderName) []const u8 {
        return self.buf[0..self.len];
    }
};

fn userTagFolder(io: std.Io, user_root: []const u8, tag: []const u8) !?FolderName {
    var dir = std.Io.Dir.openDirAbsolute(io, user_root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir, error.AccessDenied => return null,
        else => return err,
    };
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        if (!std.ascii.eqlIgnoreCase(entry.name, tag)) continue;
        var folder: FolderName = .{ .len = entry.name.len };
        @memcpy(folder.buf[0..entry.name.len], entry.name);
        return folder;
    }
    return null;
}

fn exists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.accessAbsolute(io, path, .{}) catch return false;
    return true;
}
