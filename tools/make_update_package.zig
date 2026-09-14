//! Assembles deterministic Argon update archives from a release tree.

const std = @import("std");
const manifest = @import("manifest");
const zip_writer = @import("zip_writer");
const NativeArchive = std.meta.Child(@typeInfo(@TypeOf(manifest.validateArchive)).@"fn".params[2].type.?);

const PackageVersion = struct {
    major: u32,
    minor: u32,
    patch: u32,
};

const PackageFile = struct {
    path: []u8,
    size: u64,
    mode: u32,
    crc32: u32,
    sha256: [32]u8,
};

/// Builds `argon.zip` from release-owned regular files beneath `dist`.
pub fn makePackage(
    allocator: std.mem.Allocator,
    io: std.Io,
    dist: std.Io.Dir,
    archive_file: std.Io.File,
    version_text: []const u8,
) !void {
    const version = parseVersion(version_text) catch return error.InvalidVersion;
    const files = try collectFiles(allocator, io, dist);
    defer deinitFiles(allocator, files);

    var manifest_bytes = std.Io.Writer.Allocating.init(allocator);
    defer manifest_bytes.deinit();
    try writeManifest(&manifest_bytes.writer, version, files);

    var writer = try zip_writer.Writer.init(allocator, io, archive_file);
    defer writer.deinit();
    try writer.addBytes("manifest.toml", manifest_bytes.written(), 0o644, .stored);
    for (files) |file| {
        const source = try dist.openFile(io, file.path, .{});
        defer source.close(io);
        const entry_name = try std.fmt.allocPrint(allocator, "payload/{s}", .{file.path});
        defer allocator.free(entry_name);
        try writer.addFile(entry_name, source, .{
            .size = file.size,
            .crc32 = file.crc32,
            .mode = file.mode,
            .compression = .stored,
        });
    }
    try writer.finish();
}

/// Runs the host packager with `dist`, output archive, and version arguments.
pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 5) return error.InvalidArguments;

    const io = init.io;
    const dist = try std.Io.Dir.cwd().openDir(io, args[1], .{ .iterate = true });
    defer dist.close(io);
    const archive = try std.Io.Dir.cwd().createFile(io, args[2], .{ .truncate = true });
    defer archive.close(io);
    try copyHelper(io, dist, args[4]);
    try makePackage(allocator, io, dist, archive, args[3]);
}

fn copyHelper(io: std.Io, dist: std.Io.Dir, source_path: []const u8) !void {
    const source = if (std.fs.path.isAbsolute(source_path))
        try std.Io.Dir.openFileAbsolute(io, source_path, .{})
    else
        try std.Io.Dir.cwd().openFile(io, source_path, .{});
    defer source.close(io);
    const source_stat = try source.stat(io);
    if (source_stat.kind != .file) return error.InvalidHelper;
    const destination = try dist.createFile(io, ".tmp_update/argon-update", .{ .truncate = true });
    defer destination.close(io);
    try destination.setPermissions(io, .fromMode(source_stat.permissions.toMode() & 0o7777));
    var input_buffer: [64 * 1024]u8 = undefined;
    var input = source.reader(io, &input_buffer);
    var output_buffer: [64 * 1024]u8 = undefined;
    var output = destination.writer(io, &output_buffer);
    _ = try input.interface.streamRemaining(&output.interface);
    try output.interface.flush();
}

fn collectFiles(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir) ![]PackageFile {
    var files: std.ArrayList(PackageFile) = .empty;
    errdefer deinitFiles(allocator, files.items);
    var walker = try dist.walk(allocator);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !isAllowedPayloadPath(entry.path)) continue;
        try validateManifestPath(entry.path);
        const file = try dist.openFile(io, entry.path, .{});
        defer file.close(io);
        const stat = try file.stat(io);
        var input_buffer: [64 * 1024]u8 = undefined;
        var input = file.reader(io, &input_buffer);
        var sink = HashSink.init();
        var chunk: [64 * 1024]u8 = undefined;
        while (true) {
            const count = try input.interface.readSliceShort(&chunk);
            if (count == 0) break;
            sink.hasher.update(chunk[0..count]);
            sink.crc.update(chunk[0..count]);
        }
        var digest: [32]u8 = undefined;
        sink.hasher.final(&digest);
        try files.append(allocator, .{
            .path = try allocator.dupe(u8, entry.path),
            .size = stat.size,
            .mode = @intCast(stat.permissions.toMode() & 0o7777),
            .crc32 = sink.crc.final(),
            .sha256 = digest,
        });
    }
    std.mem.sort(PackageFile, files.items, {}, lessPackageFile);
    return files.toOwnedSlice(allocator);
}

fn deinitFiles(allocator: std.mem.Allocator, files: []PackageFile) void {
    for (files) |file| allocator.free(file.path);
    allocator.free(files);
}

fn lessPackageFile(_: void, lhs: PackageFile, rhs: PackageFile) bool {
    return std.mem.order(u8, lhs.path, rhs.path) == .lt;
}

fn isAllowedPayloadPath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    if (std.mem.eql(u8, path, ".") or std.mem.eql(u8, path, "..")) return false;
    if (std.mem.eql(u8, path, ".system") or std.mem.eql(u8, path, ".systems")) return false;
    if (std.mem.startsWith(u8, path, "./") or std.mem.startsWith(u8, path, "../")) return false;
    if (std.mem.indexOf(u8, path, "/../") != null or std.mem.endsWith(u8, path, "/..")) return false;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| {
        if (component.len == 0 or std.mem.eql(u8, component, ".") or std.mem.eql(u8, component, "..")) return false;
    }
    for ([_][]const u8{ ".bin/argon", ".system", ".systems", ".tmp_update/updater", ".tmp_update/argon-update" }) |owned| {
        if (std.mem.eql(u8, path, owned)) return true;
        const directory_owned = std.mem.eql(u8, owned, ".system") or std.mem.eql(u8, owned, ".systems");
        if (directory_owned and std.mem.startsWith(u8, path, owned) and path.len > owned.len and path[owned.len] == '/') return true;
    }
    return false;
}

fn parseVersion(text: []const u8) !PackageVersion {
    var components: [3]u32 = undefined;
    var iterator = std.mem.splitScalar(u8, text, '.');
    for (&components) |*component| {
        const part = iterator.next() orelse return error.InvalidVersion;
        if (part.len == 0) return error.InvalidVersion;
        for (part) |character| {
            if (character < '0' or character > '9') return error.InvalidVersion;
        }
        component.* = std.fmt.parseInt(u32, part, 10) catch return error.InvalidVersion;
    }
    if (iterator.next() != null) return error.InvalidVersion;
    return .{ .major = components[0], .minor = components[1], .patch = components[2] };
}

fn writeManifest(writer: *std.Io.Writer, version: PackageVersion, files: []const PackageFile) !void {
    try writer.print(
        "format = 1\nversion = \"{d}.{d}.{d}\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n",
        .{ version.major, version.minor, version.patch },
    );
    for (files) |file| {
        const digest_text = std.fmt.bytesToHex(file.sha256, .lower);
        try writer.writeAll("\n[[file]]\npath = \"");
        try writeTomlBasicString(writer, file.path);
        try writer.print("\"\nsize = {d}\nmode = {d}\nsha256 = \"{s}\"\n", .{ file.size, file.mode, digest_text });
    }
}

fn validateManifestPath(path: []const u8) !void {
    if (!std.unicode.utf8ValidateSlice(path)) return error.InvalidManifestPath;
    for (path) |character| {
        if (character < 0x20 and character != '\n' and character != '\r' and character != '\t') {
            return error.InvalidManifestPath;
        }
        if (character == 0x7f) return error.InvalidManifestPath;
    }
}

fn writeTomlBasicString(writer: *std.Io.Writer, value: []const u8) !void {
    for (value, 0..) |character, index| {
        switch (character) {
            '\\' => try writer.writeAll("\\\\"),
            '"' => try writer.writeAll("\\\""),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            else => try writer.writeAll(value[index .. index + 1]),
        }
    }
}

const HashSink = struct {
    hasher: std.crypto.hash.sha2.Sha256,
    crc: std.hash.Crc32,

    fn init() HashSink {
        return .{
            .hasher = .init(.{}),
            .crc = .init(),
        };
    }
};

const PackageFixture = struct {
    tmp: std.testing.TmpDir,
    archive_index: usize = 0,

    fn releaseTree() !PackageFixture {
        var fixture = PackageFixture{ .tmp = std.testing.tmpDir(.{ .iterate = true }) };
        errdefer fixture.deinit();
        try fixture.write(".bin/argon", "argon-binary", 0o755);
        try fixture.write(".system/themes.toml", "themes", 0o644);
        try fixture.write(".systems/GB.system/system.toml", "system", 0o644);
        try fixture.write(".systems/GB.system/lib/core.so", "core", 0o755);
        try fixture.write(".tmp_update/updater", "bootstrap", 0o755);
        try fixture.write(".tmp_update/argon-update", "helper", 0o755);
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
        const source = try self.tmp.dir.openFile(std.testing.io, ".bin/argon", .{});
        defer source.close(std.testing.io);
        try writer.addFile("payload/.bin/argon", source, .{
            .size = "argon-binary".len,
            .crc32 = std.hash.Crc32.hash("argon-binary"),
            .mode = 0o755,
            .compression = .deflate,
        });
        try writer.finish();
        const input = try self.tmp.dir.openFile(std.testing.io, "deflated.zip", .{});
        return NativeArchive.open(std.testing.allocator, std.testing.io, input);
    }

    fn releasePaths(_: *const PackageFixture) []const []const u8 {
        return &.{
            ".bin/argon",
            ".system/themes.toml",
            ".systems/GB.system/lib/core.so",
            ".systems/GB.system/system.toml",
            ".tmp_update/argon-update",
            ".tmp_update/updater",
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
    try fixture.expectMode(archive, "payload/.bin/argon", 0o755);
    try fixture.expectMode(archive, "payload/.tmp_update/argon-update", 0o755);
}

test "package escapes quote and newline filenames for native parser" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.write(".system/theme\"quoted.toml", "quoted", 0o644);
    try fixture.write(".system/theme\ncontrol.toml", "newline", 0o644);
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectManifestPath(archive, ".system/theme\"quoted.toml");
    try fixture.expectManifestPath(archive, ".system/theme\ncontrol.toml");
    try fixture.expectReadableByUpdateReader(archive);
}

test "zip writer streams readable raw-deflate entries" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    var archive = try fixture.makeDeflatedArchive();
    defer archive.deinit();
    const entry = archive.find("payload/.bin/argon") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(.deflate, entry.compression);
    var bytes: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer bytes.deinit();
    try archive.copyEntry(std.testing.io, entry, &bytes.writer);
    try std.testing.expectEqualStrings("argon-binary", bytes.written());
}

test "package streams payloads larger than its buffers" {
    var fixture = try PackageFixture.releaseTree();
    defer fixture.deinit();
    try fixture.writeSized(".bin/argon", 64 * 1024 + 1, 0o755);
    var archive = try fixture.makeArchive("1.2.3");
    defer archive.deinit();
    try fixture.expectReadableByUpdateReader(archive);
}
