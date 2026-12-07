//! Assembles deterministic Argon update archives from a release tree.

const std = @import("std");
const manifest = @import("manifest");
const zip_writer = @import("zip_writer");
const release_bundle = @import("release_bundle.zig");
const release_layout = @import("release_layout");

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
    try validateCoverage(source_files);
    try validateCoreMappings(allocator, io, dist, source_files);
    try validateBinaries(allocator, io, dist, source_files);
    const registry = try dist.readFileAlloc(io, "devices.toml", allocator, std.Io.Limit.limited(4096));
    defer allocator.free(registry);
    for (release_layout.profiles) |profile| try manifest.validateRegistryProfile(registry, profile.id);
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try dist.realPath(io, &root_buf);
    const root = root_buf[0..root_len];
    const image_path = try std.fmt.allocPrint(allocator, "{s}/runtime.sqfs", .{root});
    defer allocator.free(image_path);
    var argv: [7 + release_layout.profiles.len][]const u8 = undefined;
    argv[0..7].* = .{ "sh", "-c", @embedFile("make_runtime_image.sh"), "make_runtime_image", root, image_path, version_text };
    for (release_layout.profiles, 0..) |profile, index| argv[7 + index] = profile.id;
    const result = try std.process.run(allocator, io, .{ .argv = &argv });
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

fn validateCoreMappings(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, files: []const PackageFile) !void {
    for (files) |file| {
        if (!std.mem.startsWith(u8, file.path, "common/systems/") or !std.mem.endsWith(u8, file.path, "/system.toml")) continue;
        const metadata = try dist.readFileAlloc(io, file.path, allocator, std.Io.Limit.limited(64 * 1024));
        defer allocator.free(metadata);
        const core = try manifest.coreNameFromSystem(metadata);
        var lower_buf: [80]u8 = undefined;
        for (core, 0..) |char, index| lower_buf[index] = std.ascii.toLower(char);
        for (release_layout.profiles) |profile| {
            const core_path = try std.fmt.allocPrint(allocator, "profiles/{s}/cores/{s}_libretro.so", .{ profile.id, lower_buf[0..core.len] });
            defer allocator.free(core_path);
            if (!hasPackageFile(files, core_path)) return error.MissingCore;
        }
    }
}

fn validateBinaries(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, files: []const PackageFile) !void {
    for (files) |file| {
        const profile = binaryProfile(file.path) orelse continue;
        const bytes = try dist.readFileAlloc(io, file.path, allocator, std.Io.Limit.limited(128 * 1024 * 1024));
        defer allocator.free(bytes);
        try validateElf(bytes, profile);
    }
}

/// Returns the profile whose launcher, helper or core `path` names, or null for any other file.
fn binaryProfile(path: []const u8) ?release_layout.Profile {
    for (release_layout.profiles) |profile| {
        var prefix_buf: [128]u8 = undefined;
        const prefix = std.fmt.bufPrint(&prefix_buf, "profiles/{s}/", .{profile.id}) catch unreachable;
        if (std.mem.startsWith(u8, path, prefix)) {
            const rest = path[prefix.len..];
            if (std.mem.eql(u8, rest, "argon") or std.mem.eql(u8, rest, "argon-update") or
                (std.mem.startsWith(u8, rest, "cores/") and std.mem.endsWith(u8, rest, ".so"))) return profile;
            continue;
        }
        var helper_buf: [128]u8 = undefined;
        const helper = std.fmt.bufPrint(&helper_buf, "boot/bootstrap/{s}/argon-update", .{profile.id}) catch unreachable;
        if (std.mem.eql(u8, path, helper)) return profile;
    }
    return null;
}

fn validateElf(bytes: []const u8, profile: release_layout.Profile) !void {
    const header_size: u16 = if (profile.elf_class == 2) 64 else 52;
    if (bytes.len < header_size or !std.mem.eql(u8, bytes[0..4], "\x7fELF")) return error.InvalidElf;
    if (bytes[4] != profile.elf_class or bytes[5] != 1 or bytes[6] != 1) return error.InvalidElf;
    const kind = std.mem.readInt(u16, bytes[16..18], .little);
    if (kind != 2 and kind != 3) return error.InvalidElf;
    if (std.mem.readInt(u16, bytes[18..20], .little) != profile.machine) return error.InvalidElf;
    if (std.mem.readInt(u32, bytes[20..24], .little) != 1) return error.InvalidElf;
    const ehsize_offset: usize = if (profile.elf_class == 2) 52 else 40;
    if (std.mem.readInt(u16, bytes[ehsize_offset..][0..2], .little) != header_size) return error.InvalidElf;
    if (profile.armhf) {
        const flags = std.mem.readInt(u32, bytes[36..40], .little);
        if ((flags & 0xff000000) != 0x05000000 or (flags & 0x400) == 0) return error.InvalidElf;
    }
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

fn validateCoverage(files: []const PackageFile) !void {
    if (!hasPackageFile(files, "devices.toml")) return error.MissingProfile;
    for (release_layout.profiles) |profile| {
        for ([_][]const u8{ "argon", "argon-update" }) |name| {
            var path_buf: [128]u8 = undefined;
            const path = std.fmt.bufPrint(&path_buf, "profiles/{s}/{s}", .{ profile.id, name }) catch unreachable;
            if (!hasPackageFile(files, path)) return error.MissingProfile;
        }
    }
    // The device helpers reject bootstrap payloads whose mode differs from their contract.
    for (release_layout.bootstrap) |entry| {
        const file = findPackageFile(files, entry.path) orelse return error.MissingProfile;
        if (file.mode != entry.mode) return error.ModeMismatch;
    }
}

fn hasPackageFile(files: []const PackageFile, path: []const u8) bool {
    return findPackageFile(files, path) != null;
}

fn findPackageFile(files: []const PackageFile, path: []const u8) ?PackageFile {
    for (files) |file| if (std.mem.eql(u8, file.path, path)) return file;
    return null;
}

/// Builds a verified image or archive from a staged release tree.
///
/// `--image-only <dist> <version>` writes `runtime.sqfs`; `--release-bundle <dist> <version> <roms>`
/// writes the archive, seed and metadata; `<dist> <archive> <version>` writes one archive.
pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const io = init.io;
    if (args.len == 5 and std.mem.eql(u8, args[1], "--release-bundle")) {
        return releaseBundleFromPaths(allocator, io, args[2], args[3], args[4]);
    }
    if (args.len != 4) return error.InvalidArguments;

    if (std.mem.eql(u8, args[1], "--image-only")) {
        const source = try std.Io.Dir.cwd().openDir(io, args[2], .{ .iterate = true });
        defer source.close(io);
        return buildImage(allocator, io, source, args[3]);
    }
    if (std.mem.eql(u8, args[1], "--release-bundle")) return error.InvalidArguments;
    const dist = try std.Io.Dir.cwd().openDir(io, args[1], .{ .iterate = true });
    defer dist.close(io);
    const archive = try std.Io.Dir.cwd().createFile(io, args[2], .{ .truncate = true });
    defer archive.close(io);
    try makePackage(allocator, io, dist, archive, args[3]);
}

/// Runs `--release-bundle <dist> <version> <roms-dir>`, opening the Roms directory before writing anything.
pub fn releaseBundleFromPaths(allocator: std.mem.Allocator, io: std.Io, dist_path: []const u8, version_text: []const u8, roms_path: []const u8) !void {
    const roms = try std.Io.Dir.cwd().openDir(io, roms_path, .{ .iterate = true });
    defer roms.close(io);
    const source = try std.Io.Dir.cwd().openDir(io, dist_path, .{ .iterate = true });
    defer source.close(io);
    return makeReleaseBundle(allocator, io, source, roms, version_text);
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
    for (release_layout.bootstrap) |allowed| if (std.mem.eql(u8, path, allowed.path)) return true;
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
    try writer.print("format = 4\nversion = \"{f}\"\nprofiles = [", .{version});
    for (release_layout.profiles, 0..) |profile, index| try writer.print("{s}\"{s}\"", .{ if (index == 0) "" else ", ", profile.id });
    try writer.print("]\nminimum_updater = \"{s}\"\nbootstrap = [", .{release_layout.minimum_updater});
    for (release_layout.bootstrap, 0..) |entry, index| try writer.print("{s}\"{s}\"", .{ if (index == 0) "" else ", ", entry.path });
    try writer.writeAll("]\n");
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
    /// Provides the shared release layout table for regression tests.
    pub const release_layout = ModuleTestOwner.release_layout;
} else struct {};
