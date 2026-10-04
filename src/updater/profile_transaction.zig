//! Installs complete versioned runtime profiles.

const std = @import("std");
const fs_compat = @import("fs_compat.zig");
const manifest = @import("manifest.zig");
const paths = @import("paths.zig");
const zip = @import("zip.zig");
pub const Version = @import("version.zig").Version;
const legacy = @import("transaction.zig");

pub const RunResult = enum { committed, rolled_back, rejected, no_update };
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
            var interrupted_path_buf: [128]u8 = undefined;
            const interrupted_path = try paths.releasePath(&interrupted_path_buf, interrupted);
            if ((try fs_compat.pathKind(self.io, root, interrupted_path)) == .directory) {
                try self.completeRelease(root, interrupted);
                recovered = .committed;
            } else {
                try self.removeTree(root, ".updates/staging-release");
                try self.removeFile(root, ".updates/profile-journal");
                recovered = .rolled_back;
            }
        }
        if (recovered) |result| {
            if ((try fs_compat.pathKind(self.io, root, paths.archive_name)) == null) return result;
        }
        const current = try self.readVersion(root, ".updates/active-version");
        self.emit(.{ .operation = if (current == null) .install else .update });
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
            try self.stageFile(root, stage, &archive, record);
        }
        try self.syncTree(root, stage);

        var release_buf: [128]u8 = undefined;
        const release_path = try paths.releasePath(&release_buf, candidate.version);
        try fs_compat.createDirPath(self.io, root, ".argon/releases");
        if ((try fs_compat.pathKind(self.io, root, release_path)) != null) return error.ReleaseAlreadyExists;
        var version_buf: [64]u8 = undefined;
        try self.writeAtomic(root, ".updates/profile-journal", try versionLine(&version_buf, candidate.version));
        self.emit(.{ .stage = .activating_release });
        try root.rename(stage, root, release_path, self.io);
        try self.syncParent(root, release_path);
        try self.completeRelease(root, candidate.version);
        self.emit(.{ .stage = .ready_to_launch });
        return .committed;
    }

    fn completeRelease(self: *Engine, root: std.Io.Dir, version: Version) !void {
        self.emit(.{ .stage = .committing });
        const current = try self.readVersion(root, ".updates/active-version");
        if (current == null or current.?.compare(version) != .eq) {
            if (current) |old| {
                var previous_buf: [64]u8 = undefined;
                try self.writeAtomic(root, ".updates/previous-version", try versionLine(&previous_buf, old));
            } else try self.removeFile(root, ".updates/previous-version");
        }
        var release_buf: [128]u8 = undefined;
        const release_path = try paths.releasePath(&release_buf, version);
        const helper_source = try std.fmt.allocPrint(self.allocator, "{s}/.tmp_update/bootstrap/{s}/argon-update", .{ release_path, paths.flip_profile_id });
        defer self.allocator.free(helper_source);
        const helper_target = ".tmp_update/bootstrap/" ++ paths.flip_profile_id ++ "/argon-update";
        try self.publishBootstrapFile(root, helper_source, helper_target);
        const hook_source = try std.fmt.allocPrint(self.allocator, "{s}/.tmp_update/updater", .{release_path});
        defer self.allocator.free(hook_source);
        try self.publishBootstrapFile(root, hook_source, ".tmp_update/updater");
        var active_buf: [64]u8 = undefined;
        try self.writeAtomic(root, ".updates/active-version", try versionLine(&active_buf, version));
        try self.removeFile(root, ".updates/pending-version");
        try self.removeFile(root, ".updates/boot-ok");
        try self.pruneReleases(root, version);
        if (try self.archiveMatchesVersion(root, version)) try self.removeFile(root, paths.archive_name);
        try self.removeFile(root, ".updates/profile-journal");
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

    fn publishBootstrapFile(self: *Engine, root: std.Io.Dir, source: []const u8, target: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, source)) != .file) return error.MissingPayload;
        if (try fs_compat.pathKind(self.io, root, target)) |kind| if (kind != .file) return error.UnsafePath;
        try fs_compat.copyFile(self.io, root, source, root, target);
        const published = try root.openFile(self.io, target, .{});
        defer published.close(self.io);
        try fs_compat.syncFile(published);
        try self.syncParent(root, target);
        try self.syncParent(root, ".tmp_update");
    }

    fn pruneReleases(self: *Engine, root: std.Io.Dir, active: Version) !void {
        const previous = try self.readVersion(root, ".updates/previous-version");
        var releases = try root.openDir(self.io, ".argon/releases", .{ .iterate = true });
        defer releases.close(self.io);
        var iterator = releases.iterate();
        while (try iterator.next(self.io)) |entry| {
            if (entry.kind != .directory) continue;
            const candidate = Version.parse(entry.name) catch continue;
            if (candidate.compare(active) == .eq) continue;
            if (previous != null and candidate.compare(previous.?) == .eq) continue;
            const path = try std.fmt.allocPrint(self.allocator, ".argon/releases/{s}", .{entry.name});
            defer self.allocator.free(path);
            try self.removeTree(root, path);
        }
        try self.syncParent(root, ".argon/releases/unused");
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
