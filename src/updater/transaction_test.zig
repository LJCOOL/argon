//! Exercises transaction behavior and regression cases.

const subject = @import("transaction.zig");
const Engine = subject.Engine;
const ProgressEvent = subject.ProgressEvent;
const ProgressSink = subject.ProgressSink;
const RunResult = subject.RunResult;
const containingPath = subject.TestAccess.containingPath;
const directorySyncError = subject.TestAccess.directorySyncError;
const paths = subject.TestAccess.paths;
const stageFailureKind = subject.TestAccess.stageFailureKind;
const std = @import("std");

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
        try subject.TestAccess.syncContainingDir(&engine, root, case.entry);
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
