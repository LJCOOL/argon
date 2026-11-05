//! Generates deterministic bootstrap seeds and webapp release metadata.

const std = @import("std");
const zip = @import("zip_writer");
const manifest = @import("manifest");
const seed_files = .{
    .{ "boot/00-argon-miyoo-loop.ko", 0o644 },
    .{ "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", 0o755 },
    .{ ".tmp_update/runtime.sh", 0o755 },
    .{ "boot/10-argon-early.ko", 0o644 },
    .{ "boot/argon-early-start", 0o755 },
    .{ "boot/argon-supervisor", 0o755 },
};

/// Writes regular bootstrap files with fixed metadata, rejecting unsafe inputs and oversized decoded content,
/// then empty `Bios/`, `Roms/` and one sorted `Roms/<system>/` per real subdirectory of `roms`.
pub fn makeSeed(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, roms: std.Io.Dir, output: std.Io.File) !void {
    var writer = try zip.Writer.initSeed(allocator, io, output);
    defer writer.deinit();
    var total: u64 = 0;
    inline for (seed_files) |entry| {
        var parent = dist;
        var owned = false;
        defer if (owned) parent.close(io);
        var components = std.mem.splitScalar(u8, entry[0], '/');
        var component = components.next().?;
        while (components.next()) |next| {
            const child = try parent.openDir(io, component, .{ .follow_symlinks = false });
            if (owned) parent.close(io);
            parent = child;
            owned = true;
            component = next;
        }
        const stat = try parent.statFile(io, component, .{ .follow_symlinks = false });
        if (stat.kind != .file) return error.InvalidSeedInput;
        const file = try parent.openFile(io, component, .{ .follow_symlinks = false });
        defer file.close(io);
        const actual = try file.stat(io);
        if (actual.kind != .file) return error.InvalidSeedInput;
        if (actual.size > 64 * 1024 * 1024) return error.SeedTooLarge;
        total += actual.size;
        if (total > 256 * 1024 * 1024) return error.SeedTooLarge;
        var crc = std.hash.Crc32.init();
        var buffer: [64 * 1024]u8 = undefined;
        var offset: u64 = 0;
        while (offset < actual.size) {
            const count = try file.readPositional(io, &.{&buffer}, offset);
            if (count == 0) return error.EndOfStream;
            crc.update(buffer[0..count]);
            offset += count;
        }
        try writer.addFile(entry[0], file, .{ .size = actual.size, .crc32 = crc.final(), .mode = entry[1] });
    }
    try writer.addDirectory("Bios/");
    try writer.addDirectory("Roms/");
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var systems: std.ArrayList([]const u8) = .empty;
    var it = roms.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        try systems.append(arena.allocator(), try arena.allocator().dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, systems.items, {}, lessThan);
    for (systems.items) |system| {
        const name = try std.fmt.allocPrint(arena.allocator(), "Roms/{s}/", .{system});
        try writer.addDirectory(name);
    }
    try writer.finish();
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn hashFile(io: std.Io, dir: std.Io.Dir, path: []const u8) ![64]u8 {
    const file = try dir.openFile(io, path, .{});
    defer file.close(io);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var buffer: [64 * 1024]u8 = undefined;
    var offset: u64 = 0;
    while (true) {
        const count = try file.readPositional(io, &.{&buffer}, offset);
        if (count == 0) break;
        hash.update(buffer[0..count]);
        offset += count;
    }
    return std.fmt.bytesToHex(hash.finalResult(), .lower);
}

/// Writes schema 2 metadata using complete archive hashes and a validated package version.
pub fn writeReleaseManifest(allocator: std.mem.Allocator, io: std.Io, dist: std.Io.Dir, application_path: []const u8, seed_path: []const u8, version_text: []const u8, writer: *std.Io.Writer) !void {
    _ = allocator;
    _ = manifest.Version.parse(version_text) catch return error.InvalidVersion;
    const application = try hashFile(io, dist, application_path);
    const seed = try hashFile(io, dist, seed_path);
    try writer.print(
        "{{\n  \"schema\": 2,\n  \"version\": \"{s}\",\n" ++
            "  \"application\": {{\"asset\": \"argon.zip\", \"destination\": \"argon.zip\", \"sha256\": \"{s}\"}},\n" ++
            "  \"seed\": {{\"asset\": \"argon-seed.zip\", \"sha256\": \"{s}\", \"writeRoots\": [\".tmp_update\", \"boot\", \"Roms\", \"Bios\"]}}\n}}\n",
        .{ version_text, application, seed },
    );
}
