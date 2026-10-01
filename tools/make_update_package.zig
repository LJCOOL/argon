//! Assembles deterministic Argon update archives from a release tree.

const std = @import("std");
const manifest = @import("manifest");
const zip_writer = @import("zip_writer");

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

fn writeManifest(writer: *std.Io.Writer, version: PackageVersion, files: []const PackageFile) !void {
    try writer.print("format = 1\nversion = \"{d}.{d}.{d}", .{ version.major, version.minor, version.patch });
    if (version.beta) |beta| try writer.print("B{d}", .{beta});
    try writer.writeAll("\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n");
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
