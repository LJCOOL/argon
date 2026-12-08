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
    "format = 5\n" ++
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

const abc_sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
const flip_profile = "armv7-neon-gnueabihf-glibc217";
const next_profile = "aarch64-next-gnu-glibc217";

const ReleaseFile = struct { path: []const u8, mode: u32 };

/// Writes a format 4 manifest whose records all describe the three-byte "abc" payload.
fn releaseManifestText(profiles: []const u8, bootstrap: []const []const u8, files: []const ReleaseFile) ![]u8 {
    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    errdefer text.deinit();
    try text.writer.print("format = 4\nversion = \"1.2.3\"\nprofiles = {s}\nminimum_updater = \"1.1.0\"\nbootstrap = [", .{profiles});
    for (bootstrap, 0..) |path, index| try text.writer.print("{s}\"{s}\"", .{ if (index == 0) "" else ", ", path });
    try text.writer.writeAll("]\n");
    for (files) |file| {
        try text.writer.print("\n[[file]]\npath = \"{s}\"\nsize = 3\nmode = {d}\nsha256 = \"{s}\"\n", .{ file.path, file.mode, abc_sha256 });
    }
    return text.toOwnedSlice();
}

const both_profiles = "[\"" ++ flip_profile ++ "\", \"" ++ next_profile ++ "\"]";

const next_device_bootstrap = [_][]const u8{
    "boot/bootstrap/" ++ flip_profile ++ "/argon-update",
    "boot/bootstrap/" ++ next_profile ++ "/argon-update",
    "boot/argon-supervisor",
    "System/starts/00-argon.sh",
    ".tmp_update/runtime.sh",
    "boot/10-argon-early.ko",
};

const next_device_files = [_]ReleaseFile{
    .{ .path = "runtime.sqfs", .mode = 0o644 },
    .{ .path = "devices.toml", .mode = 0o644 },
    .{ .path = "runtime-extra.sqfs", .mode = 0o644 },
    .{ .path = "boot/bootstrap/" ++ flip_profile ++ "/argon-update", .mode = 0o755 },
    .{ .path = "boot/bootstrap/" ++ next_profile ++ "/argon-update", .mode = 0o755 },
    .{ .path = "boot/argon-supervisor", .mode = 0o755 },
    .{ .path = "System/starts/00-argon.sh", .mode = 0o755 },
    .{ .path = ".tmp_update/runtime.sh", .mode = 0o755 },
    .{ .path = "boot/10-argon-early.ko", .mode = 0o644 },
};

fn parseRelease(profiles: []const u8, bootstrap: []const []const u8, files: []const ReleaseFile) !Manifest {
    const text = try releaseManifestText(profiles, bootstrap, files);
    defer std.testing.allocator.free(text);
    return parseManifest(std.testing.allocator, text);
}

test "format 4 manifest lists bootstrap files in publication order" {
    var candidate = try parseRelease(both_profiles, &next_device_bootstrap, &next_device_files);
    defer candidate.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 4), candidate.format);
    try std.testing.expectEqual(next_device_bootstrap.len, candidate.bootstrap.len);
    for (next_device_bootstrap, candidate.bootstrap) |expected, actual| try std.testing.expectEqualStrings(expected, actual);
}

test "release coverage accepts hooks for devices the helper does not know" {
    var candidate = try parseRelease(both_profiles, &next_device_bootstrap, &next_device_files);
    defer candidate.deinit(std.testing.allocator);
    try subject.validateReleaseCoverage(candidate, flip_profile);
}

const brick_profile = "aarch64-gnu-glibc217";

/// Mirrors the shipped format 4 bootstrap list, XU files included.
const xu_release_files = [_]ReleaseFile{
    .{ .path = "boot/bootstrap/" ++ flip_profile ++ "/argon-update", .mode = 0o755 },
    .{ .path = "boot/bootstrap/" ++ brick_profile ++ "/argon-update", .mode = 0o755 },
    .{ .path = "boot/argon-supervisor", .mode = 0o755 },
    .{ .path = "boot/argon-early-start", .mode = 0o755 },
    .{ .path = "boot/argon-xu-init", .mode = 0o755 },
    .{ .path = "boot/argon-xu-start", .mode = 0o755 },
    .{ .path = "boot/xu/post-sysroot.sh", .mode = 0o644 },
    .{ .path = "boot/xu/argon-xu-probe.sh", .mode = 0o755 },
    .{ .path = "ports/Install Argon.sh", .mode = 0o755 },
    .{ .path = "boot/00-argon-miyoo-loop.ko", .mode = 0o644 },
    .{ .path = ".tmp_update/runtime.sh", .mode = 0o755 },
    .{ .path = "System/starts/00-argon.sh", .mode = 0o755 },
    .{ .path = "boot/10-argon-early.ko", .mode = 0o644 },
};

test "format 4 release with XU bootstrap files passes validateReleaseCoverage for the brick profile" {
    var bootstrap: [xu_release_files.len][]const u8 = undefined;
    for (xu_release_files, &bootstrap) |file, *path| path.* = file.path;
    const files = [_]ReleaseFile{
        .{ .path = "runtime.sqfs", .mode = 0o644 },
        .{ .path = "devices.toml", .mode = 0o644 },
    } ++ xu_release_files;
    var candidate = try parseRelease("[\"" ++ flip_profile ++ "\", \"" ++ brick_profile ++ "\"]", &bootstrap, &files);
    defer candidate.deinit(std.testing.allocator);
    try subject.validateReleaseCoverage(candidate, brick_profile);
}

test "release coverage requires the running device's profile and helper" {
    var other_only = try parseRelease("[\"" ++ next_profile ++ "\"]", &next_device_bootstrap, &next_device_files);
    defer other_only.deinit(std.testing.allocator);
    try std.testing.expectError(error.MissingProfile, subject.validateReleaseCoverage(other_only, flip_profile));

    var no_helper = try parseRelease(both_profiles, next_device_bootstrap[1..], &next_device_files);
    defer no_helper.deinit(std.testing.allocator);
    try std.testing.expectError(error.MissingProfile, subject.validateReleaseCoverage(no_helper, flip_profile));
    var no_helper_record = try parseRelease(both_profiles, next_device_bootstrap[1..], &(next_device_files[0..3].* ++ next_device_files[4..].*));
    defer no_helper_record.deinit(std.testing.allocator);
    try std.testing.expectError(error.MissingProfile, subject.validateReleaseCoverage(no_helper_record, flip_profile));
}

test "release coverage requires the runtime image and device registry" {
    for ([_]usize{ 0, 1 }) |missing| {
        var files: [next_device_files.len - 1]ReleaseFile = undefined;
        var count: usize = 0;
        for (next_device_files, 0..) |file, index| if (index != missing) {
            files[count] = file;
            count += 1;
        };
        var candidate = try parseRelease(both_profiles, &next_device_bootstrap, &files);
        defer candidate.deinit(std.testing.allocator);
        try std.testing.expectError(error.MissingProfile, subject.validateReleaseCoverage(candidate, flip_profile));
    }
}

test "release coverage keeps undeclared files inside the release root" {
    var candidate = try parseRelease(both_profiles, &next_device_bootstrap, &(next_device_files ++ [_]ReleaseFile{.{ .path = "common/extra", .mode = 0o644 }}));
    defer candidate.deinit(std.testing.allocator);
    try std.testing.expectError(error.UnexpectedPayload, subject.validateReleaseCoverage(candidate, flip_profile));
}

test "release coverage requires a record for every bootstrap file" {
    var candidate = try parseRelease(both_profiles, &(next_device_bootstrap ++ [_][]const u8{"boot/extra"}), &next_device_files);
    defer candidate.deinit(std.testing.allocator);
    try std.testing.expectError(error.MissingPayload, subject.validateReleaseCoverage(candidate, flip_profile));
}

test "release coverage allows only regular file modes" {
    var files = next_device_files;
    files[6].mode = 0o777;
    var candidate = try parseRelease(both_profiles, &next_device_bootstrap, &files);
    defer candidate.deinit(std.testing.allocator);
    try std.testing.expectError(error.ModeMismatch, subject.validateReleaseCoverage(candidate, flip_profile));
}

test "format 4 refuses user data and updater state paths" {
    for ([_][]const u8{ "Saves/game.sav", "saves/game.sav", "ROMS/x", ".updates/active-version", ".argon/releases/x", "argon.zip", ".bootstrap-order" }) |path| {
        const files = next_device_files ++ [_]ReleaseFile{.{ .path = path, .mode = 0o755 }};
        try std.testing.expectError(error.UnsafePath, parseRelease(both_profiles, &(next_device_bootstrap ++ [_][]const u8{path}), &files));
    }
}

test "earlier formats keep their fixed payload paths" {
    const text = "format = 3\nversion = \"1.2.3\"\nprofiles = [\"" ++ flip_profile ++ "\"]\nminimum_updater = \"1.0.0\"\n\n" ++
        "[[file]]\npath = \"System/starts/00-argon.sh\"\nsize = 3\nmode = 493\nsha256 = \"" ++ abc_sha256 ++ "\"\n";
    try expectParserError(text, error.UnsafePath);
}

test "bootstrap list belongs to format 4 only" {
    const text = "format = 3\nversion = \"1.2.3\"\nprofiles = [\"" ++ flip_profile ++ "\"]\nminimum_updater = \"1.0.0\"\nbootstrap = [\"boot/argon-supervisor\"]\n";
    try expectParserError(text, error.InvalidField);
    const missing = "format = 4\nversion = \"1.2.3\"\nprofiles = [\"" ++ flip_profile ++ "\"]\nminimum_updater = \"1.1.0\"\n";
    try expectParserError(missing, error.MissingField);
}

test "device registry must name the running device's profile" {
    const both = "[flip]\nprofile = \"" ++ flip_profile ++ "\"\n\n[next]\nprofile = \"" ++ next_profile ++ "\"\n";
    try subject.validateRegistryProfile(both, flip_profile);
    try subject.validateRegistryProfile(both, next_profile);
    try std.testing.expectError(error.InvalidDeviceRegistry, subject.validateRegistryProfile("[next]\nprofile = \"" ++ next_profile ++ "\"\n", flip_profile));
}
