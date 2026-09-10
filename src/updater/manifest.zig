//! Parses unsigned update manifests and validates their release payloads.

const std = @import("std");
const paths = @import("paths.zig");
const Version = @import("version.zig").Version;
const zip = @import("zip.zig");

/// Reports malformed manifests and release-candidate validation failures.
pub const Error = error{
    MissingField,
    DuplicateField,
    InvalidField,
    UnsupportedFormat,
    TargetMismatch,
    UpdaterTooOld,
    NotNewer,
    DuplicateFile,
    UnsafePath,
    MissingManifest,
    MissingPayload,
    UnexpectedPayload,
    SizeMismatch,
    ModeMismatch,
    HashMismatch,
};

/// Stores one release-owned payload record with its activation metadata.
pub const FileRecord = struct {
    /// Stores the relative release-owned path without the archive wrapper.
    path: []u8,
    /// Stores the exact uncompressed payload byte count.
    size: u64,
    /// Stores the Unix permission bits required after activation.
    mode: u32,
    /// Stores the expected SHA-256 digest of the uncompressed payload.
    sha256: [32]u8,
};

/// Stores allocator-owned metadata parsed from one update manifest.
pub const Manifest = struct {
    /// Stores the supported manifest format number.
    format: u16,
    /// Stores the candidate release version.
    version: Version,
    /// Stores the target device name.
    target: []u8,
    /// Stores the minimum updater version accepted by the release.
    minimum_updater: Version,
    /// Stores all release-owned payload records.
    files: []FileRecord,

    /// Releases every string and record owned by the manifest.
    pub fn deinit(self: *Manifest, allocator: std.mem.Allocator) void {
        allocator.free(self.target);
        for (self.files) |file| allocator.free(file.path);
        allocator.free(self.files);
        self.* = undefined;
    }
};

const ParsedRecord = struct {
    record: FileRecord,
    has_path: bool = false,
    has_size: bool = false,
    has_mode: bool = false,
    has_sha256: bool = false,
};

/// Parses the restricted manifest format into allocator-owned values.
pub fn parseManifest(allocator: std.mem.Allocator, bytes: []const u8) !Manifest {
    var manifest = Manifest{
        .format = 0,
        .version = undefined,
        .target = &.{},
        .minimum_updater = undefined,
        .files = &.{},
    };
    errdefer manifest.deinit(allocator);

    var files: std.ArrayList(FileRecord) = .empty;
    defer files.deinit(allocator);

    var has_format = false;
    var has_version = false;
    var has_target = false;
    var has_minimum_updater = false;
    var current: ?ParsedRecord = null;
    errdefer {
        for (files.items) |record| allocator.free(record.path);
        if (current) |record| {
            if (record.record.path.len != 0) allocator.free(record.record.path);
        }
    }

    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, stripComment(raw_line), " \t\r");
        if (line.len == 0) continue;

        if (std.mem.eql(u8, line, "[[file]]")) {
            if (current) |record| {
                try appendRecord(allocator, &files, record);
                current = null;
            }
            current = .{ .record = .{
                .path = &.{},
                .size = 0,
                .mode = 0,
                .sha256 = [_]u8{0} ** 32,
            } };
            continue;
        }
        if (line[0] == '[') return error.InvalidField;

        const assignment = try splitAssignment(line);
        if (current) |*record| {
            try parseRecordField(allocator, record, assignment.key, assignment.value);
        } else {
            if (std.mem.eql(u8, assignment.key, "format")) {
                if (has_format) return error.DuplicateField;
                manifest.format = try parseDecimal(u16, assignment.value);
                has_format = true;
                if (manifest.format != 1) return error.UnsupportedFormat;
            } else if (std.mem.eql(u8, assignment.key, "version")) {
                if (has_version) return error.DuplicateField;
                const value = try parseString(allocator, assignment.value);
                errdefer allocator.free(value);
                manifest.version = Version.parse(value) catch return error.InvalidField;
                allocator.free(value);
                has_version = true;
            } else if (std.mem.eql(u8, assignment.key, "target")) {
                if (has_target) return error.DuplicateField;
                manifest.target = try parseString(allocator, assignment.value);
                has_target = true;
            } else if (std.mem.eql(u8, assignment.key, "minimum_updater")) {
                if (has_minimum_updater) return error.DuplicateField;
                const value = try parseString(allocator, assignment.value);
                errdefer allocator.free(value);
                manifest.minimum_updater = Version.parse(value) catch return error.InvalidField;
                allocator.free(value);
                has_minimum_updater = true;
            } else {
                return error.InvalidField;
            }
        }
    }

    if (current) |record| {
        try appendRecord(allocator, &files, record);
        current = null;
    }
    if (!has_format or !has_version or !has_target or !has_minimum_updater) return error.MissingField;
    manifest.files = try files.toOwnedSlice(allocator);
    return manifest;
}

/// Validates metadata and streams every archive payload through SHA-256.
pub fn validateArchive(
    allocator: std.mem.Allocator,
    io: std.Io,
    archive: *const zip.Archive,
    target: []const u8,
    updater_version: Version,
    current_version: ?Version,
) !Manifest {
    const manifest_entry = archive.find("manifest.toml") orelse return error.MissingManifest;
    var manifest_writer: std.Io.Writer.Allocating = .init(allocator);
    defer manifest_writer.deinit();
    try archive.copyEntry(io, manifest_entry, &manifest_writer.writer);
    const manifest_bytes = try manifest_writer.toOwnedSlice();
    defer allocator.free(manifest_bytes);

    var manifest = try parseManifest(allocator, manifest_bytes);
    errdefer manifest.deinit(allocator);

    if (!std.mem.eql(u8, manifest.target, target)) return error.TargetMismatch;
    if (manifest.minimum_updater.compare(updater_version) == .gt) return error.UpdaterTooOld;
    if (current_version) |installed| {
        if (manifest.version.compare(installed) != .gt) return error.NotNewer;
    }

    for (archive.entries) |entry| {
        if (std.mem.eql(u8, entry.name, "manifest.toml")) continue;
        if (!std.mem.startsWith(u8, entry.name, "payload/")) return error.UnexpectedPayload;
        const path = entry.name["payload/".len..];
        const record = findRecord(manifest.files, path) orelse return error.UnexpectedPayload;
        var sink = HashSink.init();
        try archive.copyEntry(io, entry, &sink.writer);
        if (sink.count != record.size or sink.count != entry.uncompressed_size) return error.SizeMismatch;
        if (entry.mode != record.mode) return error.ModeMismatch;
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        sink.hasher.final(&digest);
        if (!std.mem.eql(u8, &digest, &record.sha256)) return error.HashMismatch;
    }

    for (manifest.files) |record| {
        if (!hasPayloadEntry(archive, record.path)) return error.MissingPayload;
    }
    return manifest;
}

fn appendRecord(allocator: std.mem.Allocator, files: *std.ArrayList(FileRecord), parsed: ParsedRecord) !void {
    if (!parsed.has_path or !parsed.has_size or !parsed.has_mode or !parsed.has_sha256) return error.MissingField;
    for (files.items) |existing| {
        if (std.mem.eql(u8, existing.path, parsed.record.path)) return error.DuplicateFile;
    }
    try files.append(allocator, parsed.record);
}

fn parseRecordField(allocator: std.mem.Allocator, record: *ParsedRecord, key: []const u8, value: []const u8) !void {
    if (std.mem.eql(u8, key, "path")) {
        if (record.has_path) return error.DuplicateField;
        record.record.path = try parseString(allocator, value);
        if (!paths.isAllowedPayloadPath(record.record.path)) return error.UnsafePath;
        record.has_path = true;
    } else if (std.mem.eql(u8, key, "size")) {
        if (record.has_size) return error.DuplicateField;
        record.record.size = try parseDecimal(u64, value);
        record.has_size = true;
    } else if (std.mem.eql(u8, key, "mode")) {
        if (record.has_mode) return error.DuplicateField;
        record.record.mode = try parseDecimal(u32, value);
        record.has_mode = true;
    } else if (std.mem.eql(u8, key, "sha256")) {
        if (record.has_sha256) return error.DuplicateField;
        const text = try parseString(allocator, value);
        defer allocator.free(text);
        if (text.len != 64) return error.InvalidField;
        for (text) |character| {
            if (!isLowerHex(character)) return error.InvalidField;
        }
        _ = std.fmt.hexToBytes(&record.record.sha256, text) catch return error.InvalidField;
        record.has_sha256 = true;
    } else {
        return error.InvalidField;
    }
}

fn parseDecimal(comptime T: type, value: []const u8) !T {
    if (value.len == 0) return error.InvalidField;
    for (value) |character| {
        if (character < '0' or character > '9') return error.InvalidField;
    }
    return std.fmt.parseInt(T, value, 10) catch return error.InvalidField;
}

fn parseString(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return error.InvalidField;
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(allocator);
    var index: usize = 1;
    while (index < value.len - 1) : (index += 1) {
        if (value[index] == '\\') {
            index += 1;
            if (index >= value.len - 1) return error.InvalidField;
            try result.append(allocator, switch (value[index]) {
                '"' => '"',
                '\\' => '\\',
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                else => return error.InvalidField,
            });
        } else {
            if (value[index] == '\n' or value[index] == '\r' or value[index] < 0x20) return error.InvalidField;
            try result.append(allocator, value[index]);
        }
    }
    return result.toOwnedSlice(allocator);
}

fn splitAssignment(line: []const u8) !struct { key: []const u8, value: []const u8 } {
    var quoted = false;
    var escaped = false;
    var equals: ?usize = null;
    for (line, 0..) |character, index| {
        if (escaped) {
            escaped = false;
            continue;
        }
        if (character == '\\' and quoted) {
            escaped = true;
            continue;
        }
        if (character == '"') quoted = !quoted;
        if (character == '=' and !quoted) {
            if (equals != null) return error.InvalidField;
            equals = index;
        }
    }
    if (quoted or equals == null) return error.InvalidField;
    const index = equals.?;
    const key = std.mem.trim(u8, line[0..index], " \t");
    const value = std.mem.trim(u8, line[index + 1 ..], " \t");
    if (key.len == 0 or value.len == 0) return error.InvalidField;
    return .{ .key = key, .value = value };
}

fn stripComment(line: []const u8) []const u8 {
    var quoted = false;
    var escaped = false;
    for (line, 0..) |character, index| {
        if (escaped) {
            escaped = false;
            continue;
        }
        if (character == '\\' and quoted) {
            escaped = true;
            continue;
        }
        if (character == '"') quoted = !quoted;
        if (character == '#' and !quoted) return line[0..index];
    }
    return line;
}

fn isLowerHex(character: u8) bool {
    return (character >= '0' and character <= '9') or (character >= 'a' and character <= 'f');
}

fn findRecord(files: []const FileRecord, path: []const u8) ?*const FileRecord {
    for (files) |*record| {
        if (std.mem.eql(u8, record.path, path)) return record;
    }
    return null;
}

fn hasPayloadEntry(archive: *const zip.Archive, path: []const u8) bool {
    for (archive.entries) |entry| {
        if (std.mem.startsWith(u8, entry.name, "payload/") and std.mem.eql(u8, entry.name["payload/".len..], path)) {
            return true;
        }
    }
    return false;
}

const HashSink = struct {
    writer: std.Io.Writer,
    hasher: std.crypto.hash.sha2.Sha256,
    count: u64,

    fn init() HashSink {
        return .{
            .writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },
            .hasher = .init(.{}),
            .count = 0,
        };
    }

    fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *HashSink = @alignCast(@fieldParentPtr("writer", writer));
        for (data[0 .. data.len - 1]) |bytes| {
            self.hasher.update(bytes);
            self.count += bytes.len;
        }
        const repeated = data[data.len - 1];
        for (0..splat) |_| {
            self.hasher.update(repeated);
            self.count += repeated.len;
        }
        return std.Io.Writer.countSplat(data, splat);
    }
};

const validManifestText =
    "format = 1\n" ++
    "version = \"1.2.3\"\n" ++
    "target = \"flip\"\n" ++
    "minimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\n" ++
    "path = \".bin/argon\"\n" ++
    "size = 3\n" ++
    "mode = 493\n" ++
    "sha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const missingVersionText =
    "format = 1\n" ++
    "target = \"flip\"\n" ++
    "minimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\n" ++
    "path = \".bin/argon\"\n" ++
    "size = 3\n" ++
    "mode = 493\n" ++
    "sha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const duplicatePathText = validManifestText ++
    "\n[[file]]\n" ++
    "path = \".bin/argon\"\n" ++
    "size = 3\n" ++
    "mode = 493\n" ++
    "sha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";

const formatTwoText =
    "format = 2\n" ++
    "version = \"1.2.3\"\n" ++
    "target = \"flip\"\n" ++
    "minimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \".bin/argon\"\nsize = 3\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";
const otherTargetText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"other\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \".bin/argon\"\nsize = 3\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";
const newerUpdaterFloorText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"9.0.0\"\n\n" ++
    "[[file]]\npath = \".bin/argon\"\nsize = 3\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";
const wrongSizeText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \".bin/argon\"\nsize = 4\nmode = 493\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";
const wrongModeText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \".bin/argon\"\nsize = 3\nmode = 420\nsha256 = \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"\n";
const wrongHashText =
    "format = 1\nversion = \"1.2.3\"\ntarget = \"flip\"\nminimum_updater = \"1.0.0\"\n\n" ++
    "[[file]]\npath = \".bin/argon\"\nsize = 3\nmode = 493\nsha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"\n";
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
        if (include_payload) try appendStored(&archive, &central, "payload/.bin/argon", "abc", 0o100755);
        if (include_payload and extra_payload) try appendStored(&archive, &central, "payload/.system/extra", "x", 0o100644);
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

fn expectValidArchive(text: []const u8, checks: struct { size: bool, mode: bool, sha256: bool }) !void {
    _ = checks;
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

test "manifest rejects missing required fields and duplicate records" {
    try expectManifestError(missingVersionText, error.MissingField);
    try expectManifestError(duplicatePathText, error.DuplicateFile);
}

test "manifest rejects duplicate keys and malformed versions" {
    try expectParserError(duplicateFormatText, error.DuplicateField);
    try expectParserError(malformedFieldText, error.InvalidField);
}

test "manifest rejects unsupported format target and updater floor" {
    try expectManifestError(formatTwoText, error.UnsupportedFormat);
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
    try expectValidArchive(validManifestText, .{ .size = true, .mode = true, .sha256 = true });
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
