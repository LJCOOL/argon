//! Publishes the launcher boot-success marker for pending updates.

const std = @import("std");
const device = @import("device");

/// Atomically writes a boot-success marker at an absolute path.
pub fn acknowledgeBootAt(io: std.Io, marker_path: []const u8, version: []const u8) bool {
    if (version.len == 0 or version.len > 64 or std.mem.indexOfAny(u8, version, "\r\n/") != null) return false;
    const parent = std.fs.path.dirname(marker_path) orelse return false;
    const basename = std.fs.path.basename(marker_path);
    if (basename.len == 0) return false;
    var parent_dir = std.Io.Dir.cwd().createDirPathOpen(io, parent, .{
        .open_options = .{ .follow_symlinks = false },
    }) catch return false;
    defer parent_dir.close(io);

    var atomic_file = parent_dir.createFileAtomic(io, basename, .{ .replace = true }) catch return false;
    defer atomic_file.deinit(io);
    var output_buffer: [16]u8 = undefined;
    var output = atomic_file.file.writer(io, &output_buffer);
    output.interface.writeAll(version) catch return false;
    output.interface.writeAll("\n") catch return false;
    output.interface.flush() catch return false;
    atomic_file.file.sync(io) catch return false;
    atomic_file.replace(io) catch return false;
    syncDirectory(parent_dir, io) catch return false;
    return true;
}

/// Atomically writes the boot-success marker at the active device path.
pub fn acknowledgeBoot(io: std.Io, version: []const u8) bool {
    return acknowledgeBootAt(io, device.update_boot_ok_path, version);
}

fn syncDirectory(directory: std.Io.Dir, io: std.Io) !void {
    const file = std.Io.File{ .handle = directory.handle, .flags = .{ .nonblocking = false } };
    try file.sync(io);
}
