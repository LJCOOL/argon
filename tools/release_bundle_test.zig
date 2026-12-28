//! Verifies installer seed contents, safety, determinism, and release hashes.

const std = @import("std");
const subject = @import("release_bundle.zig");
const manifest = @import("manifest");
const zip = @import("zip_writer");
const zip_reader = @import("zip_test_reader.zig");
const io = std.testing.io;
const allocator = std.testing.allocator;
/// The format 4 bootstrap list, in publication order.
const paths = [_][]const u8{
    "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update",
    "boot/bootstrap/aarch64-gnu-glibc217/argon-update",
    "boot/bootstrap/aarch64-a35-gnu-glibc217/argon-update",
    "boot/argon-supervisor",
    "boot/argon-early-start",
    "boot/argon-xu-init",
    "boot/argon-xu-start",
    "boot/xu/post-sysroot.sh",
    "boot/xu/argon-xu-probe.sh",
    "ports/Install Argon.sh",
    "boot/00-argon-miyoo-loop.ko",
    ".tmp_update/runtime.sh",
    "System/starts/00-argon.sh",
    "boot/10-argon-early.ko",
};
const contents = [_][]const u8{ "flip helper", "brick helper", "xu helper", "supervisor", "early helper", "xu init", "xu start", "xu hook", "xu probe", "xu install", "module", "shell helper", "brick hook", "early module" };
const modes = [_]u32{ 0o755, 0o755, 0o755, 0o755, 0o755, 0o755, 0o755, 0o644, 0o755, 0o755, 0o644, 0o755, 0o755, 0o644 };

fn write(dir: std.Io.Dir, path: []const u8, bytes: []const u8) !void {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| try dir.createDirPath(io, path[0..i]);
    const file = try dir.createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

const systems = [_][]const u8{ "GBA", "DS", "GB" };

fn fixture() !std.testing.TmpDir {
    var tmp = std.testing.tmpDir(.{});
    errdefer tmp.cleanup();
    for (paths, contents) |path, bytes| try write(tmp.dir, path, bytes);
    return tmp;
}

fn romsFixture(order: []const []const u8) !std.testing.TmpDir {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    errdefer tmp.cleanup();
    for (order) |name| try tmp.dir.createDir(io, name, .default_dir);
    try write(tmp.dir, "notes.txt", "not a system");
    try tmp.dir.symLink(io, "GBA", "link", .{});
    return tmp;
}

fn makeSeedWith(dir: std.Io.Dir, roms: std.Io.Dir, name: []const u8) !void {
    const output = try dir.createFile(io, name, .{});
    defer output.close(io);
    try subject.makeSeed(allocator, io, dir, roms, output);
}

fn seed(dir: std.Io.Dir, name: []const u8) !zip_reader.Archive {
    var roms = try romsFixture(&systems);
    defer roms.cleanup();
    try makeSeedWith(dir, roms.dir, name);
    return zip_reader.read(allocator, io, dir, name);
}

fn read(dir: std.Io.Dir, path: []const u8) ![]u8 {
    const file = try dir.openFile(io, path, .{});
    defer file.close(io);
    const bytes = try allocator.alloc(u8, @intCast((try file.stat(io)).size));
    errdefer allocator.free(bytes);
    try std.testing.expectEqual(bytes.len, try file.readPositionalAll(io, bytes, 0));
    return bytes;
}

test "seed lists every bootstrap file and System write root" {
    var tmp = try fixture();
    defer tmp.cleanup();
    var archive = try seed(tmp.dir, "seed.zip");
    defer archive.deinit(allocator);
    try std.testing.expectEqual(19, archive.entries.len);
    for (archive.entries[0..paths.len], paths, contents, modes) |entry, path, bytes, mode| {
        try std.testing.expectEqualStrings(path, entry.name);
        try std.testing.expectEqual(mode, entry.mode);
        try std.testing.expectEqual(0, entry.compression);
        try std.testing.expectEqualStrings(bytes, entry.data);
    }
    try write(tmp.dir, "application.tmp", "abc");
    var json: std.Io.Writer.Allocating = .init(allocator);
    defer json.deinit();
    try subject.writeReleaseManifest(allocator, io, tmp.dir, "application.tmp", "seed.zip", "1.2.3", &json.writer);
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json.written(), .{});
    defer parsed.deinit();
    const roots = [_][]const u8{ ".tmp_update", "boot", "System", "Roms", "Bios", "ports" };
    const write_roots = parsed.value.object.get("seed").?.object.get("writeRoots").?.array.items;
    try std.testing.expectEqual(roots.len, write_roots.len);
    for (roots, write_roots) |root_name, item| try std.testing.expectEqualStrings(root_name, item.string);
    const directories = [_][]const u8{ "Bios/", "Roms/", "Roms/DS/", "Roms/GB/", "Roms/GBA/" };
    for (archive.entries[paths.len..], directories) |entry, name| {
        try std.testing.expectEqualStrings(name, entry.name);
        try std.testing.expectEqual(@as(u32, 0o755), entry.mode);
        try std.testing.expectEqual(0, entry.data.len);
    }
}

test "seed writer stores directory entries" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "Bios/", "Roms/", "Roms/GBA/" };
    {
        const output = try tmp.dir.createFile(io, "dirs.zip", .{});
        defer output.close(io);
        var writer = try zip.Writer.initSeed(allocator, io, output);
        defer writer.deinit();
        for (names) |name| try writer.addDirectory(name);
        try writer.finish();
    }
    var archive = try zip_reader.read(allocator, io, tmp.dir, "dirs.zip");
    defer archive.deinit(allocator);
    try std.testing.expectEqual(3, archive.entries.len);
    for (archive.entries, names) |entry, name| {
        try std.testing.expectEqualStrings(name, entry.name);
        try std.testing.expectEqual(@as(u32, 0o755), entry.mode);
        try std.testing.expectEqual(0, entry.compression);
        try std.testing.expectEqual(0, entry.data.len);
    }
}

test "seed writer rejects unsafe directories" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const output = try tmp.dir.createFile(io, "unsafe.zip", .{});
    defer output.close(io);
    var writer = try zip.Writer.initSeed(allocator, io, output);
    defer writer.deinit();
    for ([_][]const u8{ "Roms/../", "Roms/./", "Roms/a/b/", "Roms//", "Roms/a\\b/", "Other/", "Roms/GBA", "Bios/x/" }) |name| {
        try std.testing.expectError(error.UnsafePath, writer.addDirectory(name));
    }
    try std.testing.expectError(error.UnsafePath, writer.addBytes("Roms/GBA/", "", 0o755, .stored));
}

test "seed metadata is deterministic" {
    var tmp = try fixture();
    defer tmp.cleanup();
    var first = try seed(tmp.dir, "first.zip");
    first.deinit(allocator);
    for (paths) |path| {
        const file = try tmp.dir.openFile(io, path, .{});
        defer file.close(io);
        try file.setTimestampsNow(io);
    }
    var reversed = try romsFixture(&.{ "GB", "DS", "GBA" });
    defer reversed.cleanup();
    try makeSeedWith(tmp.dir, reversed.dir, "second.zip");
    const a = try read(tmp.dir, "first.zip");
    defer allocator.free(a);
    const b = try read(tmp.dir, "second.zip");
    defer allocator.free(b);
    try std.testing.expectEqualSlices(u8, a, b);
}

test "seed rejects missing and symlink inputs" {
    var tmp = try fixture();
    defer tmp.cleanup();
    try tmp.dir.deleteFile(io, paths[2]);
    try std.testing.expectError(error.FileNotFound, seed(tmp.dir, "missing.zip"));
    try tmp.dir.symLink(io, "argon-miyoo-loop.ko", paths[2], .{});
    try std.testing.expectError(error.InvalidSeedInput, seed(tmp.dir, "symlink.zip"));
    try tmp.dir.deleteFile(io, paths[2]);
    try tmp.dir.createDir(io, paths[2], .default_dir);
    try std.testing.expectError(error.InvalidSeedInput, seed(tmp.dir, "directory.zip"));
}

test "seed enforces decoded size limits" {
    var tmp = try fixture();
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(io, paths[0], .{});
    defer file.close(io);
    try file.setLength(io, 64 * 1024 * 1024 + 1);
    try std.testing.expectError(error.SeedTooLarge, seed(tmp.dir, "large.zip"));
}

test "release JSON hashes complete archives" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "application.tmp", "abc");
    try write(tmp.dir, "seed.tmp", "");
    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    try subject.writeReleaseManifest(allocator, io, tmp.dir, "application.tmp", "seed.tmp", "1.2.3-beta.1", &output.writer);
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, output.written(), .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try std.testing.expectEqual(2, root.get("schema").?.integer);
    try std.testing.expectEqualStrings("1.2.3-beta.1", root.get("version").?.string);
    const app = root.get("application").?.object;
    try std.testing.expectEqualStrings("argon.zip", app.get("asset").?.string);
    try std.testing.expectEqualStrings("argon.zip", app.get("destination").?.string);
    try std.testing.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", app.get("sha256").?.string);
    const boot = root.get("seed").?.object;
    try std.testing.expectEqualStrings("argon-seed.zip", boot.get("asset").?.string);
    try std.testing.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", boot.get("sha256").?.string);
    const roots = [_][]const u8{ ".tmp_update", "boot", "System", "Roms", "Bios", "ports" };
    try std.testing.expectEqual(roots.len, boot.get("writeRoots").?.array.items.len);
    for (roots, boot.get("writeRoots").?.array.items) |root_name, item| try std.testing.expectEqualStrings(root_name, item.string);
    try std.testing.expectError(error.InvalidVersion, subject.writeReleaseManifest(allocator, io, tmp.dir, "application.tmp", "seed.tmp", "invalid", &output.writer));
}
