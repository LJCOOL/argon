//! Installs complete versioned runtime profiles.

const std = @import("std");
const fs_compat = @import("fs_compat.zig");
const manifest = @import("manifest.zig");
const paths = @import("paths.zig");
const zip = @import("zip.zig");
const Version = @import("version.zig").Version;
const legacy = @import("transaction.zig");

pub const RunResult = legacy.RunResult;
pub const OperationKind = legacy.OperationKind;
pub const ProgressStage = legacy.ProgressStage;
pub const FailureKind = legacy.FailureKind;
pub const ProgressEvent = legacy.ProgressEvent;
pub const ProgressSink = legacy.ProgressSink;

/// Coordinates one format 2 Flip release update.
pub const Engine = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    layout: paths.Layout,
    target: []const u8,
    updater_version: Version,
    log_file: ?std.Io.File = null,
    progress: ?ProgressSink = null,

    pub fn run(self: *Engine) !RunResult {
        self.emit(.{ .stage = .checking_package });
        var root = try std.Io.Dir.openDirAbsolute(self.io, self.layout.root, .{ .iterate = true });
        defer root.close(self.io);
        try fs_compat.createDirPath(self.io, root, ".updates");
        var recovered: ?RunResult = null;
        if (try self.readVersion(root, ".updates/profile-journal")) |interrupted| {
            self.emit(.{ .stage = .recovering_transaction });
            if ((try self.readVersion(root, ".updates/pending-version")) == null) {
                recovered = try self.rollbackInterrupted(root, interrupted);
            } else {
                try self.removeFile(root, ".updates/profile-journal");
            }
        }
        if (try self.readVersion(root, ".updates/pending-version")) |pending| {
            self.emit(.{ .stage = .recovering_transaction });
            recovered = try self.resolvePending(root, pending);
        }
        if (recovered) |result| {
            if ((try fs_compat.pathKind(self.io, root, paths.archive_name)) == null) return result;
        }
        const current = try self.readVersion(root, ".updates/active-version");
        self.emit(.{ .operation = if (current == null) .install else .update });
        const older_fallback = try self.readVersion(root, ".updates/previous-version");
        const input = root.openFile(self.io, paths.archive_name, .{}) catch |err| switch (err) {
            error.FileNotFound => return .no_update,
            else => return err,
        };
        var archive = zip.Archive.open(self.allocator, self.io, input) catch {
            try self.quarantineArchive(root);
            return .rejected;
        };
        defer archive.deinit();
        self.emit(.{ .stage = .verifying_release });
        var candidate = manifest.validateArchive(self.allocator, self.io, &archive, self.target, self.updater_version, current) catch {
            try self.quarantineArchive(root);
            return .rejected;
        };
        defer candidate.deinit(self.allocator);
        if (candidate.format != 2) return error.UnsupportedFormat;

        const stage = ".updates/staging-release";
        self.emit(.{ .stage = .preparing_files });
        try self.removeTree(root, stage);
        try fs_compat.createDirPath(self.io, root, stage);
        self.emit(.{ .stage = .installing_files });
        for (candidate.files) |record| {
            if (std.mem.startsWith(u8, record.path, ".tmp_update/")) continue;
            try self.stageFile(root, stage, &archive, record);
        }
        try self.syncTree(root, stage);

        var release_buf: [128]u8 = undefined;
        const release_path = try paths.releasePath(&release_buf, candidate.version);
        try fs_compat.createDirPath(self.io, root, ".argon/releases");
        if ((try fs_compat.pathKind(self.io, root, release_path)) != null) return error.ReleaseAlreadyExists;
        var version_buf: [64]u8 = undefined;
        const version_text = try versionLine(&version_buf, candidate.version);
        try self.writeAtomic(root, ".updates/profile-journal", version_text);
        if (current) |old| {
            var old_buf: [64]u8 = undefined;
            try self.writeAtomic(root, ".updates/previous-version", try versionLine(&old_buf, old));
        }
        self.emit(.{ .stage = .activating_release });
        try root.rename(stage, root, release_path, self.io);
        try self.syncParent(root, release_path);
        try self.writeAtomic(root, ".updates/active-version", version_text);
        try self.writeAtomic(root, ".updates/pending-version", version_text);
        try self.removeFile(root, ".updates/profile-journal");
        if (older_fallback) |older| {
            if (current == null or older.compare(current.?) != .eq) {
                var older_path_buf: [128]u8 = undefined;
                try self.removeTree(root, try paths.releasePath(&older_path_buf, older));
            }
        }
        self.emit(.{ .stage = .ready_to_launch });
        return .activated_pending;
    }

    fn resolvePending(self: *Engine, root: std.Io.Dir, pending: Version) !RunResult {
        const boot_ok = self.readVersion(root, ".updates/boot-ok") catch null;
        if (boot_ok != null and boot_ok.?.compare(pending) == .eq) {
            self.emit(.{ .stage = .committing });
            try self.removeFile(root, ".updates/pending-version");
            try self.removeFile(root, ".updates/boot-ok");
            if (try self.archiveMatchesVersion(root, pending)) try self.removeFile(root, paths.archive_name);
            return .committed;
        }
        const previous = try self.readVersion(root, ".updates/previous-version");
        if (previous) |old| {
            var line_buf: [64]u8 = undefined;
            try self.writeAtomic(root, ".updates/active-version", try versionLine(&line_buf, old));
        } else {
            try self.removeFile(root, ".updates/active-version");
        }
        var release_buf: [128]u8 = undefined;
        try self.removeTree(root, try paths.releasePath(&release_buf, pending));
        try self.removeFile(root, ".updates/previous-version");
        try self.removeFile(root, ".updates/boot-ok");
        try self.removeFile(root, ".updates/pending-version");
        if (try self.archiveMatchesVersion(root, pending)) try self.quarantineArchive(root);
        return .rolled_back;
    }

    fn archiveMatchesVersion(self: *Engine, root: std.Io.Dir, expected: Version) !bool {
        const input = root.openFile(self.io, paths.archive_name, .{}) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        var archive = zip.Archive.open(self.allocator, self.io, input) catch return false;
        defer archive.deinit();
        const entry = archive.find("manifest.toml") orelse return false;
        var bytes: std.Io.Writer.Allocating = .init(self.allocator);
        defer bytes.deinit();
        archive.copyEntry(self.io, entry, &bytes.writer) catch return false;
        var parsed = manifest.parseManifest(self.allocator, bytes.written()) catch return false;
        defer parsed.deinit(self.allocator);
        return parsed.version.compare(expected) == .eq;
    }

    fn rollbackInterrupted(self: *Engine, root: std.Io.Dir, interrupted: Version) !RunResult {
        const active = try self.readVersion(root, ".updates/active-version");
        if (active != null and active.?.compare(interrupted) == .eq) {
            const previous = try self.readVersion(root, ".updates/previous-version");
            if (previous) |old| {
                var line_buf: [64]u8 = undefined;
                try self.writeAtomic(root, ".updates/active-version", try versionLine(&line_buf, old));
            } else try self.removeFile(root, ".updates/active-version");
        }
        var release_buf: [128]u8 = undefined;
        try self.removeTree(root, try paths.releasePath(&release_buf, interrupted));
        try self.removeTree(root, ".updates/staging-release");
        const restored = try self.readVersion(root, ".updates/active-version");
        const previous = try self.readVersion(root, ".updates/previous-version");
        if (restored != null and previous != null and restored.?.compare(previous.?) == .eq) {
            try self.removeFile(root, ".updates/previous-version");
        }
        try self.removeFile(root, ".updates/profile-journal");
        if (try self.archiveMatchesVersion(root, interrupted)) try self.quarantineArchive(root);
        return .rolled_back;
    }

    fn quarantineArchive(self: *Engine, root: std.Io.Dir) !void {
        if ((try fs_compat.pathKind(self.io, root, paths.archive_name)) == null) return;
        try fs_compat.createDirPath(self.io, root, ".updates/rejected");
        try self.removeFile(root, ".updates/rejected/argon.zip");
        try root.rename(paths.archive_name, root, ".updates/rejected/argon.zip", self.io);
        try self.syncParent(root, paths.archive_name);
        try self.syncParent(root, ".updates/rejected/argon.zip");
    }

    fn stageFile(self: *Engine, root: std.Io.Dir, stage: []const u8, archive: *const zip.Archive, record: manifest.FileRecord) !void {
        const destination = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ stage, record.path });
        defer self.allocator.free(destination);
        if (std.fs.path.dirname(destination)) |parent| try fs_compat.createDirPath(self.io, root, parent);
        if ((try fs_compat.pathKind(self.io, root, destination)) != null) return error.PathAlreadyExists;
        const entry_name = try std.fmt.allocPrint(self.allocator, "payload/{s}", .{record.path});
        defer self.allocator.free(entry_name);
        const entry = archive.find(entry_name) orelse return error.MissingPayload;
        const output = try root.createFile(self.io, destination, .{ .permissions = .fromMode(@intCast(record.mode)) });
        defer output.close(self.io);
        var buffer: [64 * 1024]u8 = undefined;
        var writer = output.writer(self.io, &buffer);
        try archive.copyEntry(self.io, entry, &writer.interface);
        try writer.end();
        try output.setPermissions(self.io, .fromMode(@intCast(record.mode)));
        try fs_compat.syncFile(output);
    }

    fn readVersion(self: *Engine, root: std.Io.Dir, path: []const u8) !?Version {
        if ((try fs_compat.pathKind(self.io, root, path)) == null) return null;
        const bytes = try root.readFileAlloc(self.io, path, self.allocator, std.Io.Limit.limited(64));
        defer self.allocator.free(bytes);
        return Version.parse(std.mem.trim(u8, bytes, " \t\r\n")) catch error.InvalidVersion;
    }

    fn writeAtomic(self: *Engine, root: std.Io.Dir, path: []const u8, data: []const u8) !void {
        const temp = try std.fmt.allocPrint(self.allocator, "{s}.tmp", .{path});
        defer self.allocator.free(temp);
        if (std.fs.path.dirname(temp)) |parent| try fs_compat.createDirPath(self.io, root, parent);
        if ((try fs_compat.pathKind(self.io, root, temp)) != null) try root.deleteFile(self.io, temp);
        if (try fs_compat.pathKind(self.io, root, path)) |kind| if (kind != .file) return error.UnsafePath;
        const file = try root.createFile(self.io, temp, .{});
        defer file.close(self.io);
        try file.writeStreamingAll(self.io, data);
        try fs_compat.syncFile(file);
        try root.rename(temp, root, path, self.io);
        try self.syncParent(root, path);
    }

    fn removeTree(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        if (try fs_compat.pathKind(self.io, root, path)) |kind| {
            if (kind != .directory) return error.UnsafePath;
            try root.deleteTree(self.io, path);
        }
    }

    fn removeFile(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        if (try fs_compat.pathKind(self.io, root, path)) |kind| {
            if (kind != .file) return error.UnsafePath;
            try root.deleteFile(self.io, path);
        }
    }

    fn syncParent(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        const parent = std.fs.path.dirname(path) orelse ".";
        var directory = try root.openDir(self.io, parent, .{ .iterate = true });
        defer directory.close(self.io);
        if (fs_compat.syncError(fs_compat.syncDirectoryErrno(directory))) |err| return err;
    }

    fn syncTree(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        var directory = try root.openDir(self.io, path, .{ .iterate = true });
        defer directory.close(self.io);
        var iterator = directory.iterate();
        while (try iterator.next(self.io)) |entry| {
            if (entry.kind != .directory) continue;
            const child = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ path, entry.name });
            defer self.allocator.free(child);
            try self.syncTree(root, child);
        }
        if (fs_compat.syncError(fs_compat.syncDirectoryErrno(directory))) |err| return err;
    }

    fn emit(self: *Engine, event: ProgressEvent) void {
        if (self.progress) |sink| sink.publish(event);
    }
};

fn versionLine(buf: []u8, version: Version) ![]const u8 {
    if (version.beta) |beta| return std.fmt.bufPrint(buf, "{d}.{d}.{d}B{d}\n", .{ version.major, version.minor, version.patch, beta });
    return std.fmt.bufPrint(buf, "{d}.{d}.{d}\n", .{ version.major, version.minor, version.patch });
}
