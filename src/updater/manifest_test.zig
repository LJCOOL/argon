//! Exercises manifest behavior and regression cases.

const subject = @import("manifest.zig");
const Manifest = subject.Manifest;
const Version = subject.Version;
const parseManifest = subject.parseManifest;
const std = @import("std");
const validateArchive = subject.validateArchive;
const zip = subject.TestAccess.zip;

const validManifestText =
    "format = 1\n" ++
    "version = \"1.2.3\"\n" ++
    "target = \"flip\"\n" ++
    "minimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\n" ++
    "path = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\n" ++
    "size = 3\n" ++
    "mode = 493\n" ++
    "sha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const missingVersionText =
    "format = 1\n" ++
    "target = \"flip\"\n" ++
    "minimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\n" ++
    "path = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\n" ++
    "size = 3\n" ++
    "mode = 493\n" ++
    "sha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const duplicatePathText = validManifestText ++
    "\n[[file]]\n" ++
    "path = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\n" ++
    "size = 3\n" ++
    "mode = 493\n" ++
    "sha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const unsupportedFormatText =
    "format = 4\n" ++
    "version = \"1.2.3\"\n" ++
    "target = \"flip\"\n" ++
    "minimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\nsize = 3\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const otherTargetText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"other\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\nsize = 3\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const newerUpdaterFloorText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"9.0.0\"\n\n" ++
    "[[file]]\npath = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\nsize = 3\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const wrongSizeText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\nsize = 4\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const wrongModeText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\nsize = 3\nmode = 420\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const wrongHashText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \"profiles/armv7-neon-gnueabihf-glibc217/argon\"\nsize = 3\nmode = 493\nsha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"\n";

const userDataRecordText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \"Roms/Game.gb\"\nsize = 3\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const extraPayloadArchiveText = validManifestText;

const duplicateFormatText =
    "format = 1\nformat = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n";

const malformedFieldText =
    "format = 1\nversion = \"1.2\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n";

const ArchiveFixture = struct {
    tmp: std.testing.TmpDir,

    fn init(manifest_text: []const u8, extra_payload: bool) !ArchiveFixture {
        return initInternal(manifest_text, true, extra_payload);
    }

    fn withoutPayload(manifest_text: []const u8) !ArchiveFixture {
        return initInternal(manifest_text, false, false);
    }

    fn initInternal(manifest_text: []const u8, include_payload: bool, extra_payload: bool) !ArchiveFixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();

        var archive: std.ArrayList(u8) = .empty;
        defer archive.deinit(std.testing.allocator);
        var central: std.ArrayList(u8) = .empty;
        defer central.deinit(std.testing.allocator);
        try appendStored(&archive, &central, "manifest.toml", manifest_text, 0o100644);
        if (include_payload) try appendStored(&archive, &central, "payload/profiles/armv7-neon-gnueabihf-glibc217/argon", "abc", 0o100755);
        if (include_payload and extra_payload) try appendStored(&archive, &central, "payload/common/system/extra", "x", 0o100644);
        const central_offset = archive.items.len;
        try archive.appendSlice(std.testing.allocator, central.items);
        var end: [22]u8 = @splat(0);
        @memcpy(end[0..4], "PK\x05\x06");
        const entry_count: u16 = if (!include_payload) 1 else if (extra_payload) 3 else 2;
        std.mem.writeInt(u16, end[8..10], entry_count, .little);
        std.mem.writeInt(u16, end[10..12], entry_count, .little);
        std.mem.writeInt(u32, end[12..16], @intCast(central.items.len), .little);
        std.mem.writeInt(u32, end[16..20], @intCast(central_offset), .little);
        try archive.appendSlice(std.testing.allocator, &end);
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "argon.zip", .data = archive.items });
        return .{ .tmp = tmp };
    }

    fn open(self: *ArchiveFixture) !zip.Archive {
        const input = try self.tmp.dir.openFile(std.testing.io, "argon.zip", .{});
        return zip.Archive.open(std.testing.allocator, std.testing.io, input);
    }

    fn deinit(self: *ArchiveFixture) void {
        self.tmp.cleanup();
    }
};

fn expectManifestError(text: []const u8, expected: anyerror) !void {
    var manifest = validateFixture(text, null) catch |err| {
        try std.testing.expectEqual(expected, err);
        return;
    };
    manifest.deinit(std.testing.allocator);
    return error.TestUnexpectedResult;
}

fn expectParserError(text: []const u8, expected: anyerror) !void {
    try std.testing.expectError(expected, parseManifest(std.testing.allocator, text));
}

fn expectValidationError(text: []const u8, current_version: ?Version, expected: anyerror) !void {
    var fixture = try ArchiveFixture.init(text, false);
    defer fixture.deinit();
    var archive = try fixture.open();
    defer archive.deinit();
    const updater_version = try Version.parse("1.0.0");
    try std.testing.expectError(expected, validateArchive(
        std.testing.allocator,
        std.testing.io,
        &archive,
        "flip",
        updater_version,
        current_version,
    ));
}

fn validateFixture(text: []const u8, current_version: ?Version) !Manifest {
    var fixture = try ArchiveFixture.init(text, false);
    defer fixture.deinit();
    var archive = try fixture.open();
    defer archive.deinit();
    const updater_version = try Version.parse("1.0.0");
    return validateArchive(std.testing.allocator, std.testing.io, &archive, "flip", updater_version, current_version);
}

fn expectValidArchive(text: []const u8) !void {
    var manifest = try validateFixture(text, null);
    defer manifest.deinit(std.testing.allocator);
}

test "manifest parses scalar fields and file records" {
    var manifest = try parseManifest(std.testing.allocator, validManifestText);
    defer manifest.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 1), manifest.format);
    try std.testing.expectEqualStrings("flip", manifest.target);
    try std.testing.expectEqual(@as(usize, 1), manifest.files.len);
}

test "format 2 manifest lists runtime profiles without a device target" {
    const text = "format = 2\nversion = \"1.2.3\"\nprofiles = [\"armv7-neon-gnueabihf-glibc217\"]\nminimum_updater = \"1.0.0\"\n";
    var parsed = try parseManifest(std.testing.allocator, text);
    defer parsed.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 2), parsed.format);
    try std.testing.expectEqual(@as(usize, 1), parsed.profiles.len);
    try std.testing.expectEqualStrings("armv7-neon-gnueabihf-glibc217", parsed.profiles[0]);
}

test "manifest rejects missing required fields and duplicate records" {
    try expectManifestError(missingVersionText, error.MissingField);
    try expectManifestError(duplicatePathText, error.DuplicateFile);
}

test "manifest rejects duplicate keys and malformed versions" {
    try expectParserError(duplicateFormatText, error.DuplicateField);
    try expectParserError(malformedFieldText, error.InvalidField);
}

test "manifest rejects unsupported format target and updater floor" {
    try expectManifestError(unsupportedFormatText, error.UnsupportedFormat);
    try expectManifestError(otherTargetText, error.TargetMismatch);
    try expectManifestError(newerUpdaterFloorText, error.UpdaterTooOld);
}

test "manifest rejects equal and older installed versions" {
    const equal = try Version.parse("1.2.3");
    const older = try Version.parse("1.3.0");
    try expectValidationError(validManifestText, equal, error.NotNewer);
    try expectValidationError(validManifestText, older, error.NotNewer);
}

test "manifest accepts any compatible version for initial install" {
    var manifest = try validateFixture(validManifestText, null);
    defer manifest.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 1), manifest.version.major);
    try std.testing.expectEqual(@as(u32, 2), manifest.version.minor);
    try std.testing.expectEqual(@as(u32, 3), manifest.version.patch);
}

test "manifest validates payload set sizes modes and sha256 hashes" {
    try expectValidArchive(validManifestText);
    try expectValidationError(wrongSizeText, null, error.SizeMismatch);
    try expectValidationError(wrongModeText, null, error.ModeMismatch);
    try expectValidationError(wrongHashText, null, error.HashMismatch);
}

test "manifest rejects user data and undeclared payload entries" {
    try expectManifestError(userDataRecordText, error.UnsafePath);
    var fixture = try ArchiveFixture.init(extraPayloadArchiveText, true);
    defer fixture.deinit();
    var archive = try fixture.open();
    defer archive.deinit();
    const updater_version = try Version.parse("1.0.0");
    try std.testing.expectError(error.UnexpectedPayload, validateArchive(
        std.testing.allocator,
        std.testing.io,
        &archive,
        "flip",
        updater_version,
        null,
    ));
}

test "manifest rejects a declared payload that is absent from the archive" {
    var fixture = try ArchiveFixture.withoutPayload(validManifestText);
    defer fixture.deinit();
    var archive = try fixture.open();
    defer archive.deinit();
    const updater_version = try Version.parse("1.0.0");
    try std.testing.expectError(error.MissingPayload, validateArchive(
        std.testing.allocator,
        std.testing.io,
        &archive,
        "flip",
        updater_version,
        null,
    ));
}

fn appendStored(archive: *std.ArrayList(u8), central: *std.ArrayList(u8), name: []const u8, data: []const u8, mode: u32) !void {
    const local_offset = archive.items.len;
    var local: [30]u8 = @splat(0);
    @memcpy(local[0..4], "PK\x03\x04");
    std.mem.writeInt(u16, local[4..6], 20, .little);
    std.mem.writeInt(u16, local[8..10], 0, .little);
    std.mem.writeInt(u32, local[14..18], std.hash.Crc32.hash(data), .little);
    std.mem.writeInt(u32, local[18..22], @intCast(data.len), .little);
    std.mem.writeInt(u32, local[22..26], @intCast(data.len), .little);
    std.mem.writeInt(u16, local[26..28], @intCast(name.len), .little);
    try archive.appendSlice(std.testing.allocator, &local);
    try archive.appendSlice(std.testing.allocator, name);
    try archive.appendSlice(std.testing.allocator, data);

    var central_header: [46]u8 = @splat(0);
    @memcpy(central_header[0..4], "PK\x01\x02");
    std.mem.writeInt(u16, central_header[4..6], 20, .little);
    std.mem.writeInt(u16, central_header[6..8], 20, .little);
    std.mem.writeInt(u32, central_header[16..20], std.hash.Crc32.hash(data), .little);
    std.mem.writeInt(u32, central_header[20..24], @intCast(data.len), .little);
    std.mem.writeInt(u32, central_header[24..28], @intCast(data.len), .little);
    std.mem.writeInt(u16, central_header[28..30], @intCast(name.len), .little);
    std.mem.writeInt(u32, central_header[38..42], mode << 16, .little);
    std.mem.writeInt(u32, central_header[42..46], @intCast(local_offset), .little);
    try central.appendSlice(std.testing.allocator, &central_header);
    try central.appendSlice(std.testing.allocator, name);
}

test "image manifest requires exact outer payload coverage and modes" {
    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();
    try text.writer.writeAll("format = 3\nversion = \"1.2.3\"\nprofiles = [\"armv7-neon-gnueabihf-glibc217\"]\nminimum_updater = \"1.0.0\"\n");
    for ([_][]const u8{
        "runtime.sqfs",           "devices.toml",                                              "boot/00-argon-miyoo-loop.ko", "boot/10-argon-early.ko", "boot/argon-early-start", "boot/argon-supervisor",
        ".tmp_update/runtime.sh", "boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update",
    }) |path| {
        const mode: u32 = if (std.mem.endsWith(u8, path, "/runtime.sh") or std.mem.endsWith(u8, path, "/argon-update") or std.mem.endsWith(u8, path, "/argon-early-start") or std.mem.endsWith(u8, path, "/argon-supervisor")) 493 else 420;
        try text.writer.print("\n[[file]]\npath = \"{s}\"\nsize = 3\nmode = {d}\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n", .{ path, mode });
    }
    var candidate = try subject.parseManifest(std.testing.allocator, text.written());
    defer candidate.deinit(std.testing.allocator);
    try subject.validateImageCoverage(candidate);
    candidate.files[0].mode = 493;
    try std.testing.expectError(error.ModeMismatch, subject.validateImageCoverage(candidate));
    candidate.files[0].mode = 420;
    const all = candidate.files;
    candidate.files = all[1..];
    try std.testing.expectError(error.MissingProfile, subject.validateImageCoverage(candidate));
    candidate.files = all;
    std.testing.allocator.free(candidate.files[0].path);
    candidate.files[0].path = try std.testing.allocator.dupe(u8, "common/system/themes.toml");
    try std.testing.expectError(error.UnexpectedPayload, subject.validateImageCoverage(candidate));
}
