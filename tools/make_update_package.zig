//! Assembles deterministic Argon update archives from a release tree.

const std = @import("std");
const manifest = @import("manifest");
const zip_writer = @import("zip_writer");
const release_bundle = @import("release_bundle.zig");

const PackageVersion = manifest.Version;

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
    const version = PackageVersion.parse(version_text) catch return error.InvalidVersion;
    try buildImage(allocator, io, dist, version_text);
    const files = try collectFiles(allocator, io, dist, false);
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

/// Generates both archives and publishes their metadata last, invalidating stale metadata before replacing final archives.
pub fn makeReleaseBundle(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, roms: std.Io.Dir, version_text: []const u8) !void {
    _ = PackageVersion.parse(version_text) catch return error.InvalidVersion;
    const names = .{ "argon.zip", "argon-seed.zip", "argon-release.json" };
    defer inline for (names) |name| {
        dist.deleteFile(io, name ++ ".tmp") catch {};
    };
    {
        const file = try dist.createFile(io, "argon.zip.tmp", .{});
        defer file.close(io);
        try makePackage(allocator, io, dist, file, version_text);
    }
    {
        const file = try dist.createFile(io, "argon-seed.zip.tmp", .{});
        defer file.close(io);
        try release_bundle.makeSeed(allocator, io, dist, roms, file);
    }
    {
        const file = try dist.createFile(io, "argon-release.json.tmp", .{});
        defer file.close(io);
        var buffer: [4096]u8 = undefined;
        var output = file.writer(io, &buffer);
        try release_bundle.writeReleaseManifest(allocator, io, dist, "argon.zip.tmp", "argon-seed.zip.tmp", version_text, &output.interface);
        try output.interface.flush();
    }
    dist.deleteFile(io, "argon-release.json") catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    inline for (names) |name| try dist.rename(name ++ ".tmp", dist, name, io);
}

fn buildImage(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, version_text: []const u8) !void {
    _ = PackageVersion.parse(version_text) catch return error.InvalidVersion;
    const source_files = try collectFiles(allocator, io, dist, true);
    defer deinitFiles(allocator, source_files);
    try validateFlipCoverage(source_files);
    try validateFlipCoreMappings(allocator, io, dist, source_files);
    try validateFlipBinaries(allocator, io, dist, source_files);
    const registry = try dist.readFileAlloc(io, "devices.toml", allocator, std.Io.Limit.limited(4096));
    defer allocator.free(registry);
    try manifest.validateFlipRegistry(registry);
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try dist.realPath(io, &root_buf);
    const root = root_buf[0..root_len];
    const image_path = try std.fmt.allocPrint(allocator, "{s}/runtime.sqfs", .{root});
    defer allocator.free(image_path);
    const result = try std.process.run(allocator, io, .{
        .argv = &.{ "sh", "-c", @embedFile("make_runtime_image.sh"), "make_runtime_image", root, image_path, version_text },
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    switch (result.term) {
        .exited => |code| if (code != 0) {
            try std.Io.File.stderr().writeStreamingAll(io, result.stderr);
            return error.ImageBuildFailed;
        },
        else => return error.ImageBuildFailed,
    }
}

fn validateFlipCoreMappings(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, files: []const PackageFile) !void {
    for (files) |file| {
        if (!std.mem.startsWith(u8, file.path, "common/systems/") or !std.mem.endsWith(u8, file.path, "/system.toml")) continue;
        const metadata = try dist.readFileAlloc(io, file.path, allocator, std.Io.Limit.limited(64 * 1024));
        defer allocator.free(metadata);
        const core = try manifest.coreNameFromSystem(metadata);
        var lower_buf: [80]u8 = undefined;
        for (core, 0..) |char, index| lower_buf[index] = std.ascii.toLower(char);
        const core_path = try std.fmt.allocPrint(allocator, "profiles/armv7-neon-gnueabihf-glibc217/cores/{s}_libretro.so", .{lower_buf[0..core.len]});
        defer allocator.free(core_path);
        if (!hasPackageFile(files, core_path)) return error.MissingCore;
    }
}

fn validateFlipBinaries(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, files: []const PackageFile) !void {
    for (files) |file| {
        const profile_prefix = "profiles/armv7-neon-gnueabihf-glibc217/";
        const helper_path = "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update";
        const profile_binary = std.mem.eql(u8, file.path, profile_prefix ++ "argon") or
            std.mem.eql(u8, file.path, profile_prefix ++ "argon-update") or
            (std.mem.startsWith(u8, file.path, profile_prefix ++ "cores/") and std.mem.endsWith(u8, file.path, ".so"));
        if (!profile_binary and !std.mem.eql(u8, file.path, helper_path)) continue;
        const bytes = try dist.readFileAlloc(io, file.path, allocator, std.Io.Limit.limited(128 * 1024 * 1024));
        defer allocator.free(bytes);
        try validateFlipElf(bytes);
    }
}

fn validateFlipElf(bytes: []const u8) !void {
    if (bytes.len < 52 or !std.mem.eql(u8, bytes[0..4], "\x7fELF")) return error.InvalidElf;
    if (bytes[4] != 1 or bytes[5] != 1 or bytes[6] != 1) return error.InvalidElf;
    const kind = std.mem.readInt(u16, bytes[16..18], .little);
    if (kind != 2 and kind != 3) return error.InvalidElf;
    if (std.mem.readInt(u16, bytes[18..20], .little) != 40) return error.InvalidElf;
    if (std.mem.readInt(u32, bytes[20..24], .little) != 1) return error.InvalidElf;
    if (std.mem.readInt(u16, bytes[40..42], .little) != 52) return error.InvalidElf;
    const flags = std.mem.readInt(u32, bytes[36..40], .little);
    if ((flags & 0xff000000) != 0x05000000 or (flags & 0x400) == 0) return error.InvalidElf;
    var offset: usize = 0;
    while (std.mem.indexOf(u8, bytes[offset..], "GLIBC_")) |relative| {
        offset += relative + "GLIBC_".len;
        var end = offset;
        while (end < bytes.len and (std.ascii.isDigit(bytes[end]) or bytes[end] == '.')) : (end += 1) {}
        const version = bytes[offset..end];
        if (std.mem.startsWith(u8, version, "2.")) {
            var minor_end: usize = 2;
            while (minor_end < version.len and std.ascii.isDigit(version[minor_end])) : (minor_end += 1) {}
            const minor = std.fmt.parseInt(u32, version[2..minor_end], 10) catch return error.InvalidElf;
            if (minor > 17) return error.IncompatibleLibc;
        } else if (version.len != 0) return error.IncompatibleLibc;
        offset = end;
    }
}

fn validateFlipCoverage(files: []const PackageFile) !void {
    for (manifest.bootstrap_files ++ [_][]const u8{
        "devices.toml",
        "profiles/armv7-neon-gnueabihf-glibc217/argon",
        "profiles/armv7-neon-gnueabihf-glibc217/argon-update",
    }) |required| {
        if (!hasPackageFile(files, required)) return error.MissingProfile;
    }
    // The device updater rejects bootstrap payloads whose mode differs from its contract.
    for (manifest.bootstrap_files) |path| {
        for (files) |file| if (std.mem.eql(u8, file.path, path) and file.mode != manifest.bootstrapMode(path)) return error.ModeMismatch;
    }
}

fn hasPackageFile(files: []const PackageFile, path: []const u8) bool {
    for (files) |file| if (std.mem.eql(u8, file.path, path)) return true;
    return false;
}

/// Builds a verified image or archive from the runtime source and native helper.
pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const io = init.io;
    if (args.len == 6 and std.mem.eql(u8, args[1], "--release-bundle")) {
        return releaseBundleFromPaths(allocator, io, args[2], args[3], args[4], args[5]);
    }
    if (args.len != 5) return error.InvalidArguments;

    if (std.mem.eql(u8, args[1], "--image-only")) {
        const source = try std.Io.Dir.cwd().openDir(io, args[2], .{ .iterate = true });
        defer source.close(io);
        try copyHelper(io, source, args[4], "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update");
        try copyHelper(io, source, args[4], "profiles/armv7-neon-gnueabihf-glibc217/argon-update");
        return buildImage(allocator, io, source, args[3]);
    }
    if (std.mem.eql(u8, args[1], "--release-bundle")) return error.InvalidArguments;
    const dist = try std.Io.Dir.cwd().openDir(io, args[1], .{ .iterate = true });
    defer dist.close(io);
    const archive = try std.Io.Dir.cwd().createFile(io, args[2], .{ .truncate = true });
    defer archive.close(io);
    try copyHelper(io, dist, args[4], "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update");
    try copyHelper(io, dist, args[4], "profiles/armv7-neon-gnueabihf-glibc217/argon-update");
    try makePackage(allocator, io, dist, archive, args[3]);
}

/// Runs `--release-bundle <dist> <version> <updater> <roms-dir>`, opening the Roms directory before writing anything.
pub fn releaseBundleFromPaths(allocator: std.mem.Allocator, io: std.Io, dist_path: []const u8, version_text: []const u8, updater_path: []const u8, roms_path: []const u8) !void {
    const roms = try std.Io.Dir.cwd().openDir(io, roms_path, .{ .iterate = true });
    defer roms.close(io);
    const source = try std.Io.Dir.cwd().openDir(io, dist_path, .{ .iterate = true });
    defer source.close(io);
    try copyHelper(io, source, updater_path, "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update");
    try copyHelper(io, source, updater_path, "profiles/armv7-neon-gnueabihf-glibc217/argon-update");
    return makeReleaseBundle(allocator, io, source, roms, version_text);
}

fn copyHelper(io: std.Io, dist: std.Io.Dir, source_path: []const u8, destination_path: []const u8) !void {
    const source = if (std.fs.path.isAbsolute(source_path))
        try std.Io.Dir.openFileAbsolute(io, source_path, .{})
    else
        try std.Io.Dir.cwd().openFile(io, source_path, .{});
    defer source.close(io);
    const source_stat = try source.stat(io);
    if (source_stat.kind != .file) return error.InvalidHelper;
    const destination = try dist.createFile(io, destination_path, .{ .truncate = true });
    defer destination.close(io);
    // Build outputs inherit the builder's umask; the updater requires exactly 0755.
    try destination.setPermissions(io, .fromMode(0o755));
    var input_buffer: [64 * 1024]u8 = undefined;
    var input = source.reader(io, &input_buffer);
    var output_buffer: [64 * 1024]u8 = undefined;
    var output = destination.writer(io, &output_buffer);
    _ = try input.interface.streamRemaining(&output.interface);
    try output.interface.flush();
}

fn collectFiles(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, include_runtime: bool) ![]PackageFile {
    var files: std.ArrayList(PackageFile) = .empty;
    errdefer deinitFiles(allocator, files.items);
    var walker = try dist.walk(allocator);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !isAllowedPayloadPath(entry.path)) continue;
        if (!include_runtime and (std.mem.startsWith(u8, entry.path, "common/") or std.mem.startsWith(u8, entry.path, "profiles/"))) continue;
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
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    for (manifest.bootstrap_files) |allowed| if (std.mem.eql(u8, path, allowed)) return true;
    if (std.mem.eql(u8, path, "runtime.sqfs") or std.mem.eql(u8, path, "devices.toml")) return true;
    if (std.mem.startsWith(u8, path, "common/")) return true;
    if (std.mem.startsWith(u8, path, "profiles/")) {
        var profile_parts = std.mem.splitScalar(u8, path["profiles/".len..], '/');
        const profile = profile_parts.next() orelse return false;
        return profile.len != 0 and profile_parts.next() != null;
    }
    if (std.mem.startsWith(u8, path, "boot/bootstrap/")) {
        var bootstrap_parts = std.mem.splitScalar(u8, path["boot/bootstrap/".len..], '/');
        const profile = bootstrap_parts.next() orelse return false;
        const file = bootstrap_parts.next() orelse return false;
        return profile.len != 0 and std.mem.eql(u8, file, "argon-update") and bootstrap_parts.next() == null;
    }
    return false;
}

fn writeManifest(writer: *std.Io.Writer, version: PackageVersion, files: []const PackageFile) !void {
    try writer.print("format = 3\nversion = \"{f}", .{version});
    try writer.writeAll("\"\nprofiles = [\"armv7-neon-gnueabihf-glibc217\"]\nminimum_updater = \"1.0.0\"\n");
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const manifest = ModuleTestOwner.manifest;
    /// Provides the original declaration for regression tests.
    pub const zip_writer = ModuleTestOwner.zip_writer;
} else struct {};
