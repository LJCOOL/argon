//! Provides best-effort filesystem helpers shared by launcher, runner, and settings.

const std = @import("std");
const log = @import("log");

/// Creates one directory, treating an existing directory as success; empty paths are ignored.
/// Any other failure is logged as a warning and never propagated.
pub fn ensureDir(io: std.Io, path: []const u8) void {
    if (path.len == 0) return;
    std.Io.Dir.createDirAbsolute(io, path, .default_dir) catch |err| {
        if (err == error.PathAlreadyExists) {
            const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch null;
            if (st) |s| if (s.kind == .directory) return;
        }
        var buf: [512]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "ensureDir failed: path={s} err={s}", .{ path, @errorName(err) }) catch return;
        log.warn(msg);
    };
}
