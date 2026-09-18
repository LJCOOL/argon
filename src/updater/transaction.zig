//! Tests and implementation for journaled updater transactions.

const std = @import("std");
const fs_compat = @import("fs_compat.zig");
const zip = @import("zip.zig");
const manifest_mod = @import("manifest.zig");
const paths = @import("paths.zig");
const Version = @import("version.zig").Version;

/// Reports the terminal state reached by one updater invocation.
pub const RunResult = enum {
    activated_pending,
    committed,
    rolled_back,
    rejected,
    no_update,
};

/// Identifies whether a transaction installs Argon for the first time or updates an existing release.
pub const OperationKind = enum {
    /// Installs Argon where no installed release exists.
    install,
    /// Updates an existing Argon release.
    update,
};

/// Identifies the transaction boundary currently shown to the user.
pub const ProgressStage = enum {
    /// Checks whether an update package is present and readable.
    checking_package,
    /// Validates the release manifest and package contents.
    verifying_release,
    /// Clears and creates the staging area.
    preparing_files,
    /// Copies validated release files into staging.
    installing_files,
    /// Moves the staged release into its active paths.
    activating_release,
    /// Restores or rolls back a transaction interrupted by an earlier run.
    recovering_transaction,
    /// Persists the installed version and removes transaction state.
    committing,
    /// Indicates that the release can be handed to the launcher.
    ready_to_launch,
};

/// Identifies why a transaction could not complete.
pub const FailureKind = enum {
    /// The package or release metadata is invalid.
    validation,
    /// The transaction encountered an operational failure.
    transaction,
    /// Recovery of an interrupted transaction failed.
    recovery,
};

/// Describes an operation selection, transaction stage, or terminal failure.
pub const ProgressEvent = union(enum) {
    /// Identifies the install or update operation.
    operation: OperationKind,
    /// Identifies the current transaction stage.
    stage: ProgressStage,
    /// Identifies the terminal failure category.
    failed: FailureKind,
};

/// Receives one progress event without changing transaction control flow.
pub const ProgressCallback = *const fn (?*anyopaque, ProgressEvent) void;

/// Publishes progress events to an optional caller-owned callback.
pub const ProgressSink = struct {
    /// Caller-owned state passed to the callback.
    context: ?*anyopaque,
    /// Callback invoked synchronously for each published event.
    callback: ProgressCallback,

    /// Publishes an event to the configured callback.
    pub fn publish(self: ProgressSink, event: ProgressEvent) void {
        self.callback(self.context, event);
    }
};

/// Coordinates validation, staging, activation, recovery, and commit.
pub const Engine = struct {
    /// Provides allocations for owned journal and manifest data.
    allocator: std.mem.Allocator,
    /// Provides filesystem operations for the selected platform.
    io: std.Io,
    /// Identifies the root containing Argon and its update state.
    layout: paths.Layout,
    /// Identifies the device name required by the candidate manifest.
    target: []const u8,
    /// Identifies the updater release accepted by the candidate.
    updater_version: Version,
    /// Receives best-effort diagnostic output without affecting transaction results.
    log_file: ?std.Io.File = null,
    /// Receives best-effort progress events without affecting transaction results.
    progress: ?ProgressSink = null,

    /// Runs recovery first, then stages and activates one newer archive.
    pub fn run(self: *Engine) !RunResult {
        return self.runImpl() catch |err| {
            self.emit(.{ .failed = if (err == error.RecoveryFailed) .recovery else .transaction });
            return err;
        };
    }

    fn runImpl(self: *Engine) !RunResult {
        self.log("phase: engine.run root={s} target={s} updater={d}.{d}.{d}", .{
            self.layout.root,
            self.target,
            self.updater_version.major,
            self.updater_version.minor,
            self.updater_version.patch,
        });
        // Linux uses O_PATH for non-iterating directories, and O_PATH cannot be fsynced.
        var root = std.Io.Dir.openDirAbsolute(self.io, self.layout.root, .{ .iterate = true }) catch |err| {
            self.log("phase: root open error={s}", .{@errorName(err)});
            return err;
        };
        defer root.close(self.io);
        self.log("phase: root opened", .{});
        while (true) {
            self.emit(.{ .stage = .checking_package });

            const journal = self.readJournal(root) catch |err| {
                self.log("phase: journal read error={s}", .{@errorName(err)});
                self.disableAutostart(root) catch |disable_err| {
                    self.log("phase: disable-autostart error={s}", .{@errorName(disable_err)});
                };
                return error.RecoveryFailed;
            };
            if (journal) |state| {
                self.emit(.{ .operation = .update });
                self.emit(.{ .stage = .recovering_transaction });
                self.log("phase: recovery journal={s} version={d}.{d}.{d} completed={d} current={d} created={d}", .{
                    @tagName(state.phase),
                    state.version.major,
                    state.version.minor,
                    state.version.patch,
                    state.completed,
                    @intFromBool(state.current),
                    state.created,
                });
                const result = self.recover(root, state) catch |err| {
                    self.log("phase: recovery error={s}", .{@errorName(err)});
                    self.disableAutostart(root) catch |disable_err| {
                        self.log("phase: disable-autostart error={s}", .{@errorName(disable_err)});
                    };
                    return error.RecoveryFailed;
                };
                self.log("phase: recovery complete result={s}", .{@tagName(result)});
                if (try self.pathExists(root, paths.archive_name)) {
                    self.log("phase: recovery continuing archive=present", .{});
                    continue;
                }
                return result;
            }
            self.log("phase: recovery journal=none", .{});
            self.emit(.{ .operation = classifyOperation(root) });
            break;
        }

        var archive_file = root.openFile(self.io, paths.archive_name, .{ .allow_directory = true }) catch |err| switch (err) {
            error.FileNotFound => {
                self.log("phase: archive missing path={s}", .{paths.archive_name});
                return .no_update;
            },
            else => {
                self.log("phase: archive open error={s}", .{@errorName(err)});
                return err;
            },
        };
        const archive_stat = fs_compat.statFile(archive_file) catch |err| {
            self.log("phase: archive stat error={s}", .{@errorName(err)});
            archive_file.close(self.io);
            return self.reject(root, err, .transaction);
        };
        self.log("phase: archive found path={s} size={d}", .{ paths.archive_name, archive_stat.size });
        var archive = zip.Archive.open(self.allocator, self.io, archive_file) catch |err| {
            self.log("phase: archive parse error={s}", .{@errorName(err)});
            return self.reject(root, err, packageFailureKind(err));
        };
        self.log("phase: archive opened entries={d}", .{archive.entries.len});

        const current_version = self.readInstalledVersion(root) catch |err| {
            self.log("phase: installed version read error={s}", .{@errorName(err)});
            archive.deinit();
            return self.reject(root, err, installedVersionFailureKind(err));
        };
        if (current_version) |version| {
            self.log("phase: installed version={d}.{d}.{d}", .{ version.major, version.minor, version.patch });
        } else {
            self.log("phase: installed version=none", .{});
        }
        if (current_version == null) {
            const has_release = self.hasExistingRelease(root) catch |err| {
                self.log("phase: existing release check error={s}", .{@errorName(err)});
                archive.deinit();
                return self.reject(root, err, .transaction);
            };
            self.log("phase: existing release={s}", .{if (has_release) "present" else "absent"});
            if (has_release) {
                archive.deinit();
                self.log("phase: validation error={s}", .{@errorName(error.MissingInstalledVersion)});
                return self.reject(root, error.MissingInstalledVersion, .validation);
            }
        }
        self.emit(.{ .stage = .verifying_release });
        self.log("phase: manifest validation begin", .{});
        var candidate = manifest_mod.validateArchive(
            self.allocator,
            self.io,
            &archive,
            self.target,
            self.updater_version,
            current_version,
        ) catch |err| {
            self.log("phase: manifest validation error={s}", .{@errorName(err)});
            archive.deinit();
            return self.reject(root, err, packageFailureKind(err));
        };
        defer candidate.deinit(self.allocator);
        self.log("phase: manifest validated version={d}.{d}.{d} files={d}", .{
            candidate.version.major,
            candidate.version.minor,
            candidate.version.patch,
            candidate.files.len,
        });

        self.log("phase: stage begin files={d}", .{candidate.files.len});
        self.stage(root, &archive, candidate) catch |err| {
            self.log("phase: stage error={s}", .{@errorName(err)});
            archive.deinit();
            self.removeTreeIfExists(root, ".updates/staging") catch {};
            return self.reject(root, err, stageFailureKind(err));
        };
        self.log("phase: stage complete", .{});
        const candidate_version = candidate.version;
        archive.deinit();
        self.log("phase: activation begin version={d}.{d}.{d}", .{
            candidate_version.major,
            candidate_version.minor,
            candidate_version.patch,
        });
        self.emit(.{ .stage = .activating_release });
        return self.activate(root, candidate_version) catch |err| {
            self.log("phase: activation error={s}", .{@errorName(err)});
            const journal_state = self.readJournal(root) catch |journal_err| {
                self.log("phase: activation journal read error={s}", .{@errorName(journal_err)});
                self.disableAutostart(root) catch |disable_err| {
                    self.log("phase: disable-autostart error={s}", .{@errorName(disable_err)});
                };
                return error.RecoveryFailed;
            };
            if (journal_state) |state| {
                self.emit(.{ .stage = .recovering_transaction });
                self.log("phase: activation recovery journal={s} completed={d} current={d} created={d}", .{
                    @tagName(state.phase),
                    state.completed,
                    @intFromBool(state.current),
                    state.created,
                });
                self.validateRecoveryState(root, state) catch |recovery_err| {
                    self.log("phase: activation recovery validation error={s}", .{@errorName(recovery_err)});
                    self.disableAutostart(root) catch |disable_err| {
                        self.log("phase: disable-autostart error={s}", .{@errorName(disable_err)});
                    };
                    return error.RecoveryFailed;
                };
                _ = self.rollbackInterrupted(root, state) catch |rollback_err| {
                    self.log("phase: activation rollback error={s}", .{@errorName(rollback_err)});
                    self.disableAutostart(root) catch |disable_err| {
                        self.log("phase: disable-autostart error={s}", .{@errorName(disable_err)});
                    };
                    return error.RecoveryFailed;
                };
                return self.reject(root, err, .transaction);
            }
            self.log("phase: activation journal missing after error", .{});
            self.disableAutostart(root) catch |disable_err| {
                self.log("phase: disable-autostart error={s}", .{@errorName(disable_err)});
            };
            return error.RecoveryFailed;
        };
    }

    fn stage(self: *Engine, root: std.Io.Dir, archive: *const zip.Archive, candidate: manifest_mod.Manifest) !void {
        self.emit(.{ .stage = .preparing_files });
        try self.removeTreeIfExists(root, ".updates/staging");
        try self.ensureSafePath(root, ".updates/staging");
        try fs_compat.createDirPath(self.io, root, ".updates/staging");

        self.emit(.{ .stage = .installing_files });
        for (candidate.files) |record| {
            const entry = findPayloadEntry(archive, record.path) orelse {
                self.log("phase: stage file={s} error={s}", .{ record.path, @errorName(error.MissingPayload) });
                return error.MissingPayload;
            };
            self.log("phase: stage file={s} begin size={d} mode={d} compression={s}", .{
                record.path,
                record.size,
                record.mode,
                @tagName(entry.compression),
            });
            var destination_buffer: [std.fs.max_path_bytes]u8 = undefined;
            const destination = try std.fmt.bufPrint(&destination_buffer, ".updates/staging/{s}", .{record.path});
            if (std.fs.path.dirname(destination)) |parent| {
                self.ensureSafePath(root, parent) catch |err| {
                    self.log("phase: stage file={s} operation=ensure-parent error={s}", .{ record.path, @errorName(err) });
                    return err;
                };
                fs_compat.createDirPath(self.io, root, parent) catch |err| {
                    self.log("phase: stage file={s} operation=create-parent error={s}", .{ record.path, @errorName(err) });
                    return err;
                };
            }
            self.ensureSafePath(root, destination) catch |err| {
                self.log("phase: stage file={s} operation=ensure-destination error={s}", .{ record.path, @errorName(err) });
                return err;
            };
            var output = root.createFile(self.io, destination, .{}) catch |err| {
                self.log("phase: stage file={s} operation=create-file error={s}", .{ record.path, @errorName(err) });
                return err;
            };
            defer output.close(self.io);
            var output_buffer: [256]u8 = undefined;
            var output_writer = output.writer(self.io, &output_buffer);
            archive.copyEntry(self.io, entry, &output_writer.interface) catch |err| {
                self.log("phase: stage file={s} operation=copy-payload error={s}", .{ record.path, @errorName(err) });
                return err;
            };
            output_writer.end() catch |err| {
                self.log("phase: stage file={s} operation=flush-payload error={s}", .{ record.path, @errorName(err) });
                return err;
            };
            output.setPermissions(self.io, std.Io.File.Permissions.fromMode(@intCast(record.mode))) catch |err| {
                self.log("phase: stage file={s} operation=set-permissions error={s}", .{ record.path, @errorName(err) });
                return err;
            };
            fs_compat.syncFile(output) catch |err| {
                self.log("phase: stage file={s} operation=sync-file error={s}", .{ record.path, @errorName(err) });
                return err;
            };
            self.syncContainingDir(root, destination) catch |err| {
                self.log("phase: stage file={s} operation=sync-directory error={s}", .{ record.path, @errorName(err) });
                return err;
            };
            self.log("phase: stage file={s} complete", .{record.path});
        }

        for (paths.release_paths) |release_path| {
            const stage_path = try prefixedPath(self.allocator, ".updates/staging", release_path);
            defer self.allocator.free(stage_path);
            if (try fs_compat.pathKind(self.io, root, stage_path)) |kind| {
                if (kind != expectedKind(release_path)) {
                    self.log("phase: stage path={s} error={s}", .{ release_path, @errorName(error.InvalidRelease) });
                    return error.InvalidRelease;
                }
            }
        }
    }

    fn activate(self: *Engine, root: std.Io.Dir, version: Version) !RunResult {
        self.log("phase: activation setup begin", .{});
        try self.removeTreeIfExists(root, ".updates/rollback");
        try self.ensureSafePath(root, ".updates/rollback");
        try fs_compat.createDirPath(self.io, root, ".updates/rollback");
        const created = try self.findCreatedPaths(root);
        self.log("phase: activation setup created={d}", .{created});
        try self.writeJournal(root, .activating, version, 0, false, created);

        for (paths.release_paths, 0..) |release_path, index| {
            self.log("phase: activation path={s} index={d} begin", .{ release_path, index });
            const stage_path = try prefixedPath(self.allocator, ".updates/staging", release_path);
            defer self.allocator.free(stage_path);
            const has_candidate = (try fs_compat.pathKind(self.io, root, stage_path)) != null;
            if (!has_candidate) {
                try self.writeJournal(root, .activating, version, index + 1, false, created);
                self.log("phase: activation path={s} skipped", .{release_path});
                continue;
            }
            try self.ensureActiveKind(root, release_path);
            try self.writeJournal(root, .activating, version, index, false, created);
            const rollback_path = try prefixedPath(self.allocator, ".updates/rollback", release_path);
            defer self.allocator.free(rollback_path);
            var current_written = false;
            if ((try fs_compat.pathKind(self.io, root, release_path)) != null) {
                if (expectedKind(release_path) == .file) {
                    self.log("phase: activation path={s} operation=copy-rollback", .{release_path});
                    try self.copyIfExists(root, release_path, rollback_path);
                } else {
                    try self.writeJournal(root, .activating, version, index, true, created);
                    current_written = true;
                    self.log("phase: activation path={s} operation=move-rollback", .{release_path});
                    try self.moveIfExists(root, release_path, rollback_path);
                }
            }
            if (!current_written) {
                try self.writeJournal(root, .activating, version, index, true, created);
            }
            self.log("phase: activation path={s} operation=move-staged", .{release_path});
            try self.moveIfExists(root, stage_path, release_path);
            try self.writeJournal(root, .activating, version, index + 1, false, created);
            self.log("phase: activation path={s} complete", .{release_path});
        }

        try self.writeJournal(root, .activated_pending, version, paths.release_paths.len, false, created);
        self.log("phase: activation complete result=activated_pending", .{});
        return .activated_pending;
    }

    fn findCreatedPaths(self: *Engine, root: std.Io.Dir) !usize {
        var created: usize = 0;
        for (paths.release_paths, 0..) |release_path, index| {
            const stage_path = try prefixedPath(self.allocator, ".updates/staging", release_path);
            defer self.allocator.free(stage_path);
            if ((try fs_compat.pathKind(self.io, root, stage_path)) != null and
                (try fs_compat.pathKind(self.io, root, release_path)) == null)
            {
                created |= @as(usize, 1) << @intCast(index);
            }
        }
        return created;
    }

    fn recover(self: *Engine, root: std.Io.Dir, journal: Journal) !RunResult {
        self.log("phase: recovery validation begin", .{});
        try self.validateRecoveryState(root, journal);
        self.log("phase: recovery validation complete", .{});
        return switch (journal.phase) {
            .activating => blk: {
                self.log("phase: recovery action=rollback-interrupted", .{});
                break :blk self.rollbackInterrupted(root, journal);
            },
            .activated_pending => if (try self.pathExists(root, ".updates/boot-ok")) blk: {
                self.log("phase: recovery action=commit boot-ok=present", .{});
                self.emit(.{ .stage = .committing });
                break :blk self.commit(root, journal.version);
            } else blk: {
                self.log("phase: recovery action=rollback-pending boot-ok=absent", .{});
                break :blk self.rollbackPending(root, journal);
            },
            .committing => blk: {
                self.log("phase: recovery action=commit journal=committing", .{});
                self.emit(.{ .stage = .committing });
                break :blk self.commit(root, journal.version);
            },
        };
    }

    fn rollbackInterrupted(self: *Engine, root: std.Io.Dir, journal: Journal) !RunResult {
        self.log("phase: rollback begin kind=interrupted completed={d} current={d} created={d}", .{
            journal.completed,
            @intFromBool(journal.current),
            journal.created,
        });
        for (paths.release_paths, 0..) |release_path, index| {
            const rollback_path = try prefixedPath(self.allocator, ".updates/rollback", release_path);
            defer self.allocator.free(rollback_path);
            const should_restore = index < journal.completed or (index == journal.completed and journal.current);
            self.log("phase: rollback path={s} restore={d} created={d}", .{
                release_path,
                @intFromBool(should_restore),
                @intFromBool(journal.created & (@as(usize, 1) << @intCast(index)) != 0),
            });
            try self.rollbackReleasePath(root, release_path, rollback_path, should_restore, journal.created & (@as(usize, 1) << @intCast(index)) != 0);
        }
        try self.quarantineArchiveIfOwned(root, journal.version);
        try self.removeTreeIfExists(root, ".updates/staging");
        try self.removeTreeIfExists(root, ".updates/rollback");
        try self.removeFileIfExists(root, ".updates/boot-ok");
        try self.removeFileIfExists(root, ".updates/transaction");
        self.log("phase: rollback complete result=rolled_back", .{});
        return .rolled_back;
    }

    fn rollbackPending(self: *Engine, root: std.Io.Dir, journal: Journal) !RunResult {
        self.log("phase: rollback begin kind=pending created={d}", .{journal.created});
        for (paths.release_paths, 0..) |release_path, index| {
            const rollback_path = try prefixedPath(self.allocator, ".updates/rollback", release_path);
            self.log("phase: rollback path={s} restore=1 created={d}", .{
                release_path,
                @intFromBool(journal.created & (@as(usize, 1) << @intCast(index)) != 0),
            });
            defer self.allocator.free(rollback_path);
            try self.rollbackReleasePath(root, release_path, rollback_path, true, journal.created & (@as(usize, 1) << @intCast(index)) != 0);
        }
        try self.quarantineArchiveIfOwned(root, journal.version);
        try self.removeTreeIfExists(root, ".updates/staging");
        try self.removeTreeIfExists(root, ".updates/rollback");
        try self.removeFileIfExists(root, ".updates/boot-ok");
        try self.removeFileIfExists(root, ".updates/transaction");
        self.log("phase: rollback complete result=rolled_back", .{});
        return .rolled_back;
    }

    fn rollbackReleasePath(
        self: *Engine,
        root: std.Io.Dir,
        release_path: []const u8,
        rollback_path: []const u8,
        should_restore: bool,
        was_created: bool,
    ) !void {
        const has_rollback = (try fs_compat.pathKind(self.io, root, rollback_path)) != null;
        self.log("phase: rollback path={s} rollback-present={d}", .{ release_path, @intFromBool(has_rollback) });
        if (should_restore) {
            if (has_rollback) {
                if (expectedKind(release_path) == .directory) try self.removeOwned(root, release_path);
                try self.moveIfExists(root, rollback_path, release_path);
                self.log("phase: rollback path={s} action=restore", .{release_path});
            } else if (was_created) {
                try self.removeOwned(root, release_path);
                self.log("phase: rollback path={s} action=remove-created", .{release_path});
            }
        } else if (has_rollback) {
            try self.removeOwned(root, rollback_path);
            self.log("phase: rollback path={s} action=remove-unused-rollback", .{release_path});
        }
    }

    fn commit(self: *Engine, root: std.Io.Dir, version: Version) !RunResult {
        self.log("phase: commit begin version={d}.{d}.{d}", .{ version.major, version.minor, version.patch });
        try self.writeJournal(root, .committing, version, paths.release_paths.len, false, 0);
        var version_buffer: [64]u8 = undefined;
        const version_text = if (version.beta) |beta|
            try std.fmt.bufPrint(&version_buffer, "{d}.{d}.{d}B{d}\n", .{ version.major, version.minor, version.patch, beta })
        else
            try std.fmt.bufPrint(&version_buffer, "{d}.{d}.{d}\n", .{ version.major, version.minor, version.patch });
        try self.writeAtomic(root, ".updates/installed-version", version_text);
        try self.removeTreeIfExists(root, ".updates/rollback");
        try self.removeTreeIfExists(root, ".updates/staging");
        try self.removeFileIfExists(root, ".updates/boot-ok");
        if (try self.archiveMatchesVersion(root, version)) {
            try self.removeFileIfExists(root, paths.archive_name);
        } else {
            self.log("phase: commit archive retained ownership=other", .{});
        }
        try self.removeFileIfExists(root, ".updates/transaction");
        self.log("phase: commit complete version={d}.{d}.{d}", .{ version.major, version.minor, version.patch });
        return .committed;
    }

    fn reject(self: *Engine, root: std.Io.Dir, reason: anyerror, failure: FailureKind) !RunResult {
        self.log("phase: reject begin reason={s}", .{@errorName(reason)});
        try self.quarantineArchive(root);
        var status_buffer: [128]u8 = undefined;
        const status = try std.fmt.bufPrint(&status_buffer, "rejected: {s}\n", .{@errorName(reason)});
        try self.writeAtomic(root, ".updates/status", status);
        self.log("phase: reject complete reason={s}", .{@errorName(reason)});
        self.emit(.{ .failed = failure });
        return .rejected;
    }

    fn quarantineArchive(self: *Engine, root: std.Io.Dir) !void {
        if ((try fs_compat.pathKind(self.io, root, paths.archive_name)) == null) {
            self.log("phase: quarantine archive=absent", .{});
            return;
        }
        self.log("phase: quarantine begin archive={s}", .{paths.archive_name});
        try self.ensureSafePath(root, ".updates/rejected");
        try fs_compat.createDirPath(self.io, root, ".updates/rejected");
        var destination_buffer: [std.fs.max_path_bytes]u8 = undefined;
        var name_buffer: [64]u8 = undefined;
        var suffix: usize = 0;
        while (true) : (suffix += 1) {
            const name = if (suffix == 0)
                "argon.zip"
            else
                try std.fmt.bufPrint(&name_buffer, "argon-{d}.zip", .{suffix});
            const destination = try std.fmt.bufPrint(&destination_buffer, ".updates/rejected/{s}", .{name});
            if (!(try self.pathExists(root, destination))) {
                try root.rename(paths.archive_name, root, destination, self.io);
                try self.syncContainingDir(root, paths.archive_name);
                try self.syncContainingDir(root, destination);
                self.log("phase: quarantine complete destination={s}", .{destination});
                break;
            }
        }
    }

    fn quarantineArchiveIfOwned(self: *Engine, root: std.Io.Dir, version: Version) !void {
        if (!(try self.archiveMatchesVersion(root, version))) {
            self.log("phase: quarantine archive retained ownership=other", .{});
            return;
        }
        try self.quarantineArchive(root);
    }

    fn archiveMatchesVersion(self: *Engine, root: std.Io.Dir, version: Version) !bool {
        const kind = try fs_compat.pathKind(self.io, root, paths.archive_name);
        if (kind == null) {
            self.log("phase: archive ownership=absent", .{});
            return false;
        }
        if (kind.? != .file) {
            self.log("phase: archive ownership=invalid-kind", .{});
            return false;
        }
        const archive_version = self.readArchiveVersion(root) catch |err| {
            self.log("phase: archive ownership read error={s}", .{@errorName(err)});
            return false;
        };
        const matches = archive_version.compare(version) == .eq;
        self.log("phase: archive ownership matches={d}", .{@intFromBool(matches)});
        return matches;
    }

    fn readInstalledVersion(self: *Engine, root: std.Io.Dir) !?Version {
        try self.ensureSafePath(root, ".updates/installed-version");
        const bytes = root.readFileAlloc(self.io, ".updates/installed-version", self.allocator, std.Io.Limit.limited(128)) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        defer self.allocator.free(bytes);
        return Version.parse(std.mem.trim(u8, bytes, " \t\r\n")) catch error.InvalidInstalledVersion;
    }

    fn readArchiveVersion(self: *Engine, root: std.Io.Dir) !Version {
        const archive_file = try root.openFile(self.io, paths.archive_name, .{ .allow_directory = true });
        var archive = zip.Archive.open(self.allocator, self.io, archive_file) catch |err| {
            return err;
        };
        defer archive.deinit();

        const manifest_entry = archive.find("manifest.toml") orelse return error.MissingManifest;
        var manifest_writer: std.Io.Writer.Allocating = .init(self.allocator);
        defer manifest_writer.deinit();
        try archive.copyEntry(self.io, manifest_entry, &manifest_writer.writer);
        const manifest_bytes = try manifest_writer.toOwnedSlice();
        defer self.allocator.free(manifest_bytes);

        var manifest = try manifest_mod.parseManifest(self.allocator, manifest_bytes);
        defer manifest.deinit(self.allocator);
        return manifest.version;
    }

    fn readJournal(self: *Engine, root: std.Io.Dir) !?Journal {
        try self.ensureSafePath(root, ".updates/transaction");
        const bytes = root.readFileAlloc(self.io, ".updates/transaction", self.allocator, std.Io.Limit.limited(512)) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        defer self.allocator.free(bytes);
        return try parseJournal(bytes);
    }

    fn writeJournal(self: *Engine, root: std.Io.Dir, phase: Phase, version: Version, completed: usize, current: bool, created: usize) !void {
        self.log("phase: journal write phase={s} version={d}.{d}.{d} completed={d} current={d} created={d}", .{
            @tagName(phase),
            version.major,
            version.minor,
            version.patch,
            completed,
            @intFromBool(current),
            created,
        });
        var buffer: [256]u8 = undefined;
        const text = if (version.beta) |beta|
            try std.fmt.bufPrint(&buffer, "phase={s}\nversion={d}.{d}.{d}B{d}\ncompleted={d}\ncurrent={d}\ncreated={d}\n", .{
                @tagName(phase), version.major, version.minor, version.patch, beta, completed, @intFromBool(current), created,
            })
        else
            try std.fmt.bufPrint(&buffer, "phase={s}\nversion={d}.{d}.{d}\ncompleted={d}\ncurrent={d}\ncreated={d}\n", .{
                @tagName(phase), version.major, version.minor, version.patch, completed, @intFromBool(current), created,
            });
        self.writeAtomic(root, ".updates/transaction", text) catch |err| {
            self.log("phase: journal write error={s}", .{@errorName(err)});
            return err;
        };
    }

    fn writeAtomic(self: *Engine, root: std.Io.Dir, destination: []const u8, data: []const u8) !void {
        self.log("phase: atomic write path={s} bytes={d} begin", .{ destination, data.len });
        const temporary = try std.fmt.allocPrint(self.allocator, "{s}.tmp", .{destination});
        defer self.allocator.free(temporary);
        if (std.fs.path.dirname(temporary)) |parent| {
            try self.ensureSafePath(root, parent);
            try fs_compat.createDirPath(self.io, root, parent);
        }
        try self.ensureSafePath(root, temporary);
        try self.ensureSafePath(root, destination);
        var file = try root.createFile(self.io, temporary, .{});
        var closed = false;
        var renamed = false;
        defer {
            if (!closed) file.close(self.io);
            if (!renamed) root.deleteFile(self.io, temporary) catch {};
        }
        try file.writeStreamingAll(self.io, data);
        try fs_compat.syncFile(file);
        file.close(self.io);
        closed = true;
        try root.rename(temporary, root, destination, self.io);
        renamed = true;
        try self.syncContainingDir(root, destination);
        self.log("phase: atomic write path={s} complete", .{destination});
    }

    fn ensureActiveKind(self: *Engine, root: std.Io.Dir, release_path: []const u8) !void {
        if (try fs_compat.pathKind(self.io, root, release_path)) |kind| {
            if (kind != expectedKind(release_path)) return error.InvalidRelease;
        }
    }

    fn moveIfExists(self: *Engine, root: std.Io.Dir, source: []const u8, destination: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, source)) == null) {
            self.log("phase: move source={s} destination={s} skipped=absent", .{ source, destination });
            return;
        }
        self.log("phase: move source={s} destination={s} begin", .{ source, destination });
        try self.ensureSafePath(root, destination);
        if (std.fs.path.dirname(destination)) |parent| {
            try self.ensureSafePath(root, parent);
            try fs_compat.createDirPath(self.io, root, parent);
        }
        try root.rename(source, root, destination, self.io);
        try self.syncContainingDir(root, source);
        try self.syncContainingDir(root, destination);
        self.log("phase: move source={s} destination={s} complete", .{ source, destination });
    }

    fn copyIfExists(self: *Engine, root: std.Io.Dir, source: []const u8, destination: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, source)) == null) {
            self.log("phase: copy source={s} destination={s} skipped=absent", .{ source, destination });
            return;
        }
        self.log("phase: copy source={s} destination={s} begin", .{ source, destination });
        try self.ensureSafePath(root, destination);
        if (std.fs.path.dirname(destination)) |parent| {
            try self.ensureSafePath(root, parent);
            try fs_compat.createDirPath(self.io, root, parent);
        }
        try fs_compat.copyFile(self.io, root, source, root, destination);
        var copied = try root.openFile(self.io, destination, .{ .allow_directory = true });
        defer copied.close(self.io);
        try fs_compat.syncFile(copied);
        try self.syncContainingDir(root, destination);
        self.log("phase: copy source={s} destination={s} complete", .{ source, destination });
    }

    fn removeOwned(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, path)) == null) {
            self.log("phase: remove path={s} skipped=absent", .{path});
            return;
        }
        self.log("phase: remove path={s} begin", .{path});
        try root.deleteTree(self.io, path);
        try self.syncContainingDir(root, path);
        self.log("phase: remove path={s} complete", .{path});
    }

    fn removeTreeIfExists(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, path)) == null) {
            self.log("phase: remove-tree path={s} skipped=absent", .{path});
            return;
        }
        self.log("phase: remove-tree path={s} begin", .{path});
        try root.deleteTree(self.io, path);
        try self.syncContainingDir(root, path);
        self.log("phase: remove-tree path={s} complete", .{path});
    }

    fn removeFileIfExists(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, path)) == null) {
            self.log("phase: remove-file path={s} skipped=absent", .{path});
            return;
        }
        self.log("phase: remove-file path={s} begin", .{path});
        try root.deleteFile(self.io, path);
        try self.syncContainingDir(root, path);
        self.log("phase: remove-file path={s} complete", .{path});
    }

    fn pathExists(self: *Engine, root: std.Io.Dir, path: []const u8) !bool {
        return (try fs_compat.pathKind(self.io, root, path)) != null;
    }

    fn hasExistingRelease(self: *Engine, root: std.Io.Dir) !bool {
        // The stock firmware may create these directories before Argon is installed.
        const argon_marker = ".bin/argon";
        if ((try fs_compat.pathKind(self.io, root, argon_marker)) != null) {
            self.log("phase: existing release path={s}", .{argon_marker});
            return true;
        }
        return false;
    }

    fn classifyOperation(root: std.Io.Dir) OperationKind {
        if (pathMayExist(root, ".updates/installed-version") or
            pathMayExist(root, ".bin/argon")) return .update;
        return .install;
    }

    fn pathMayExist(root: std.Io.Dir, path: []const u8) bool {
        _ = fs_compat.statAt(root, path, false) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return true,
        };
        return true;
    }

    fn ensureSafePath(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        _ = try fs_compat.pathKind(self.io, root, path);
    }

    fn validateRecoveryState(self: *Engine, root: std.Io.Dir, journal: Journal) !void {
        switch (journal.phase) {
            .activating, .activated_pending => {
                try self.requireDirectory(root, ".updates/staging");
                try self.requireDirectory(root, ".updates/rollback");
                try self.validateRecoveryTree(root, ".updates/staging");
                try self.validateRecoveryTree(root, ".updates/rollback");
            },
            .committing => {
                try self.validateOptionalDirectory(root, ".updates/staging");
                try self.validateOptionalDirectory(root, ".updates/rollback");
                if ((try fs_compat.pathKind(self.io, root, ".updates/staging")) != null) {
                    try self.validateRecoveryTree(root, ".updates/staging");
                }
                if ((try fs_compat.pathKind(self.io, root, ".updates/rollback")) != null) {
                    try self.validateRecoveryTree(root, ".updates/rollback");
                }
            },
        }
    }

    fn validateRecoveryTree(self: *Engine, root: std.Io.Dir, container: []const u8) !void {
        var directory = try root.openDir(self.io, container, .{ .iterate = true, .follow_symlinks = false });
        defer directory.close(self.io);
        var walker = try directory.walk(self.allocator);
        defer walker.deinit();
        while (try walker.next(self.io)) |entry| {
            if (!isAllowedRecoveryEntry(entry.path, entry.kind)) return error.InvalidJournal;
        }
    }

    fn requireDirectory(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        if ((try fs_compat.pathKind(self.io, root, path)) != .directory) return error.InvalidJournal;
    }

    fn validateOptionalDirectory(self: *Engine, root: std.Io.Dir, path: []const u8) !void {
        if (try fs_compat.pathKind(self.io, root, path)) |kind| {
            if (kind != .directory) return error.InvalidJournal;
        }
    }

    fn syncContainingDir(self: *Engine, root: std.Io.Dir, entry_path: []const u8) !void {
        const parent = containingPath(entry_path);
        if (!std.mem.eql(u8, parent, ".") and parent.len != 0) {
            try self.ensureSafePath(root, parent);
            // Keep an actual directory descriptor for the fsync below.
            var directory = try root.openDir(self.io, parent, .{ .iterate = true, .follow_symlinks = false });
            defer directory.close(self.io);
            try self.syncDirectory(directory, parent);
            return;
        }
        try self.syncDirectory(root, ".");
    }

    fn disableAutostart(self: *Engine, root: std.Io.Dir) !void {
        self.log("phase: disable-autostart begin", .{});
        try self.writeAtomic(root, ".config/argon-disable-autostart", "disabled\n");
        self.log("phase: disable-autostart complete", .{});
    }

    fn log(self: *Engine, comptime format: []const u8, args: anytype) void {
        if (self.log_file == null) return;
        var buffer: [2048]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, format ++ "\n", args) catch return;
        self.log_file.?.writeStreamingAll(self.io, message) catch {};
    }

    fn emit(self: *Engine, event: ProgressEvent) void {
        if (self.progress) |sink| sink.publish(event);
    }
    fn syncDirectory(self: *Engine, directory: std.Io.Dir, path: []const u8) !void {
        const errno = fs_compat.syncDirectoryErrno(directory);
        if (directorySyncError(errno)) |err| {
            self.log("phase: sync-directory path={s} errno={d} error={s}", .{ path, errno, @errorName(err) });
            return err;
        }
        self.log("phase: sync-directory path={s} errno={d} result=ok", .{ path, errno });
    }
};

fn directorySyncError(errno: c_int) ?anyerror {
    return fs_compat.syncError(errno);
}

fn containingPath(entry_path: []const u8) []const u8 {
    return std.fs.path.dirname(entry_path) orelse ".";
}

fn packageFailureKind(err: anyerror) FailureKind {
    return switch (err) {
        error.TruncatedArchive,
        error.UnsupportedZip64,
        error.MultiDiskArchive,
        error.EncryptedEntry,
        error.DataDescriptor,
        error.UnsupportedFlags,
        error.UnsupportedVersion,
        error.UnsupportedCompression,
        error.DuplicateEntry,
        error.UnsafePath,
        error.SpecialEntry,
        error.InvalidEntry,
        error.CrcMismatch,
        error.SizeMismatch,
        error.MissingField,
        error.DuplicateField,
        error.InvalidField,
        error.UnsupportedFormat,
        error.TargetMismatch,
        error.UpdaterTooOld,
        error.NotNewer,
        error.DuplicateFile,
        error.MissingManifest,
        error.MissingPayload,
        error.UnexpectedPayload,
        error.ModeMismatch,
        error.HashMismatch,
        => .validation,
        else => .transaction,
    };
}

fn installedVersionFailureKind(err: anyerror) FailureKind {
    return if (err == error.InvalidInstalledVersion) .validation else .transaction;
}

fn stageFailureKind(err: anyerror) FailureKind {
    return switch (err) {
        error.MissingPayload, error.InvalidRelease => .validation,
        else => .transaction,
    };
}

test "transaction installs a release into an empty root" {
    var fixture = try TransactionFixture.empty();
    defer fixture.deinit();
    try std.testing.expectEqual(.activated_pending, try fixture.run());
    try fixture.expectReleaseFile(".bin/argon", "new-argon");
    try fixture.expectMissing("Roms/Game.gb");
}

test "transaction publishes first-install progress in order" {
    var fixture = try TransactionFixture.withFirstInstallCandidate();
    defer fixture.deinit();
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.activated_pending, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .install },
        .{ .stage = .verifying_release },
        .{ .stage = .preparing_files },
        .{ .stage = .installing_files },
        .{ .stage = .activating_release },
    });
}

test "transaction publishes update operation for an installed release" {
    var fixture = try TransactionFixture.withInstalledRelease();
    defer fixture.deinit();
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.activated_pending, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .update },
        .{ .stage = .verifying_release },
        .{ .stage = .preparing_files },
        .{ .stage = .installing_files },
        .{ .stage = .activating_release },
    });
}

test "transaction publishes recovery while handling activation failure" {
    var fixture = try TransactionFixture.withWrongReleaseKind();
    defer fixture.deinit();
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.rejected, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .update },
        .{ .stage = .verifying_release },
        .{ .stage = .preparing_files },
        .{ .stage = .installing_files },
        .{ .stage = .activating_release },
        .{ .stage = .recovering_transaction },
        .{ .failed = .transaction },
    });
}

test "transaction classifies staging failures by source" {
    try std.testing.expectEqual(.validation, stageFailureKind(error.MissingPayload));
    try std.testing.expectEqual(.validation, stageFailureKind(error.InvalidRelease));
    try std.testing.expectEqual(.transaction, stageFailureKind(error.AccessDenied));
}

test "transaction classifies installed-version path errors as transaction failures" {
    var fixture = try TransactionFixture.withInstalledRelease();
    defer fixture.deinit();
    try fixture.removeRelative(".updates/installed-version");
    try fixture.tmp.dir.symLink(std.testing.io, "Roms/Game.gb", ".updates/installed-version", .{});
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.rejected, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .update },
        .{ .failed = .transaction },
    });
}

test "transaction publishes recovery after finding a pending journal" {
    var fixture = try TransactionFixture.withPendingActivation();
    defer fixture.deinit();
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.rolled_back, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .update },
        .{ .stage = .recovering_transaction },
    });
}

test "transaction publishes validation failure before rejecting a malformed archive" {
    var fixture = try TransactionFixture.withInvalidArchive();
    defer fixture.deinit();
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.rejected, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .install },
        .{ .failed = .validation },
    });
}

test "transaction publishes update before rejecting a malformed archive" {
    var fixture = try TransactionFixture.withInstalledRelease();
    defer fixture.deinit();
    try fixture.writeRelative("argon.zip", "not-a-zip");
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.rejected, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .update },
        .{ .failed = .validation },
    });
    try fixture.expectReleaseFile(".updates/status", "rejected: TruncatedArchive\n");
}

test "transaction publishes update before rejecting a malformed installed version" {
    var fixture = try TransactionFixture.withInstalledRelease();
    defer fixture.deinit();
    try fixture.writeRelative(".updates/installed-version", "not-a-version\n");
    var recorder = ProgressRecorder.init();

    try std.testing.expectEqual(.rejected, try fixture.runWithSink(&recorder));
    try recorder.expect(&.{
        .{ .stage = .checking_package },
        .{ .operation = .update },
        .{ .failed = .validation },
    });
    try fixture.expectReleaseFile(".updates/status", "rejected: InvalidInstalledVersion\n");
}

test "transaction persists a beta release version after commit" {
    var fixture = try TransactionFixture.withFirstInstallBetaCandidate();
    defer fixture.deinit();

    try std.testing.expectEqual(.activated_pending, try fixture.run());
    try fixture.writeBootOk();
    try std.testing.expectEqual(.committed, try fixture.run());
    try fixture.expectReleaseFile(".updates/installed-version", "2.0.0B13\n");
}

const ProgressRecorder = struct {
    events: [32]ProgressEvent = undefined,
    len: usize = 0,

    fn init() ProgressRecorder {
        return .{};
    }

    fn sink(self: *ProgressRecorder) ProgressSink {
        return .{ .context = self, .callback = record };
    }

    fn record(context: ?*anyopaque, event: ProgressEvent) void {
        const self: *ProgressRecorder = @ptrCast(@alignCast(context.?));
        self.events[self.len] = event;
        self.len += 1;
    }

    fn expect(self: *const ProgressRecorder, expected: []const ProgressEvent) !void {
        try std.testing.expectEqual(expected.len, self.len);
        for (expected, 0..) |event, index| {
            try std.testing.expectEqual(event, self.events[index]);
        }
    }
};

test "transaction accepts first install with pre-existing system directories" {
    var fixture = try TransactionFixture.withFirstInstallCandidate();
    defer fixture.deinit();
    try fixture.writeRelative(".system/stock-theme", "stock-system");
    try fixture.writeRelative(".systems/stock-console", "stock-systems");

    try std.testing.expectEqual(.activated_pending, try fixture.run());
    try fixture.expectReleaseFile(".bin/argon", "new-argon");
}

test "transaction rolls back a first install without leaving release paths active" {
    var fixture = try TransactionFixture.withFirstInstallCandidate();
    defer fixture.deinit();
    try std.testing.expectEqual(.activated_pending, try fixture.run());
    try fixture.expectReleaseFile(".bin/argon", "new-argon");
    try fixture.expectReleaseFile(".system/theme", "new-system");
    try fixture.expectReleaseFile(".systems/game", "new-systems");
    try fixture.expectReleaseFile(".tmp_update/updater", "new-updater");
    try fixture.expectReleaseFile(".tmp_update/argon-update", "new-helper");
    try std.testing.expectEqual(.rolled_back, try fixture.run());
    try fixture.expectAbsent(".bin/argon");
    try fixture.expectAbsent(".system");
    try fixture.expectAbsent(".systems");
    try fixture.expectAbsent(".tmp_update/updater");
    try fixture.expectAbsent(".tmp_update/argon-update");
    try fixture.expectRejectedArchive();
    try fixture.expectUserDataUnchanged();
}

test "transaction first install avoids standard metadata and file sync I/O" {
    var fixture = try TransactionFixture.withFirstInstallCandidate();
    defer fixture.deinit();
    var statless = StatlessIo.init(std.testing.io);
    try std.testing.expectEqual(.activated_pending, try fixture.runWithIo(statless.io()));
}

test "transaction upgrades release paths without touching user data" {
    var fixture = try TransactionFixture.withInstalledRelease();
    defer fixture.deinit();
    _ = try fixture.run();
    try fixture.expectUserDataUnchanged();
    try fixture.expectReleaseFile(".bin/argon", "new-argon");
}

test "transaction preserves omitted release paths and boot seeds" {
    var fixture = try TransactionFixture.withInstalledReleaseAndSeeds();
    defer fixture.deinit();
    try std.testing.expectEqual(.activated_pending, try fixture.run());
    try fixture.expectReleaseFile(".bin/argon", "new-argon");
    try fixture.expectReleaseFile(".system/config", "old-system");
    try fixture.expectReleaseFile(".systems/game", "old-systems");
    try fixture.expectReleaseFile(".tmp_update/updater", "old-updater");
    try fixture.expectReleaseFile(".tmp_update/argon-update", "old-helper");
    try fixture.expectUserDataUnchanged();
    try fixture.writeBootOk();
    try std.testing.expectEqual(.committed, try fixture.run());
    try fixture.expectReleaseFile(".system/config", "old-system");
    try fixture.expectReleaseFile(".systems/game", "old-systems");
    try fixture.expectReleaseFile(".tmp_update/updater", "old-updater");
    try fixture.expectReleaseFile(".tmp_update/argon-update", "old-helper");
    try fixture.expectUserDataUnchanged();
}

test "transaction restores the updater seed after an interrupted boundary" {
    var fixture = try TransactionFixture.withInterruptedSeedActivation(".tmp_update/updater", "old-updater", 3);
    defer fixture.deinit();
    try std.testing.expectEqual(.rolled_back, try fixture.run());
    try fixture.expectReleaseFile(".tmp_update/updater", "old-updater");
    try fixture.expectMissing("argon.zip");
}

test "transaction restores the helper seed after an interrupted boundary" {
    var fixture = try TransactionFixture.withInterruptedSeedActivation(".tmp_update/argon-update", "old-helper", 4);
    defer fixture.deinit();
    try std.testing.expectEqual(.rolled_back, try fixture.run());
    try fixture.expectReleaseFile(".tmp_update/argon-update", "old-helper");
    try fixture.expectMissing("argon.zip");
}

test "transaction keeps both boot seeds present across an interrupted pending rollback" {
    const seeds = [_]struct { path: []const u8, active: []const u8 }{
        .{ .path = ".tmp_update/updater", .active = "new-updater" },
        .{ .path = ".tmp_update/argon-update", .active = "new-helper" },
    };
    for (seeds) |seed| {
        var fixture = try TransactionFixture.withPendingActivationAndSeeds();
        defer fixture.deinit();
        var interrupted_io = InterruptedRestoreIo.init(std.testing.io, seed.path);
        try std.testing.expectError(error.RecoveryFailed, fixture.runWithIo(interrupted_io.io()));
        try fixture.expectReleaseFile(".tmp_update/updater", if (std.mem.eql(u8, seed.path, ".tmp_update/updater")) seed.active else "old-updater");
        try fixture.expectReleaseFile(".tmp_update/argon-update", "new-helper");
        try fixture.expectPresent(".updates/transaction");
        try std.testing.expectEqual(.rolled_back, try fixture.run());
        try fixture.expectReleaseFile(".tmp_update/updater", "old-updater");
        try fixture.expectReleaseFile(".tmp_update/argon-update", "old-helper");
        try fixture.expectRejectedArchive();
    }
}

test "transaction commits after boot-ok and removes archive last" {
    var fixture = try TransactionFixture.withPendingActivation();
    defer fixture.deinit();
    try fixture.writeBootOk();
    try std.testing.expectEqual(.committed, try fixture.run());
    try fixture.expectMissing("argon.zip");
    try fixture.expectNoRollback();
}

test "transaction rolls back a pending release without boot-ok" {
    var fixture = try TransactionFixture.withPendingActivation();
    defer fixture.deinit();
    try std.testing.expectEqual(.rolled_back, try fixture.run());
    try fixture.expectReleaseFile(".bin/argon", "old-argon");
    try fixture.expectMissing("argon.zip");
    try fixture.expectRejectedArchive();
    try fixture.expectUserDataUnchanged();
    try std.testing.expectEqual(.no_update, try fixture.run());
}

test "transaction retains pending journal when rollback quarantine fails" {
    var fixture = try TransactionFixture.withPendingActivation();
    defer fixture.deinit();
    try fixture.writeRelative(".updates/rejected", "blocking-file");
    try std.testing.expectError(error.RecoveryFailed, fixture.run());
    try fixture.expectArchivePresent();
    try fixture.expectPresent(".updates/transaction");
    try fixture.expectReleaseFile(".bin/argon", "old-argon");
    try fixture.removeRelative(".updates/rejected");
    try std.testing.expectEqual(.rolled_back, try fixture.run());
    try fixture.expectMissing("argon.zip");
    try fixture.expectRejectedArchive();
    try fixture.expectAbsent(".updates/transaction");
    try std.testing.expectEqual(.no_update, try fixture.run());
}

test "transaction recovers an interrupted activation from its journal" {
    var fixture = try TransactionFixture.withInterruptedActivation();
    defer fixture.deinit();
    try std.testing.expectEqual(.rolled_back, try fixture.run());
    try fixture.expectConsistentInstalledRelease();
    try fixture.expectMissing("argon.zip");
    try fixture.expectRejectedArchive();
    try fixture.expectUserDataUnchanged();
}

test "transaction quarantines a rejected archive without overwriting prior diagnostics" {
    var fixture = try TransactionFixture.withInvalidArchive();
    defer fixture.deinit();
    try std.testing.expectEqual(.rejected, try fixture.run());
    try fixture.expectTwoUniqueRejectedArchivesAfterSecondRun();
}

test "transaction never traverses user data paths" {
    var fixture = try TransactionFixture.withMaliciousPayload();
    defer fixture.deinit();
    try std.testing.expectEqual(.rejected, try fixture.run());
    try fixture.expectUserDataUnchanged();
}

test "transaction rejects symlinked update state without touching user data" {
    var fixture = try TransactionFixture.withSymlinkedUpdateState();
    defer fixture.deinit();
    try std.testing.expectError(error.RecoveryFailed, fixture.run());
    try fixture.expectUserDataUnchanged();
}

test "transaction validates every recovery entry before mutation" {
    var fixture = try TransactionFixture.withInstalledRelease();
    defer fixture.deinit();
    try fixture.writeRelative(".updates/staging/Roms/Game.gb", "recovery-attack");
    try fixture.writeRelative(".updates/transaction", "phase=activating\nversion=2.0.0\ncompleted=0\ncurrent=0\ncreated=0\n");
    try std.testing.expectError(error.RecoveryFailed, fixture.run());
    try fixture.expectReleaseFile(".bin/argon", "old-argon");
    try fixture.expectReleaseFile(".updates/staging/Roms/Game.gb", "recovery-attack");
    try fixture.expectUserDataUnchanged();
}

test "transaction rejects a release with a missing installed version" {
    var fixture = try TransactionFixture.withMissingInstalledVersion();
    defer fixture.deinit();
    try std.testing.expectEqual(.rejected, try fixture.run());
    try fixture.expectReleaseFile(".bin/argon", "old-argon");
    try fixture.expectUserDataUnchanged();
}

test "transaction preserves an active path when its type precondition fails" {
    var fixture = try TransactionFixture.withWrongReleaseKind();
    defer fixture.deinit();
    try std.testing.expectEqual(.rejected, try fixture.run());
    try fixture.expectReleaseFile(".bin/argon/keep", "old-release");
}

test "transaction retries commit cleanup from a committing journal" {
    var fixture = try TransactionFixture.withCommittingState();
    defer fixture.deinit();
    try std.testing.expectEqual(.committed, try fixture.run());
    try fixture.expectMissing("argon.zip");
    try fixture.expectNoRollback();
}

test "transaction fails closed on an incomplete journal" {
    var fixture = try TransactionFixture.empty();
    defer fixture.deinit();
    try fixture.writeRelative(".updates/transaction", "phase=activating\nversion=2.0.0\ncompleted=0\ncreated=0\n");
    try std.testing.expectError(error.RecoveryFailed, fixture.run());
    try fixture.expectReleaseFile(".config/argon-disable-autostart", "disabled\n");
}

test "transaction fails closed on duplicate journal fields" {
    var fixture = try TransactionFixture.empty();
    defer fixture.deinit();
    try fixture.writeRelative(".updates/transaction", "phase=activating\nversion=2.0.0\ncompleted=0\ncurrent=0\ncreated=0\ncurrent=1\n");
    try std.testing.expectError(error.RecoveryFailed, fixture.run());
    try fixture.expectReleaseFile(".config/argon-disable-autostart", "disabled\n");
}

test "transaction fails closed on an inconsistent pending journal" {
    var fixture = try TransactionFixture.empty();
    defer fixture.deinit();
    try fixture.writeRelative(".updates/transaction", "phase=activated_pending\nversion=2.0.0\ncompleted=0\ncurrent=0\ncreated=0\n");
    try std.testing.expectError(error.RecoveryFailed, fixture.run());
    try fixture.expectReleaseFile(".config/argon-disable-autostart", "disabled\n");
}

test "transaction synchronizes actual containing directories" {
    var fixture = try TransactionFixture.withPendingActivation();
    defer fixture.deinit();
    try fixture.writeRelative(".system/old", "old-system");
    try fixture.writeRelative(".systems/old", "old-systems");
    try fixture.writeRelative(".tmp_update/updater", "old-updater");
    try fixture.writeRelative(".updates/rejected/argon.zip", "old-rejected");

    var engine = Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(fixture.root),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    var root = try std.Io.Dir.openDirAbsolute(std.testing.io, fixture.root, .{ .iterate = true });
    defer root.close(std.testing.io);

    const cases = [_]struct { entry: []const u8, parent: []const u8 }{
        .{ .entry = ".bin/argon", .parent = ".bin" },
        .{ .entry = ".system", .parent = "." },
        .{ .entry = ".systems", .parent = "." },
        .{ .entry = ".tmp_update/updater", .parent = ".tmp_update" },
        .{ .entry = ".updates/transaction", .parent = ".updates" },
        .{ .entry = ".updates/staging/.bin/argon", .parent = ".updates/staging/.bin" },
        .{ .entry = ".updates/rollback/.bin/argon", .parent = ".updates/rollback/.bin" },
        .{ .entry = ".updates/rejected/argon.zip", .parent = ".updates/rejected" },
    };
    for (cases) |case| {
        try std.testing.expectEqualStrings(case.parent, containingPath(case.entry));
        try engine.syncContainingDir(root, case.entry);
    }
}

test "transaction opens directory handles with iteration enabled before syncing" {
    var fixture = try TransactionFixture.withFirstInstallCandidate();
    defer fixture.deinit();
    var tracking = OpenDirTrackingIo.init(std.testing.io);

    try std.testing.expectEqual(.activated_pending, try fixture.runWithIo(tracking.io()));
    try std.testing.expect(tracking.open_count > 0);
    try std.testing.expectEqual(@as(usize, 0), tracking.non_iterating_open_count);
}

test "transaction tolerates unsupported directory fsync while preserving fsync errors" {
    try std.testing.expectEqual(@as(?anyerror, null), directorySyncError(@intFromEnum(std.posix.E.NOSYS)));
    try std.testing.expectEqual(@as(?anyerror, error.InputOutput), directorySyncError(@intFromEnum(std.posix.E.IO)));
    try std.testing.expectEqual(@as(?anyerror, error.NoSpaceLeft), directorySyncError(@intFromEnum(std.posix.E.NOSPC)));
    try std.testing.expectEqual(@as(?anyerror, error.DiskQuota), directorySyncError(@intFromEnum(std.posix.E.DQUOT)));
    try std.testing.expectEqual(@as(?anyerror, error.AccessDenied), directorySyncError(@intFromEnum(std.posix.E.ACCES)));
    try std.testing.expectEqual(@as(?anyerror, error.AccessDenied), directorySyncError(@intFromEnum(std.posix.E.PERM)));
    try std.testing.expectEqual(@as(?anyerror, error.Unexpected), directorySyncError(0x7fff));
}

const ArchiveRecord = struct {
    path: []const u8,
    data: []const u8,
    mode: u32,
};

const TransactionFixture = struct {
    tmp: std.testing.TmpDir,
    root: []u8,

    fn empty() !TransactionFixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const root_path = try tmp.dir.realPath(std.testing.io, &root_buffer);
        const root = try std.testing.allocator.dupe(u8, root_buffer[0..root_path]);
        errdefer std.testing.allocator.free(root);
        var fixture = TransactionFixture{ .tmp = tmp, .root = root };
        errdefer fixture.deinit();
        try fixture.writeCandidateArchive();
        return fixture;
    }

    fn withInstalledRelease() !TransactionFixture {
        var fixture = try empty();
        errdefer fixture.deinit();
        try fixture.seedUserData();
        try fixture.writeRelative(".bin/argon", "old-argon");
        try fixture.writeRelative(".updates/installed-version", "1.0.0\n");
        return fixture;
    }

    fn withInstalledReleaseAndSeeds() !TransactionFixture {
        var fixture = try withInstalledRelease();
        errdefer fixture.deinit();
        try fixture.writeRelative(".system/config", "old-system");
        try fixture.writeRelative(".systems/game", "old-systems");
        try fixture.writeRelative(".tmp_update/updater", "old-updater");
        try fixture.writeRelative(".tmp_update/argon-update", "old-helper");
        return fixture;
    }

    fn withFirstInstallCandidate() !TransactionFixture {
        var fixture = try empty();
        errdefer fixture.deinit();
        try fixture.seedUserData();
        try fixture.writeCompleteCandidateArchive();
        return fixture;
    }

    fn withFirstInstallBetaCandidate() !TransactionFixture {
        var fixture = try empty();
        errdefer fixture.deinit();
        try fixture.seedUserData();
        try fixture.writeCompleteCandidateArchiveVersion("2.0.0B13");
        return fixture;
    }

    fn withPendingActivationAndSeeds() !TransactionFixture {
        var fixture = try withInstalledReleaseAndSeeds();
        errdefer fixture.deinit();
        try fixture.writeSeedCandidateArchive();
        _ = try fixture.run();
        return fixture;
    }

    fn withPendingActivation() !TransactionFixture {
        var fixture = try withInstalledRelease();
        errdefer fixture.deinit();
        _ = try fixture.run();
        return fixture;
    }

    fn withInterruptedActivation() !TransactionFixture {
        var fixture = try withInstalledRelease();
        errdefer fixture.deinit();
        try fixture.writeRelative(".updates/staging/.bin/argon", "new-argon");
        try fixture.writeRelative(".updates/rollback/.bin/argon", "old-argon");
        try fixture.removeRelative(".bin/argon");
        try fixture.writeRelative(".updates/transaction", "phase=activating\nversion=2.0.0\ncompleted=1\ncurrent=0\ncreated=0\n");
        return fixture;
    }

    fn withInterruptedSeedActivation(seed_path: []const u8, seed_data: []const u8, completed: usize) !TransactionFixture {
        var fixture = try withInstalledReleaseAndSeeds();
        errdefer fixture.deinit();
        try fixture.writeRelative(".updates/staging/.bin/argon", "new-argon");
        try fixture.removeRelative(seed_path);
        const rollback_path = try std.fmt.allocPrint(std.testing.allocator, ".updates/rollback/{s}", .{seed_path});
        defer std.testing.allocator.free(rollback_path);
        try fixture.writeRelative(rollback_path, seed_data);
        const journal = try std.fmt.allocPrint(std.testing.allocator, "phase=activating\nversion=2.0.0\ncompleted={d}\ncurrent=1\ncreated=0\n", .{completed});
        defer std.testing.allocator.free(journal);
        try fixture.writeRelative(".updates/transaction", journal);
        return fixture;
    }

    fn withInvalidArchive() !TransactionFixture {
        var fixture = try empty();
        errdefer fixture.deinit();
        try fixture.writeRelative("argon.zip", "not-a-zip");
        return fixture;
    }

    fn withMaliciousPayload() !TransactionFixture {
        var fixture = try empty();
        errdefer fixture.deinit();
        try fixture.seedUserData();
        try fixture.writeMaliciousArchive();
        return fixture;
    }

    fn withSymlinkedUpdateState() !TransactionFixture {
        var fixture = try empty();
        errdefer fixture.deinit();
        try fixture.seedUserData();
        try fixture.tmp.dir.symLink(std.testing.io, ".data", ".updates", .{ .is_directory = true });
        return fixture;
    }

    fn withMissingInstalledVersion() !TransactionFixture {
        var fixture = try withInstalledRelease();
        errdefer fixture.deinit();
        try fixture.removeRelative(".updates/installed-version");
        return fixture;
    }

    fn withWrongReleaseKind() !TransactionFixture {
        var fixture = try withInstalledRelease();
        errdefer fixture.deinit();
        try fixture.removeRelative(".bin/argon");
        try fixture.writeRelative(".bin/argon/keep", "old-release");
        return fixture;
    }

    fn withCommittingState() !TransactionFixture {
        var fixture = try withPendingActivation();
        errdefer fixture.deinit();
        try fixture.writeRelative(".updates/transaction", "phase=committing\nversion=2.0.0\ncompleted=5\ncurrent=0\ncreated=0\n");
        return fixture;
    }

    fn run(self: *TransactionFixture) !RunResult {
        return self.runWithIo(std.testing.io);
    }

    fn runWithSink(self: *TransactionFixture, recorder: *ProgressRecorder) !RunResult {
        var engine = Engine{
            .allocator = std.testing.allocator,
            .io = std.testing.io,
            .layout = paths.Layout.init(self.root),
            .target = "flip",
            .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
            .progress = recorder.sink(),
        };
        return engine.run();
    }

    fn runWithIo(self: *TransactionFixture, io: std.Io) !RunResult {
        var engine = Engine{
            .allocator = std.testing.allocator,
            .io = io,
            .layout = paths.Layout.init(self.root),
            .target = "flip",
            .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
        };
        return engine.run();
    }

    fn seedUserData(self: *TransactionFixture) !void {
        try self.writeRelative("Roms/Game.gb", "user-rom");
        try self.writeRelative("Saves/Game.sav", "user-save");
        try self.writeRelative(".data/settings", "user-data");
        try self.writeRelative(".logs/update.log", "user-log");
    }

    fn writeCandidateArchive(self: *TransactionFixture) !void {
        try self.writeArchive("argon.zip", "payload/.bin/argon", "new-argon", "aed530ac5b8be700f16e5e23758304ba42689a71708389d31e7293fc09bff577");
    }

    fn writeCompleteCandidateArchive(self: *TransactionFixture) !void {
        try self.writeCompleteCandidateArchiveVersion("2.0.0");
    }

    fn writeCompleteCandidateArchiveVersion(self: *TransactionFixture, version: []const u8) !void {
        const manifest_text = try std.fmt.allocPrint(
            std.testing.allocator,
            "format = 1\nversion = \"{s}\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
                "[[file]]\npath = \".bin/argon\"\nsize = 9\nmode = 493\nsha256 = \"aed530ac5b8be700f16e5e23758304ba42689a71708389d31e7293fc09bff577\"\n\n" ++
                "[[file]]\npath = \".system/theme\"\nsize = 10\nmode = 420\nsha256 = \"a1b3eaf4ef9fe6e782762265a92e05ccf72b16a5c6553ba57bef4e3cbdaa624f\"\n\n" ++
                "[[file]]\npath = \".systems/game\"\nsize = 11\nmode = 420\nsha256 = \"e3438e8b081d4df8b545d972db7e5fb51fa6828ad9660881b30b487eb185fb33\"\n\n" ++
                "[[file]]\npath = \".tmp_update/updater\"\nsize = 11\nmode = 493\nsha256 = \"d33d60e46ae53d271cd00ed34d317fed3be2688c6495c0a974e051d97fcee3fb\"\n\n" ++
                "[[file]]\npath = \".tmp_update/argon-update\"\nsize = 10\nmode = 493\nsha256 = \"8e3f6064a633980de89186dd15860e57427fc80c7c6c5438b802f5e72c24afc3\"\n",
            .{version},
        );
        defer std.testing.allocator.free(manifest_text);
        const records = [_]ArchiveRecord{
            .{ .path = ".bin/argon", .data = "new-argon", .mode = 0o100755 },
            .{ .path = ".system/theme", .data = "new-system", .mode = 0o100644 },
            .{ .path = ".systems/game", .data = "new-systems", .mode = 0o100644 },
            .{ .path = ".tmp_update/updater", .data = "new-updater", .mode = 0o100755 },
            .{ .path = ".tmp_update/argon-update", .data = "new-helper", .mode = 0o100755 },
        };
        try self.writeArchiveRecords("argon.zip", manifest_text, &records);
    }

    fn writeSeedCandidateArchive(self: *TransactionFixture) !void {
        const manifest_text =
            "format = 1\nversion = \"2.0.0\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
            "[[file]]\npath = \".bin/argon\"\nsize = 9\nmode = 493\nsha256 = \"aed530ac5b8be700f16e5e23758304ba42689a71708389d31e7293fc09bff577\"\n\n" ++
            "[[file]]\npath = \".tmp_update/updater\"\nsize = 11\nmode = 493\nsha256 = \"d33d60e46ae53d271cd00ed34d317fed3be2688c6495c0a974e051d97fcee3fb\"\n\n" ++
            "[[file]]\npath = \".tmp_update/argon-update\"\nsize = 10\nmode = 493\nsha256 = \"8e3f6064a633980de89186dd15860e57427fc80c7c6c5438b802f5e72c24afc3\"\n";
        const records = [_]ArchiveRecord{
            .{ .path = ".bin/argon", .data = "new-argon", .mode = 0o100755 },
            .{ .path = ".tmp_update/updater", .data = "new-updater", .mode = 0o100755 },
            .{ .path = ".tmp_update/argon-update", .data = "new-helper", .mode = 0o100755 },
        };
        try self.writeArchiveRecords("argon.zip", manifest_text, &records);
    }

    fn writeMaliciousArchive(self: *TransactionFixture) !void {
        try self.writeArchive("argon.zip", "payload/.system/../Roms/Game.gb", "attack", "");
    }

    fn writeArchive(self: *TransactionFixture, name: []const u8, payload_name: []const u8, payload: []const u8, digest: []const u8) !void {
        const manifest_text = try std.fmt.allocPrint(
            std.testing.allocator,
            "format = 1\nversion = \"2.0.0\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n[[file]]\npath = \".bin/argon\"\nsize = 9\nmode = 493\nsha256 = \"{s}\"\n",
            .{digest},
        );
        defer std.testing.allocator.free(manifest_text);
        const records = [_]ArchiveRecord{.{ .path = payload_name["payload/".len..], .data = payload, .mode = 0o100755 }};
        try self.writeArchiveRecords(name, manifest_text, &records);
    }

    fn writeArchiveRecords(self: *TransactionFixture, name: []const u8, manifest_text: []const u8, records: []const ArchiveRecord) !void {
        var archive: std.ArrayList(u8) = .empty;
        defer archive.deinit(std.testing.allocator);
        var central: std.ArrayList(u8) = .empty;
        defer central.deinit(std.testing.allocator);
        try appendStored(&archive, &central, "manifest.toml", manifest_text, 0o100644);
        for (records) |record| {
            const archive_name = try std.fmt.allocPrint(std.testing.allocator, "payload/{s}", .{record.path});
            defer std.testing.allocator.free(archive_name);
            try appendStored(&archive, &central, archive_name, record.data, record.mode);
        }
        const central_offset = archive.items.len;
        try archive.appendSlice(std.testing.allocator, central.items);
        var end: [22]u8 = @splat(0);
        @memcpy(end[0..4], "PK\x05\x06");
        std.mem.writeInt(u16, end[8..10], @intCast(records.len + 1), .little);
        std.mem.writeInt(u16, end[10..12], @intCast(records.len + 1), .little);
        std.mem.writeInt(u32, end[12..16], @intCast(central.items.len), .little);
        std.mem.writeInt(u32, end[16..20], @intCast(central_offset), .little);
        try archive.appendSlice(std.testing.allocator, &end);
        try std.Io.Dir.writeFile(self.tmp.dir, std.testing.io, .{ .sub_path = name, .data = archive.items });
    }

    fn writeBootOk(self: *TransactionFixture) !void {
        try self.writeRelative(".updates/boot-ok", "2.0.0\n");
    }

    fn writeRelative(self: *TransactionFixture, relative: []const u8, data: []const u8) !void {
        if (std.mem.lastIndexOfScalar(u8, relative, '/')) |index| {
            try std.Io.Dir.createDirPath(self.tmp.dir, std.testing.io, relative[0..index]);
        }
        try std.Io.Dir.writeFile(self.tmp.dir, std.testing.io, .{ .sub_path = relative, .data = data });
    }

    fn removeRelative(self: *TransactionFixture, relative: []const u8) !void {
        self.tmp.dir.deleteTree(std.testing.io, relative) catch {};
    }

    fn expectReleaseFile(self: *TransactionFixture, relative: []const u8, expected: []const u8) !void {
        const actual = try self.tmp.dir.readFileAlloc(std.testing.io, relative, std.testing.allocator, std.Io.Limit.limited(1024));
        defer std.testing.allocator.free(actual);
        try std.testing.expectEqualStrings(expected, actual);
    }

    fn expectMissing(self: *TransactionFixture, relative: []const u8) !void {
        try std.testing.expectError(error.FileNotFound, self.tmp.dir.openFile(std.testing.io, relative, .{}));
    }

    fn expectAbsent(self: *TransactionFixture, relative: []const u8) !void {
        try std.testing.expectError(error.FileNotFound, self.tmp.dir.statFile(std.testing.io, relative, .{ .follow_symlinks = false }));
    }

    fn expectPresent(self: *TransactionFixture, relative: []const u8) !void {
        _ = try self.tmp.dir.statFile(std.testing.io, relative, .{ .follow_symlinks = false });
    }

    fn expectArchivePresent(self: *TransactionFixture) !void {
        var archive = try self.tmp.dir.openFile(std.testing.io, "argon.zip", .{});
        archive.close(std.testing.io);
    }

    fn expectRejectedArchive(self: *TransactionFixture) !void {
        var archive = try self.tmp.dir.openFile(std.testing.io, ".updates/rejected/argon.zip", .{});
        archive.close(std.testing.io);
    }

    fn expectNoRollback(self: *TransactionFixture) !void {
        try self.expectMissing(".updates/rollback/.bin/argon");
    }

    fn expectConsistentInstalledRelease(self: *TransactionFixture) !void {
        try self.expectReleaseFile(".bin/argon", "old-argon");
        try self.expectMissing(".updates/staging/.bin/argon");
        try self.expectMissing(".updates/rollback/.bin/argon");
    }

    fn expectUserDataUnchanged(self: *TransactionFixture) !void {
        try self.expectReleaseFile("Roms/Game.gb", "user-rom");
        try self.expectReleaseFile("Saves/Game.sav", "user-save");
        try self.expectReleaseFile(".data/settings", "user-data");
        try self.expectReleaseFile(".logs/update.log", "user-log");
    }

    fn expectTwoUniqueRejectedArchivesAfterSecondRun(self: *TransactionFixture) !void {
        var rejected = try self.tmp.dir.openDir(std.testing.io, ".updates/rejected", .{ .iterate = true });
        defer rejected.close(std.testing.io);
        var count: usize = 0;
        var iterator = rejected.iterate();
        while (try iterator.next(std.testing.io)) |entry| {
            if (entry.kind == .file) count += 1;
        }
        try std.testing.expectEqual(@as(usize, 1), count);
        try self.writeRelative("argon.zip", "still-not-a-zip");
        try std.testing.expectEqual(.rejected, try self.run());
        rejected.close(std.testing.io);
        rejected = try self.tmp.dir.openDir(std.testing.io, ".updates/rejected", .{ .iterate = true });
        var second_count: usize = 0;
        var second_iterator = rejected.iterate();
        while (try second_iterator.next(std.testing.io)) |entry| {
            if (entry.kind == .file) second_count += 1;
        }
        try std.testing.expectEqual(@as(usize, 2), second_count);
    }

    fn deinit(self: *TransactionFixture) void {
        std.testing.allocator.free(self.root);
        self.tmp.cleanup();
    }
};

const Phase = enum {
    activating,
    activated_pending,
    committing,
};

const InterruptedRestoreIo = struct {
    base: std.Io,
    vtable: std.Io.VTable,
    seed_path: []const u8,

    fn init(base: std.Io, seed_path: []const u8) InterruptedRestoreIo {
        var result = InterruptedRestoreIo{
            .base = base,
            .vtable = base.vtable.*,
            .seed_path = seed_path,
        };
        result.vtable.dirRename = dirRename;
        return result;
    }

    fn io(self: *InterruptedRestoreIo) std.Io {
        return .{ .userdata = self, .vtable = &self.vtable };
    }

    fn dirRename(
        userdata: ?*anyopaque,
        old_dir: std.Io.Dir,
        old_sub_path: []const u8,
        new_dir: std.Io.Dir,
        new_sub_path: []const u8,
    ) std.Io.Dir.RenameError!void {
        const self: *InterruptedRestoreIo = @ptrCast(@alignCast(userdata.?));
        const rollback_prefix = ".updates/rollback/";
        if (std.mem.startsWith(u8, old_sub_path, rollback_prefix) and
            std.mem.eql(u8, old_sub_path[rollback_prefix.len..], self.seed_path) and
            std.mem.eql(u8, new_sub_path, self.seed_path))
        {
            return error.AccessDenied;
        }
        return self.base.vtable.dirRename(self.base.userdata, old_dir, old_sub_path, new_dir, new_sub_path);
    }
};

const StatlessIo = struct {
    base: std.Io,
    vtable: std.Io.VTable,

    fn init(base: std.Io) StatlessIo {
        var result = StatlessIo{
            .base = base,
            .vtable = base.vtable.*,
        };
        result.vtable.dirStatFile = dirStatFile;
        result.vtable.fileStat = fileStat;
        result.vtable.fileLength = fileLength;
        result.vtable.dirCreateDirPath = dirCreateDirPath;
        result.vtable.fileSync = fileSync;
        return result;
    }

    fn io(self: *StatlessIo) std.Io {
        return .{ .userdata = self, .vtable = &self.vtable };
    }

    fn dirStatFile(
        _: ?*anyopaque,
        _: std.Io.Dir,
        _: []const u8,
        _: std.Io.Dir.StatFileOptions,
    ) std.Io.Dir.StatFileError!std.Io.File.Stat {
        return error.Unexpected;
    }

    fn fileStat(_: ?*anyopaque, _: std.Io.File) std.Io.File.StatError!std.Io.File.Stat {
        return error.Unexpected;
    }

    fn fileLength(_: ?*anyopaque, _: std.Io.File) std.Io.File.LengthError!u64 {
        return error.Unexpected;
    }

    fn fileSync(_: ?*anyopaque, _: std.Io.File) std.Io.File.SyncError!void {
        return error.Unexpected;
    }

    fn dirCreateDirPath(
        _: ?*anyopaque,
        _: std.Io.Dir,
        _: []const u8,
        _: std.Io.Dir.Permissions,
    ) std.Io.Dir.CreateDirPathError!std.Io.Dir.CreatePathStatus {
        return error.Unexpected;
    }
};

const OpenDirTrackingIo = struct {
    base: std.Io,
    vtable: std.Io.VTable,
    open_count: usize = 0,
    non_iterating_open_count: usize = 0,

    fn init(base: std.Io) OpenDirTrackingIo {
        var result = OpenDirTrackingIo{
            .base = base,
            .vtable = base.vtable.*,
        };
        result.vtable.dirOpenDir = dirOpenDir;
        return result;
    }

    fn io(self: *OpenDirTrackingIo) std.Io {
        return .{ .userdata = self, .vtable = &self.vtable };
    }

    fn dirOpenDir(
        userdata: ?*anyopaque,
        dir: std.Io.Dir,
        sub_path: []const u8,
        options: std.Io.Dir.OpenOptions,
    ) std.Io.Dir.OpenError!std.Io.Dir {
        const self: *OpenDirTrackingIo = @ptrCast(@alignCast(userdata.?));
        self.open_count += 1;
        if (!options.iterate) self.non_iterating_open_count += 1;
        return self.base.vtable.dirOpenDir(self.base.userdata, dir, sub_path, options);
    }
};

const Journal = struct {
    phase: Phase,
    version: Version,
    completed: usize,
    current: bool,
    created: usize,
};

fn parseJournal(bytes: []const u8) !Journal {
    var phase: ?Phase = null;
    var version: ?Version = null;
    var completed: ?usize = null;
    var has_current = false;
    var current = false;
    var created: ?usize = null;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const separator = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidJournal;
        const key = line[0..separator];
        const value = line[separator + 1 ..];
        if (std.mem.eql(u8, key, "phase")) {
            if (phase != null) return error.InvalidJournal;
            phase = if (std.mem.eql(u8, value, "activating")) .activating else if (std.mem.eql(u8, value, "activated_pending")) .activated_pending else if (std.mem.eql(u8, value, "committing")) .committing else return error.InvalidJournal;
        } else if (std.mem.eql(u8, key, "version")) {
            if (version != null) return error.InvalidJournal;
            version = Version.parse(value) catch return error.InvalidJournal;
        } else if (std.mem.eql(u8, key, "completed")) {
            if (completed != null) return error.InvalidJournal;
            completed = std.fmt.parseInt(usize, value, 10) catch return error.InvalidJournal;
        } else if (std.mem.eql(u8, key, "current")) {
            if (has_current) return error.InvalidJournal;
            if (value.len != 1 or (value[0] != '0' and value[0] != '1')) return error.InvalidJournal;
            has_current = true;
            current = value[0] == '1';
        } else if (std.mem.eql(u8, key, "created")) {
            if (created != null) return error.InvalidJournal;
            created = std.fmt.parseInt(usize, value, 10) catch return error.InvalidJournal;
        } else {
            return error.InvalidJournal;
        }
    }
    const release_path_mask = (@as(usize, 1) << @intCast(paths.release_paths.len)) - 1;
    if (phase == null or version == null or completed == null or !has_current or created == null or
        completed.? > paths.release_paths.len or created.? & ~release_path_mask != 0)
    {
        return error.InvalidJournal;
    }
    if (phase.? == .activated_pending and (completed.? != paths.release_paths.len or current)) return error.InvalidJournal;
    if (phase.? == .committing and (completed.? != paths.release_paths.len or current)) return error.InvalidJournal;
    if (phase.? == .activating and current and completed.? == paths.release_paths.len) return error.InvalidJournal;
    return .{ .phase = phase.?, .version = version.?, .completed = completed.?, .current = current, .created = created.? };
}

fn prefixedPath(allocator: std.mem.Allocator, prefix: []const u8, path: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ prefix, path });
}

fn expectedKind(path: []const u8) std.Io.File.Kind {
    if (std.mem.eql(u8, path, ".system") or std.mem.eql(u8, path, ".systems")) return .directory;
    return .file;
}

fn isAllowedRecoveryEntry(path: []const u8, kind: std.Io.File.Kind) bool {
    if (!isNormalizedRecoveryPath(path) or (kind != .file and kind != .directory)) return false;
    for (paths.release_paths) |release_path| {
        if (std.mem.eql(u8, path, release_path)) return kind == expectedKind(release_path);
        if (isDescendant(path, release_path)) return expectedKind(release_path) == .directory;
        if (isDescendant(release_path, path)) return kind == .directory;
    }
    return false;
}

fn isNormalizedRecoveryPath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| {
        if (component.len == 0 or std.mem.eql(u8, component, ".") or std.mem.eql(u8, component, "..")) return false;
    }
    return true;
}

fn isDescendant(path: []const u8, parent: []const u8) bool {
    return path.len > parent.len and
        std.mem.startsWith(u8, path, parent) and
        path[parent.len] == '/';
}

fn findPayloadEntry(archive: *const zip.Archive, path: []const u8) ?zip.Entry {
    for (archive.entries) |entry| {
        if (std.mem.startsWith(u8, entry.name, "payload/") and std.mem.eql(u8, entry.name["payload/".len..], path)) return entry;
    }
    return null;
}

fn appendStored(archive: *std.ArrayList(u8), central: *std.ArrayList(u8), name: []const u8, data: []const u8, mode: u32) !void {
    const offset: u32 = @intCast(archive.items.len);
    var crc = std.hash.Crc32.init();
    crc.update(data);
    var local: [30]u8 = @splat(0);
    @memcpy(local[0..4], "PK\x03\x04");
    std.mem.writeInt(u16, local[4..6], 20, .little);
    std.mem.writeInt(u16, local[8..10], 0, .little);
    std.mem.writeInt(u32, local[14..18], crc.final(), .little);
    std.mem.writeInt(u32, local[18..22], @intCast(data.len), .little);
    std.mem.writeInt(u32, local[22..26], @intCast(data.len), .little);
    std.mem.writeInt(u16, local[26..28], @intCast(name.len), .little);
    try archive.appendSlice(std.testing.allocator, &local);
    try archive.appendSlice(std.testing.allocator, name);
    try archive.appendSlice(std.testing.allocator, data);

    var header: [46]u8 = @splat(0);
    @memcpy(header[0..4], "PK\x01\x02");
    std.mem.writeInt(u16, header[4..6], 20, .little);
    std.mem.writeInt(u16, header[6..8], 20, .little);
    std.mem.writeInt(u32, header[16..20], crc.final(), .little);
    std.mem.writeInt(u32, header[20..24], @intCast(data.len), .little);
    std.mem.writeInt(u32, header[24..28], @intCast(data.len), .little);
    std.mem.writeInt(u16, header[28..30], @intCast(name.len), .little);
    std.mem.writeInt(u32, header[38..42], mode << 16, .little);
    std.mem.writeInt(u32, header[42..46], offset, .little);
    try central.appendSlice(std.testing.allocator, &header);
    try central.appendSlice(std.testing.allocator, name);
}
