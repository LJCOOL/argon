//! Exercises make update package behavior and regression cases.

const subject = @import("make_update_package.zig");
const makePackage = subject.makePackage;
const manifest = subject.TestAccess.manifest;
const std = @import("std");
const zip_writer = subject.TestAccess.zip_writer;

const NativeArchive = std.meta.Child(@typeInfo(@TypeOf(manifest.validateArchive)).@"fn".params[2].type.?);

const arm_elf = blk: {
    var bytes: [52]u8 = @splat(0);
    @memcpy(bytes[0..4], "\x7fELF");
    bytes[4] = 1;
    bytes[5] = 1;
    bytes[6] = 1;
    std.mem.writeInt(u16, bytes[16..18], 3, .little);
    std.mem.writeInt(u16, bytes[18..20], 40, .little);
    std.mem.writeInt(u32, bytes[20..24], 1, .little);
    std.mem.writeInt(u32, bytes[36..40], 0x05000400, .little);
    std.mem.writeInt(u16, bytes[40..42], 52, .little);
    break :blk bytes;
};

const PackageFixture = struct {
    tmp: std.testing.TmpDir,
    archive_index: usize = 0,

    fn releaseTree() !PackageFixture {
        var fixture = PackageFixture{ .tmp = std.testing.tmpDir(.{ .iterate = true }) };
        errdefer fixture.deinit();
        try fixture.write("profiles/armv7-neon-gnueabihf-glibc217/argon", &arm_elf, 0o755);
        try fixture.write("common/system/themes.toml", "themes", 0o644);
        try fixture.write("common/systems/GB.system/system.toml", "core = \"core\"\n", 0o644);
        try fixture.write("profiles/armv7-neon-gnueabihf-glibc217/cores/core_libretro.so", &arm_elf, 0o755);
        try fixture.write("devices.toml", "[flip]\nprofile = \"armv7-neon-gnueabihf-glibc217\"\n", 0o644);
        try fixture.write("profiles/armv7-neon-gnueabihf-glibc217/argon-update", &arm_elf, 0o755);
        try fixture.write(".tmp_update/updater", "bootstrap", 0o755);
        try fixture.write(".tmp_update/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", &arm_elf, 0o755);
        return fixture;
    }

    fn releaseTreeWithUserData() !PackageFixture {
        var fixture = try PackageFixture.releaseTree();
        errdefer fixture.deinit();
        try fixture.write("Roms/Game.gb", "rom", 0o644);
        try fixture.write("Saves/Game.sav", "save", 0o644);
        try fixture.write(".data/settings.toml", "settings", 0o644);
        try fixture.write(".logs/argon.log", "log", 0o644);
        return fixture;
    }

    fn write(self: *PackageFixture, path: []const u8, data: []const u8, mode: u32) !void {
        if (std.mem.lastIndexOfScalar(u8, path, '/')) |separator| {
            try self.tmp.dir.createDirPath(std.testing.io, path[0..separator]);
        }
        const file = try self.tmp.dir.createFile(std.testing.io, path, .{ .permissions = .fromMode(@intCast(mode)) });
        defer file.close(std.testing.io);
        try file.setPermissions(std.testing.io, .fromMode(@intCast(mode)));
        try file.writeStreamingAll(std.testing.io, data);
    }

    fn writeSized(self: *PackageFixture, path: []const u8, size: usize, mode: u32) !void {
        if (std.mem.lastIndexOfScalar(u8, path, '/')) |separator| {
            try self.tmp.dir.createDirPath(std.testing.io, path[0..separator]);
        }
        const file = try self.tmp.dir.createFile(std.testing.io, path, .{ .permissions = .fromMode(@intCast(mode)) });
        defer file.close(std.testing.io);
        try file.setPermissions(std.testing.io, .fromMode(@intCast(mode)));
        var buffer: [4096]u8 = undefined;
        @memset(&buffer, 'a');
        var remaining = size;
        while (remaining != 0) {
            const count = @min(remaining, buffer.len);
            try file.writeStreamingAll(std.testing.io, buffer[0..count]);
            remaining -= count;
        }
    }

    fn makeArchive(self: *PackageFixture, version: []const u8) !NativeArchive {
        var name_buffer: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "argon-{d}.zip", .{self.archive_index});
        self.archive_index += 1;
        const output = try self.tmp.dir.createFile(std.testing.io, name, .{});
        try makePackage(std.testing.allocator, std.testing.io, self.tmp.dir, output, version);
        output.close(std.testing.io);
        const input = try self.tmp.dir.openFile(std.testing.io, name, .{});
        return NativeArchive.open(std.testing.allocator, std.testing.io, input);
    }

    fn makeDeflatedArchive(self: *PackageFixture) !NativeArchive {
        const output = try self.tmp.dir.createFile(std.testing.io, "deflated.zip", .{});
        defer output.close(std.testing.io);
        var writer = try zip_writer.Writer.init(std.testing.allocator, std.testing.io, output);
        defer writer.deinit();
        const source = try self.tmp.dir.openFile(std.testing.io, "profiles/armv7-neon-gnueabihf-glibc217/argon", .{});
        defer source.close(std.testing.io);
        try writer.addFile("payload/profiles/armv7-neon-gnueabihf-glibc217/argon", source, .{
            .size = arm_elf.len,
            .crc32 = std.hash.Crc32.hash(&arm_elf),
            .mode = 0o755,
            .compression = .deflate,
        });
        try writer.finish();
        const input = try self.tmp.dir.openFile(std.testing.io, "deflated.zip", .{});
        return NativeArchive.open(std.testing.allocator, std.testing.io, input);
    }

    fn releasePaths(_: *const PackageFixture) []const []const u8 {
        return &.{
            ".tmp_update/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update",
            ".tmp_update/updater",
            "common/system/themes.toml",
            "common/systems/GB.system/system.toml",
            "devices.toml",
            "profiles/armv7-neon-gnueabihf-glibc217/argon",
            "profiles/armv7-neon-gnueabihf-glibc217/argon-update",
            "profiles/armv7-neon-gnueabihf-glibc217/cores/core_libretro.so",
        };
    }

    fn expectManifestPaths(self: *const PackageFixture, archive: NativeArchive, expected: []const []const u8) !void {
        const entry = archive.find("manifest.toml") orelse return error.TestUnexpectedResult;
        var bytes: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer bytes.deinit();
        try archive.copyEntry(std.testing.io, entry, &bytes.writer);
        var parsed = try manifest.parseManifest(std.testing.allocator, bytes.written());
        defer parsed.deinit(std.testing.allocator);
        _ = self;
        try std.testing.expectEqual(expected.len, parsed.files.len);
        for (expected, parsed.files) |path, record| try std.testing.expectEqualStrings(path, record.path);
    }

    fn expectManifestPath(_: *const PackageFixture, archive: NativeArchive, expected: []const u8) !void {
        const entry = archive.find("manifest.toml") orelse return error.TestUnexpectedResult;
        var bytes: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer bytes.deinit();
        try archive.copyEntry(std.testing.io, entry, &bytes.writer);
        var parsed = try manifest.parseManifest(std.testing.allocator, bytes.written());
        defer parsed.deinit(std.testing.allocator);
        for (parsed.files) |record| {
            if (std.mem.eql(u8, expected, record.path)) return;
        }
        return error.TestUnexpectedResult;
    }

    fn expectNoEntry(_: *const PackageFixture, archive: NativeArchive, name: []const u8) !void {
        try std.testing.expect(archive.find(name) == null);
    }

    fn expectByteIdentical(self: *const PackageFixture, first: NativeArchive, second: NativeArchive) !void {
        _ = self;
        const first_bytes = try readArchive(first);
        defer std.testing.allocator.free(first_bytes);
        const second_bytes = try readArchive(second);
        defer std.testing.allocator.free(second_bytes);
        try std.testing.expectEqualSlices(u8, first_bytes, second_bytes);
    }

    fn expectReadableByUpdateReader(_: *const PackageFixture, archive: NativeArchive) !void {
        var parsed = try manifest.validateArchive(
            std.testing.allocator,
            std.testing.io,
            &archive,
            "flip",
            .{ .major = 1, .minor = 0, .patch = 0 },
            null,
        );
        parsed.deinit(std.testing.allocator);
    }

    fn expectMode(_: *const PackageFixture, archive: NativeArchive, name: []const u8, mode: u32) !void {
        const entry = archive.find(name) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(mode, entry.mode);
    }

    fn deinit(self: *PackageFixture) void {
        self.tmp.cleanup();
    }
};

fn readArchive(archive: NativeArchive) ![]u8 {
    const stat = try archive.file.stat(std.testing.io);
    const bytes = try std.testing.allocator.alloc(u8, @intCast(stat.size));
    errdefer std.testing.allocator.free(bytes);
    const count = try archive.file.readPositionalAll(std.testing.io, bytes, 0);
    if (count != bytes.len) return error.EndOfStream;
    return bytes;
}

test "package manifest lists every release-owned payload file" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectManifestPaths(archive, fixture.releasePaths());
    const entry = archive.find("manifest.toml") orelse return error.TestUnexpectedResult;
    var bytes: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer bytes.deinit();
    try archive.copyEntry(std.testing.io, entry, &bytes.writer);
    try std.testing.expect(std.mem.indexOf(u8, bytes.written(), "format = 2\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes.written(), "profiles = [\"armv7-neon-gnueabihf-glibc217\"]\n") != null);
}

test "package rejects a missing Flip launcher" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.tmp.dir.deleteFile(std.testing.io, "profiles/armv7-neon-gnueabihf-glibc217/argon");
    try std.testing.expectError(error.MissingProfile, fixture.makeArchive("1.2.3"));
}

test "package rejects a missing device registry" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.tmp.dir.deleteFile(std.testing.io, "devices.toml");
    try std.testing.expectError(error.MissingProfile, fixture.makeArchive("1.2.3"));
}

test "package rejects a registry that selects an absent profile" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.write("devices.toml", "[flip]\nprofile = \"other-profile\"\n", 0o644);
    try std.testing.expectError(error.InvalidDeviceRegistry, fixture.makeArchive("1.2.3"));
}

test "package rejects a launcher built for another ELF machine" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    var wrong = arm_elf;
    std.mem.writeInt(u16, wrong[18..20], 62, .little);
    try fixture.write("profiles/armv7-neon-gnueabihf-glibc217/argon", &wrong, 0o755);
    try std.testing.expectError(error.InvalidElf, fixture.makeArchive("1.2.3"));
}

test "package rejects system metadata without its selected core" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.tmp.dir.deleteFile(std.testing.io, "profiles/armv7-neon-gnueabihf-glibc217/cores/core_libretro.so");
    try std.testing.expectError(error.MissingCore, fixture.makeArchive("1.2.3"));
}

test "package resolves mixed-case core names to lowercase filenames" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.write("common/systems/GB.system/system.toml", "core = \"CoRe\"\n", 0o644);
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectReadableByUpdateReader(archive);
}

test "package manifest preserves a terminal beta version" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    var archive = try fixture.makeArchive("1.3.0B13");
    defer archive.deinit();

    const entry = archive.find("manifest.toml") orelse return error.TestUnexpectedResult;
    var bytes: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer bytes.deinit();
    try archive.copyEntry(std.testing.io, entry, &bytes.writer);
    try std.testing.expect(std.mem.indexOf(u8, bytes.written(), "version = \"1.3.0B13\"\n") != null);
}

test "package excludes user data paths" {
    var fixture = try PackageFixture.releaseTreeWithUserData();
    defer fixture.deinit();
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectNoEntry(archive, "payload/Roms/Game.gb");
    try fixture.expectNoEntry(archive, "payload/Saves/Game.sav");
    try fixture.expectNoEntry(archive, "payload/.data/settings.toml");
    try fixture.expectNoEntry(archive, "payload/.logs/argon.log");
}

test "package entries are deterministic and readable by the update reader" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    var first = try fixture.makeArchive("1.2.3");
    defer first.deinit();
    var second = try fixture.makeArchive("1.2.3");
    defer second.deinit();
    try fixture.expectByteIdentical(first, second);
    try fixture.expectReadableByUpdateReader(first);
}

test "package preserves executable mode for argon and helper files" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectMode(archive, "payload/profiles/armv7-neon-gnueabihf-glibc217/argon", 0o755);
    try fixture.expectMode(archive, "payload/.tmp_update/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", 0o755);
}

test "package escapes quote and newline filenames for native parser" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.write("common/system/theme\"quoted.toml", "quoted", 0o644);
    try fixture.write("common/system/theme\ncontrol.toml", "newline", 0o644);
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectManifestPath(archive, "common/system/theme\"quoted.toml");
    try fixture.expectManifestPath(archive, "common/system/theme\ncontrol.toml");
    try fixture.expectReadableByUpdateReader(archive);
}

test "zip writer streams readable raw-deflate entries" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    var archive = try fixture.makeDeflatedArchive();
    defer archive.deinit();
    const entry = archive.find("payload/profiles/armv7-neon-gnueabihf-glibc217/argon") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(.deflate, entry.compression);
    var bytes: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer bytes.deinit();
    try archive.copyEntry(std.testing.io, entry, &bytes.writer);
    try std.testing.expectEqualSlices(u8, &arm_elf, bytes.written());
}

test "package streams payloads larger than its buffers" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.writeSized("common/system/themes.toml", 64 * 1024 + 1, 0o644);
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectReadableByUpdateReader(archive);
}
