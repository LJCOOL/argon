//! Installs complete versioned runtime profiles.

const std = @import("std");
const fs_compat = @import("fs_compat.zig");
const manifest = @import("manifest.zig");
const paths = @import("paths.zig");
const zip = @import("zip.zig");
/// Exposes parsed release versions.
pub const Version = @import("version.zig").Version;
const legacy = @import("transaction.zig");

/// Reports installation, recovery, rejection, or absence of work.
pub const RunResult = enum { committed, rolled_back, rejected, no_update };
/// Shares updater progress contracts with the display.
pub const OperationKind = legacy.OperationKind;
/// Shares updater progress contracts with the display.
pub const ProgressStage = legacy.ProgressStage;
/// Shares updater progress contracts with the display.
pub const FailureKind = legacy.FailureKind;
/// Shares updater progress contracts with the display.
pub const ProgressEvent = legacy.ProgressEvent;
/// Shares updater progress contracts with the display.
pub const ProgressSink = legacy.ProgressSink;

/// Installs format 3 and 4 releases and recovers durable rollback requests.
pub const Engine = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    layout: paths.Layout,
    target: []const u8,
    /// Names the binary profile of the device running this helper; a release must include it.
    profile: []const u8,
    updater_version: Version,
    log_file: ?std.Io.File = null,
    progress: ?ProgressSink = null,
    /// Injects failures after directory syncs for durability tests.
    sync_parent_hook: ?*const fn ([]const u8) anyerror!void = null,
    /// Marks when `run` started, for the stage timings written to `log_file`.
    run_start_ns: ?i64 = null,
    last_logged_stage: ?ProgressStage = null,

    /// Recovers pending operations and installs one verified image release.
    pub fn run(self: *Engine) !RunResult {
        self.run_start_ns = self.monotonicNs();
        self.emit(.{ .stage = .checking_package });
        var root = try std.Io.Dir.openDirAbsolute(self.io, self.layout.root, .{ .iterate = true });
        defer root.close(self.io);
        try fs_compat.createDirPath(self.io, root, ".updates");
        const rollback_result = try self.rollback();
        if (rollback_result == .rolled_back) return rollback_result;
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
        var archive = zip.Archive.open(self.allocator, self.io, input) catch |err| return self.reject(root, err);
        defer archive.deinit();
        self.emit(.{ .stage = .verifying_release });
        var candidate = manifest.validateArchive(self.allocator, self.io, &archive, self.target, self.updater_version, current) catch |err| return self.reject(root, err);
        defer candidate.deinit(self.allocator);
        switch (candidate.format) {
            // Format 3 carries only the Flip profile; any other helper must wait for a release with its own.
            3 => if (!std.mem.eql(u8, self.profile, paths.flip_profile_id)) return self.reject(root, error.MissingProfile),
            4 => self.validateRelease(&archive, candidate) catch |err| return self.reject(root, err),
            else => return self.reject(root, error.UnsupportedFormat),
        }

        const stage = ".updates/staging-release";
        self.emit(.{ .stage = .preparing_files });
        try self.removeTree(root, stage);
        try fs_compat.createDirPath(self.io, root, stage);
        self.emit(.{ .stage = .installing_files });
        for (candidate.files) |record| {
            try self.stageFile(root, stage, &archive, record);
        }
        if (candidate.format == 4) try self.stageBootstrapOrder(root, stage, candidate.bootstrap);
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

    /// Durably requests rollback, then completes or recovers the pointer swap.
    pub fn requestRollback(engine: *Engine) !RunResult {
        var root = try std.Io.Dir.openDirAbsolute(engine.io, engine.layout.root, .{});
        defer root.close(engine.io);
        try fs_compat.createDirPath(engine.io, root, ".updates");
        if ((try fs_compat.pathKind(engine.io, root, ".updates/rollback")) == null) {
            const request = try root.createFile(engine.io, ".updates/rollback", .{});
            defer request.close(engine.io);
            try fs_compat.syncFile(request);
            var updates = try root.openDir(engine.io, ".updates", .{});
            defer updates.close(engine.io);
            if (fs_compat.syncError(fs_compat.syncDirectoryErrno(updates))) |err| return err;
        }
        return engine.rollback();
    }

    /// Completes a requested source-to-target pointer swap without repeating it.
    pub fn rollback(self: *Engine) !RunResult {
        var root = try std.Io.Dir.openDirAbsolute(self.io, self.layout.root, .{ .iterate = true });
        defer root.close(self.io);
        const journal_path = ".updates/rollback-journal";
        var source: ?Version = null;
        var target: Version = undefined;
        if ((try fs_compat.pathKind(self.io, root, journal_path)) != null) {
            const bytes = try root.readFileAlloc(self.io, journal_path, self.allocator, std.Io.Limit.limited(128));
            defer self.allocator.free(bytes);
            var lines = std.mem.splitScalar(u8, std.mem.trim(u8, bytes, "\r\n"), '\n');
            const from = lines.next() orelse return error.InvalidVersion;
            const to = lines.next() orelse return error.InvalidVersion;
            if (lines.next() != null) return error.InvalidVersion;
            if (!std.mem.eql(u8, from, "-")) source = try Version.parse(from);
            target = try Version.parse(to);
        } else {
            if ((try fs_compat.pathKind(self.io, root, ".updates/rollback")) == null) return .no_update;
            source = self.readVersion(root, ".updates/active-version") catch |err| switch (err) {
                error.InvalidVersion => null,
                else => return err,
            };
            target = (try self.readVersion(root, ".updates/previous-version")) orelse return error.NoPreviousRelease;
            if (source) |old| if (old.compare(target) == .eq) return error.NoPreviousRelease;
            var release_buf: [128]u8 = undefined;
            const release = try paths.releasePath(&release_buf, target);
            const image = try std.fmt.allocPrint(self.allocator, "{s}/runtime.sqfs", .{release});
            defer self.allocator.free(image);
            if ((try fs_compat.pathKind(self.io, root, image)) != .file) return error.NoPreviousRelease;
            var source_buf: [64]u8 = undefined;
            var target_buf: [64]u8 = undefined;
            const journal = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{
                if (source) |old| try versionLine(&source_buf, old) else "-\n",
                try versionLine(&target_buf, target),
            });
            defer self.allocator.free(journal);
            try self.writeAtomic(root, journal_path, journal);
        }
        if (source) |old| {
            if (old.compare(target) == .eq) return error.NoPreviousRelease;
            var buf: [64]u8 = undefined;
            try self.writeAtomic(root, ".updates/previous-version", try versionLine(&buf, old));
        } else try self.removeFile(root, ".updates/previous-version");
        var buf: [64]u8 = undefined;
        try self.writeAtomic(root, ".updates/active-version", try versionLine(&buf, target));
        try self.removeFile(root, ".updates/rollback");
        try self.removeFile(root, journal_path);
        return .rolled_back;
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
        const order_path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ release_path, paths.bootstrap_order_name });
        defer self.allocator.free(order_path);
        if ((try fs_compat.pathKind(self.io, root, order_path)) != null) {
            const order = try root.readFileAlloc(self.io, order_path, self.allocator, std.Io.Limit.limited(64 * 1024));
            defer self.allocator.free(order);
            var targets = std.mem.splitScalar(u8, order, '\n');
            while (targets.next()) |target| {
                if (target.len == 0) continue;
                if (!paths.isSafePayloadPath(target)) return error.UnsafePath;
                try self.publishReleaseFile(root, release_path, target);
            }
        } else {
            for (paths.bootstrap_files) |target| try self.publishReleaseFile(root, release_path, target);
        }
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

    fn publishReleaseFile(self: *Engine, root: std.Io.Dir, release_path: []const u8, target: []const u8) !void {
        const source = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ release_path, target });
        defer self.allocator.free(source);
        try self.publishBootstrapFile(root, source, target);
    }

    fn publishBootstrapFile(self: *Engine, root: std.Io.Dir, source: []const u8, target: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, source)) != .file) return error.MissingPayload;
        if (try fs_compat.pathKind(self.io, root, target)) |kind| if (kind != .file) return error.UnsafePath;
        if (std.fs.path.dirname(target)) |parent| try fs_compat.createDirPath(self.io, root, parent);
        try fs_compat.copyFile(self.io, root, source, root, target);
        const published = try root.openFile(self.io, target, .{});
        defer published.close(self.io);
        try fs_compat.syncFile(published);
        // Sync every directory from the file up to the card root so new hook directories survive power loss.
        var path: ?[]const u8 = target;
        while (path) |current| : (path = std.fs.path.dirname(current)) try self.syncParent(root, current);
    }

    /// Checks a format 4 release against this device's profile and device registry.
    fn validateRelease(self: *Engine, archive: *const zip.Archive, candidate: manifest.Manifest) !void {
        try manifest.validateReleaseCoverage(candidate, self.profile);
        const entry = archive.find("payload/devices.toml") orelse return error.MissingProfile;
        var registry: std.Io.Writer.Allocating = .init(self.allocator);
        defer registry.deinit();
        try archive.copyEntry(self.io, entry, &registry.writer);
        try manifest.validateRegistryProfile(registry.written(), self.profile);
    }

    /// Records format 4 publication order inside the release so recovery republishes the same files.
    fn stageBootstrapOrder(self: *Engine, root: std.Io.Dir, stage: []const u8, bootstrap: []const []u8) !void {
        const destination = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ stage, paths.bootstrap_order_name });
        defer self.allocator.free(destination);
        const output = try root.createFile(self.io, destination, .{});
        defer output.close(self.io);
        for (bootstrap) |path| {
            try output.writeStreamingAll(self.io, path);
            try output.writeStreamingAll(self.io, "\n");
        }
        try fs_compat.syncFile(output);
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

    /// Records why the archive failed verification, then quarantines it.
    fn reject(self: *Engine, root: std.Io.Dir, reason: anyerror) !RunResult {
        if (self.log_file) |file| {
            var buffer: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, "rejected: reason={s}\n", .{@errorName(reason)}) catch "rejected\n";
            file.writeStreamingAll(self.io, message) catch {}; // best-effort: a failed log write must not block quarantine
        }
        try self.quarantineArchive(root);
        return .rejected;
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
            try self.syncParent(root, path);
        }
    }

    fn syncParent(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        const parent = std.fs.path.dirname(path) orelse ".";
        var directory = try root.openDir(self.io, parent, .{ .iterate = true });
        defer directory.close(self.io);
        if (fs_compat.syncError(fs_compat.syncDirectoryErrno(directory))) |err| return err;
        if (self.sync_parent_hook) |hook| try hook(path);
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
        if (event == .stage) self.logStage(event.stage);
        if (self.progress) |sink| sink.publish(event);
    }

    fn monotonicNs(self: *Engine) i64 {
        return @intCast(std.Io.Clock.awake.now(self.io).nanoseconds);
    }

    /// Writes `stage: <tag> +<ms> ms` when the stage changes, so slow card steps show in the log.
    fn logStage(self: *Engine, stage: ProgressStage) void {
        const file = self.log_file orelse return;
        if (self.last_logged_stage == stage) return;
        self.last_logged_stage = stage;
        const start = self.run_start_ns orelse return;
        const elapsed_ms = @divTrunc(self.monotonicNs() - start, std.time.ns_per_ms);
        var buffer: [64]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "stage: {s} +{d} ms\n", .{ @tagName(stage), elapsed_ms }) catch return;
        file.writeStreamingAll(self.io, line) catch {}; // best-effort: timing must not block the update
    }
};

fn versionLine(buf: []u8, version: Version) ![]const u8 {
    return std.fmt.bufPrint(buf, "{f}\n", .{version});
}
