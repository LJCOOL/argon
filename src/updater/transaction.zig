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
            self.removeTreeIfExists(root, ".updates/staging") catch {}; // best-effort: stale staging cleanup must not fail the update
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
            if (!renamed) root.deleteFile(self.io, temporary) catch {}; // best-effort: a leftover temporary file is harmless after the rename fallback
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
        self.log_file.?.writeStreamingAll(self.io, message) catch {}; // best-effort: a failed log write must not abort the update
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

const Phase = enum {
    activating,
    activated_pending,
    committing,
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Synchronizes the containing directory through the original engine.
    pub const syncContainingDir = Engine.syncContainingDir;
    /// Provides the original declaration for regression tests.
    pub const containingPath = ModuleTestOwner.containingPath;
    /// Provides the original declaration for regression tests.
    pub const directorySyncError = ModuleTestOwner.directorySyncError;
    /// Provides the original declaration for regression tests.
    pub const paths = ModuleTestOwner.paths;
    /// Provides the original declaration for regression tests.
    pub const stageFailureKind = ModuleTestOwner.stageFailureKind;
} else struct {};
