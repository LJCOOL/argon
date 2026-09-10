//! Publishes the launcher boot-success marker for pending updates.

const std = @import("std");
const device = @import("device");

/// Atomically writes a boot-success marker at an absolute path.
pub fn acknowledgeBootAt(io: std.Io, marker_path: []const u8) bool {
    const parent = std.fs.path.dirname(marker_path) orelse return false;
    if (std.fs.path.isAbsolute(marker_path)) {
        std.Io.Dir.createDirAbsolute(io, parent, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return false,
        };
    } else {
        std.Io.Dir.createDirPath(.cwd(), io, parent) catch return false;
    }

    var temporary_path: [std.fs.max_path_bytes + 4]u8 = undefined;
    const temporary = std.fmt.bufPrint(&temporary_path, "{s}.tmp", .{marker_path}) catch return false;
    var file = if (std.fs.path.isAbsolute(marker_path))
        std.Io.Dir.createFileAbsolute(io, temporary, .{}) catch return false
    else
        std.Io.Dir.createFile(.cwd(), io, temporary, .{}) catch return false;
    var closed = false;
    var renamed = false;
    defer {
        if (!closed) file.close(io);
        if (!renamed) {
            if (std.fs.path.isAbsolute(marker_path)) {
                std.Io.Dir.deleteFileAbsolute(io, temporary) catch {};
            } else {
                std.Io.Dir.deleteFile(.cwd(), io, temporary) catch {};
            }
        }
    }
    file.writeStreamingAll(io, "ok\n") catch return false;
    file.close(io);
    closed = true;
    if (std.fs.path.isAbsolute(marker_path)) {
        std.Io.Dir.renameAbsolute(temporary, marker_path, io) catch return false;
    } else {
        std.Io.Dir.rename(.cwd(), temporary, .cwd(), marker_path, io) catch return false;
    }
    renamed = true;
    return true;
}

/// Atomically writes the boot-success marker at the active device path.
pub fn acknowledgeBoot(io: std.Io) bool {
    return acknowledgeBootAt(io, device.update_boot_ok_path);
}
