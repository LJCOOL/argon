//! Exercises complete host update installation across packaging and boot acknowledgement.

const std = @import("std");
const paths = @import("paths.zig");
const transaction = @import("transaction.zig");
const update = @import("update");

const ReleaseFile = struct {
    path: []const u8,
    data: []const u8,
    mode: u32,
};

const UserFile = struct {
    path: []const u8,
    data: []const u8,
};

const release_files = [_]ReleaseFile{
    .{ .path = ".bin/argon", .data = "argon-release", .mode = 0o755 },
    .{ .path = ".system/themes.toml", .data = "[theme]\nname = \"Argon\"\n", .mode = 0o644 },
    .{ .path = ".systems/GB.system/system.toml", .data = "name = \"Game Boy\"\n", .mode = 0o644 },
    .{ .path = ".tmp_update/updater", .data = "bootstrap-seed", .mode = 0o755 },
    .{ .path = ".tmp_update/argon-update", .data = "helper-seed", .mode = 0o755 },
};

const user_files = [_]UserFile{
    .{ .path = "Roms/Game.gb", .data = "rom-bytes-unchanged" },
    .{ .path = "Saves/Game.sav", .data = "save-bytes-unchanged" },
    .{ .path = ".data/settings.toml", .data = "settings-bytes-unchanged" },
    .{ .path = ".logs/argon.log", .data = "log-bytes-unchanged" },
};

const HelperRun = struct {
    result: transaction.RunResult,
    exit_code: u8,
};

const IntegrationFixture = struct {
    tmp: std.testing.TmpDir,
    root: []u8,
    card: []u8,

    fn create() !IntegrationFixture {
        var tmp = std.testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();

        var root_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const root_path = try tmp.dir.realPath(std.testing.io, &root_buffer);
        const root = try std.testing.allocator.dupe(u8, root_buffer[0..root_path]);
        errdefer std.testing.allocator.free(root);

        const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
        errdefer std.testing.allocator.free(card);

        try tmp.dir.createDirPath(std.testing.io, "dist");
        try tmp.dir.createDirPath(std.testing.io, "card");
        var fixture = IntegrationFixture{ .tmp = tmp, .root = root, .card = card };
        errdefer fixture.deinit();

        for (release_files) |file| {
            try fixture.writeRelative("dist", file.path, file.data, file.mode);
        }
        try fixture.writeRelative(".", "package-helper", "helper-seed", 0o755);
        for (user_files) |file| {
            try fixture.writeRelative("card", file.path, file.data, 0o644);
        }
        return fixture;
    }

    fn buildPackage(self: *IntegrationFixture, version: []const u8) !void {
        const generator = std.mem.span(std.c.getenv("ARGON_PACKAGE_GENERATOR") orelse return error.MissingPackageGenerator);
        const dist = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist", .{self.root});
        defer std.testing.allocator.free(dist);
        const archive = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist/argon.zip", .{self.root});
        defer std.testing.allocator.free(archive);
        const package_helper = try std.fmt.allocPrint(std.testing.allocator, "{s}/package-helper", .{self.root});
        defer std.testing.allocator.free(package_helper);
        const result = try std.process.run(std.testing.allocator, std.testing.io, .{
            .argv = &.{ generator, dist, archive, version, package_helper },
        });
        defer std.testing.allocator.free(result.stdout);
        defer std.testing.allocator.free(result.stderr);
        switch (result.term) {
            .exited => |code| try std.testing.expectEqual(@as(u8, 0), code),
            else => return error.PackageGeneratorFailed,
        }
    }

    fn copyArchiveAndSeedFiles(self: *IntegrationFixture) !void {
        try self.copyRelative("dist/argon.zip", "card/argon.zip");
        try self.copyRelative("dist/.tmp_update/updater", "card/.tmp_update/updater");
        try self.copyRelative("dist/.tmp_update/argon-update", "card/.tmp_update/argon-update");
    }

    fn runHelper(self: *IntegrationFixture) !HelperRun {
        var engine = transaction.Engine{
            .allocator = std.testing.allocator,
            .io = std.testing.io,
            .layout = paths.Layout.init(self.card),
            .target = "flip",
            .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
        };
        const result = try engine.run();
        const exit_code: u8 = switch (result) {
            .activated_pending => 2,
            .committed, .rolled_back, .rejected, .no_update => 0,
        };
        if (exit_code == 2) try self.expectArchivePresent();
        return .{ .result = result, .exit_code = exit_code };
    }

    fn writeBootOk(self: *IntegrationFixture) !void {
        const marker = try std.fmt.allocPrint(std.testing.allocator, "{s}/.updates/boot-ok", .{self.card});
        defer std.testing.allocator.free(marker);
        try std.testing.expect(update.acknowledgeBootAt(std.testing.io, marker));
    }

    fn expectReleaseInstalled(self: *IntegrationFixture) !void {
        for (release_files) |file| {
            try self.expectRelative("card", file.path, file.data);
        }
    }

    fn expectUserDataUnchanged(self: *IntegrationFixture) !void {
        for (user_files) |file| {
            try self.expectRelative("card", file.path, file.data);
        }
    }

    fn expectArchiveRemoved(self: *IntegrationFixture) !void {
        try self.expectMissing("card/argon.zip");
    }

    fn expectArchivePresent(self: *IntegrationFixture) !void {
        var archive = try self.tmp.dir.openFile(std.testing.io, "card/argon.zip", .{});
        archive.close(std.testing.io);
    }

    fn expectRelative(self: *IntegrationFixture, base: []const u8, path: []const u8, expected: []const u8) !void {
        const relative = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ base, path });
        defer std.testing.allocator.free(relative);
        const actual = try self.tmp.dir.readFileAlloc(
            std.testing.io,
            relative,
            std.testing.allocator,
            std.Io.Limit.limited(4096),
        );
        defer std.testing.allocator.free(actual);
        try std.testing.expectEqualSlices(u8, expected, actual);
    }

    fn expectMissing(self: *IntegrationFixture, relative: []const u8) !void {
        try std.testing.expectError(error.FileNotFound, self.tmp.dir.openFile(std.testing.io, relative, .{}));
    }

    fn writeRelative(self: *IntegrationFixture, base: []const u8, path: []const u8, data: []const u8, mode: u32) !void {
        const relative = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ base, path });
        defer std.testing.allocator.free(relative);
        if (std.fs.path.dirname(relative)) |parent| {
            try self.tmp.dir.createDirPath(std.testing.io, parent);
        }
        const permissions = std.Io.File.Permissions.fromMode(@intCast(mode));
        var file = try self.tmp.dir.createFile(std.testing.io, relative, .{ .permissions = permissions });
        defer file.close(std.testing.io);
        try file.setPermissions(std.testing.io, permissions);
        try file.writeStreamingAll(std.testing.io, data);
    }

    fn copyRelative(self: *IntegrationFixture, source_path: []const u8, destination_path: []const u8) !void {
        const source = try self.tmp.dir.openFile(std.testing.io, source_path, .{});
        defer source.close(std.testing.io);
        const stat = try source.stat(std.testing.io);
        if (stat.kind != .file) return error.InvalidSource;
        if (std.fs.path.dirname(destination_path)) |parent| {
            try self.tmp.dir.createDirPath(std.testing.io, parent);
        }
        var destination = try self.tmp.dir.createFile(std.testing.io, destination_path, .{ .permissions = stat.permissions });
        defer destination.close(std.testing.io);
        try destination.setPermissions(std.testing.io, stat.permissions);
        var input_buffer: [4096]u8 = undefined;
        var input = source.reader(std.testing.io, &input_buffer);
        var output_buffer: [4096]u8 = undefined;
        var output = destination.writer(std.testing.io, &output_buffer);
        _ = try input.interface.streamRemaining(&output.interface);
        try output.interface.flush();
    }

    fn deinit(self: *IntegrationFixture) void {
        std.testing.allocator.free(self.card);
        std.testing.allocator.free(self.root);
        self.tmp.cleanup();
    }
};

test "end-to-end package install commit preserves user data" {
    var fixture = try IntegrationFixture.create();
    defer fixture.deinit();
    try fixture.buildPackage("1.2.3");
    try fixture.copyArchiveAndSeedFiles();
    const first_run = try fixture.runHelper();
    try std.testing.expectEqual(@as(u8, 2), first_run.exit_code);
    try fixture.writeBootOk();
    const second_run = try fixture.runHelper();
    try std.testing.expectEqual(@as(u8, 0), second_run.exit_code);
    try std.testing.expectEqual(transaction.RunResult.committed, second_run.result);
    try fixture.expectReleaseInstalled();
    try fixture.expectUserDataUnchanged();
    try fixture.expectArchiveRemoved();
}
