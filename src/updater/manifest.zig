//! Parses unsigned update manifests and validates their release payloads.

const std = @import("std");
const paths = @import("paths.zig");

/// Lists the bootstrap files required by every image release.
pub const bootstrap_files = paths.bootstrap_files;

/// Returns the required permissions for a bootstrap payload.
pub const bootstrapMode = paths.bootstrapMode;
/// Exposes the release version contract used by manifest fields and package tools.
pub const Version = @import("version.zig").Version;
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
    MissingProfile,
    InvalidDeviceRegistry,
    MissingCore,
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
    /// Lists the runtime profiles included in a release.
    profiles: [][]u8,
    /// Stores the minimum updater version accepted by the release.
    minimum_updater: Version,
    /// Lists format 4 card-root files in publication order; empty for earlier formats.
    bootstrap: [][]u8,
    /// Stores all release-owned payload records.
    files: []FileRecord,

    /// Releases every string and record owned by the manifest.
    pub fn deinit(self: *Manifest, allocator: std.mem.Allocator) void {
        allocator.free(self.target);
        for (self.profiles) |profile| allocator.free(profile);
        allocator.free(self.profiles);
        for (self.bootstrap) |path| allocator.free(path);
        allocator.free(self.bootstrap);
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
        .profiles = &.{},
        .minimum_updater = undefined,
        .bootstrap = &.{},
        .files = &.{},
    };
    errdefer manifest.deinit(allocator);

    var files: std.ArrayList(FileRecord) = .empty;
    defer files.deinit(allocator);

    var has_format = false;
    var has_version = false;
    var has_target = false;
    var has_profiles = false;
    var has_minimum_updater = false;
    var has_bootstrap = false;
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
                if (manifest.format < 1 or manifest.format > 4) return error.UnsupportedFormat;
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
            } else if (std.mem.eql(u8, assignment.key, "profiles")) {
                if (has_profiles) return error.DuplicateField;
                manifest.profiles = try parseProfiles(allocator, assignment.value);
                has_profiles = true;
            } else if (std.mem.eql(u8, assignment.key, "minimum_updater")) {
                if (has_minimum_updater) return error.DuplicateField;
                const value = try parseString(allocator, assignment.value);
                errdefer allocator.free(value);
                manifest.minimum_updater = Version.parse(value) catch return error.InvalidField;
                allocator.free(value);
                has_minimum_updater = true;
            } else if (std.mem.eql(u8, assignment.key, "bootstrap")) {
                if (has_bootstrap) return error.DuplicateField;
                manifest.bootstrap = try parseBootstrap(allocator, assignment.value);
                has_bootstrap = true;
            } else {
                return error.InvalidField;
            }
        }
    }

    if (current) |record| {
        try appendRecord(allocator, &files, record);
        current = null;
    }
    if (!has_format or !has_version or !has_minimum_updater) return error.MissingField;
    if (manifest.format == 1 and !has_target) return error.MissingField;
    if (manifest.format >= 2 and (!has_profiles or has_target)) return error.InvalidField;
    if ((manifest.format == 4) != has_bootstrap) return if (has_bootstrap) error.InvalidField else error.MissingField;
    if (manifest.format != 4) {
        for (files.items) |record| if (!paths.isAllowedPayloadPath(record.path)) return error.UnsafePath;
    }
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

    if (manifest.format == 1 and !std.mem.eql(u8, manifest.target, target)) return error.TargetMismatch;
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
    if (manifest.format == 2) {
        try validateProfileCoverage(manifest);
        const registry_entry = archive.find("payload/devices.toml") orelse return error.MissingProfile;
        var registry_bytes: std.Io.Writer.Allocating = .init(allocator);
        defer registry_bytes.deinit();
        try archive.copyEntry(io, registry_entry, &registry_bytes.writer);
        try validateFlipRegistry(registry_bytes.written());
        try validateCoreMappings(allocator, io, archive, manifest);
    }
    if (manifest.format == 3) {
        try validateImageCoverage(manifest);
        const entry = archive.find("payload/devices.toml") orelse return error.MissingProfile;
        var registry: std.Io.Writer.Allocating = .init(allocator);
        defer registry.deinit();
        try archive.copyEntry(io, entry, &registry.writer);
        try validateFlipRegistry(registry.written());
    }
    return manifest;
}

/// Requires the complete Mini Flip image payload and excludes loose runtime files.
pub fn validateImageCoverage(candidate: Manifest) !void {
    if (candidate.profiles.len != 1 or !std.mem.eql(u8, candidate.profiles[0], paths.flip_profile_id)) return error.MissingProfile;
    const required = [_][]const u8{ "runtime.sqfs", "devices.toml" } ++ bootstrap_files;
    for (candidate.files) |record| {
        var allowed = false;
        for (required) |path| if (std.mem.eql(u8, path, record.path)) {
            allowed = true;
            break;
        };
        if (!allowed) return error.UnexpectedPayload;
    }
    for (required) |path| {
        const record = findRecord(candidate.files, path) orelse return error.MissingProfile;
        const mode: u32 = if (std.mem.eql(u8, path, "runtime.sqfs") or std.mem.eql(u8, path, "devices.toml")) 0o644 else bootstrapMode(path);
        if (record.mode != mode) return error.ModeMismatch;
        if (record.size == 0) return error.SizeMismatch;
    }
}

/// Checks a format 4 release against the profile of the device running this helper.
///
/// The release names its own card-root bootstrap files, so hooks for devices this helper has
/// never heard of install without another updater release. Everything else stays in the
/// release directory as a top-level file.
pub fn validateReleaseCoverage(candidate: Manifest, own_profile: []const u8) !void {
    if (!containsString(candidate.profiles, own_profile)) return error.MissingProfile;
    var helper_buf: [256]u8 = undefined;
    const helper = std.fmt.bufPrint(&helper_buf, "boot/bootstrap/{s}/argon-update", .{own_profile}) catch return error.MissingProfile;
    if (!containsString(candidate.bootstrap, helper) or findRecord(candidate.files, helper) == null) return error.MissingProfile;
    for ([_][]const u8{ "runtime.sqfs", "devices.toml" }) |path| {
        const record = findRecord(candidate.files, path) orelse return error.MissingProfile;
        if (record.mode != 0o644) return error.ModeMismatch;
        if (record.size == 0) return error.SizeMismatch;
    }
    for (candidate.bootstrap) |path| {
        const record = findRecord(candidate.files, path) orelse return error.MissingPayload;
        if (record.mode != 0o644 and record.mode != 0o755) return error.ModeMismatch;
        if (record.size == 0) return error.SizeMismatch;
    }
    for (candidate.files) |record| {
        if (containsString(candidate.bootstrap, record.path)) continue;
        if (std.mem.indexOfScalar(u8, record.path, '/') != null) return error.UnexpectedPayload;
        if (record.mode != 0o644) return error.ModeMismatch;
    }
}

/// Requires a device registry section that maps some device to `profile`.
pub fn validateRegistryProfile(bytes: []const u8, profile: []const u8) !void {
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0 or line[0] == '[') continue;
        const assignment = splitAssignment(line) catch return error.InvalidDeviceRegistry;
        if (!std.mem.eql(u8, assignment.key, "profile")) continue;
        const value = assignment.value;
        if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"' and std.mem.eql(u8, value[1 .. value.len - 1], profile)) return;
    }
    return error.InvalidDeviceRegistry;
}

fn containsString(list: []const []u8, wanted: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, wanted)) return true;
    return false;
}

fn parseBootstrap(allocator: std.mem.Allocator, value: []const u8) ![][]u8 {
    if (value.len < 2 or value[0] != '[' or value[value.len - 1] != ']') return error.InvalidField;
    var result: std.ArrayList([]u8) = .empty;
    errdefer {
        for (result.items) |path| allocator.free(path);
        result.deinit(allocator);
    }
    var parts = std.mem.splitScalar(u8, value[1 .. value.len - 1], ',');
    while (parts.next()) |part| {
        const path = try parseString(allocator, std.mem.trim(u8, part, " \t"));
        errdefer allocator.free(path);
        if (!paths.isSafePayloadPath(path)) return error.UnsafePath;
        for (result.items) |existing| if (std.mem.eql(u8, existing, path)) return error.DuplicateField;
        try result.append(allocator, path);
    }
    if (result.items.len == 0) return error.InvalidField;
    return result.toOwnedSlice(allocator);
}

/// Returns the default libretro core named by one system metadata file.
pub fn coreNameFromSystem(bytes: []const u8) ![]const u8 {
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '[') break;
        const assignment = splitAssignment(line) catch return error.InvalidField;
        if (!std.mem.eql(u8, assignment.key, "core")) continue;
        const value = assignment.value;
        if (value.len < 3 or value[0] != '"' or value[value.len - 1] != '"') return error.InvalidField;
        const core = value[1 .. value.len - 1];
        if (core.len > 80) return error.InvalidField;
        for (core) |char| {
            if (!std.ascii.isAlphanumeric(char) and char != '_') return error.InvalidField;
        }
        return core;
    }
    return error.MissingCore;
}

fn validateCoreMappings(allocator: std.mem.Allocator, io: std.Io, archive: *const zip.Archive, candidate: Manifest) !void {
    for (candidate.files) |record| {
        if (!std.mem.startsWith(u8, record.path, "common/systems/") or !std.mem.endsWith(u8, record.path, "/system.toml")) continue;
        const entry_name = try std.fmt.allocPrint(allocator, "payload/{s}", .{record.path});
        defer allocator.free(entry_name);
        const entry = archive.find(entry_name) orelse return error.MissingPayload;
        var metadata: std.Io.Writer.Allocating = .init(allocator);
        defer metadata.deinit();
        try archive.copyEntry(io, entry, &metadata.writer);
        const core = try coreNameFromSystem(metadata.written());
        var lower_buf: [80]u8 = undefined;
        for (core, 0..) |char, index| lower_buf[index] = std.ascii.toLower(char);
        var buf: [256]u8 = undefined;
        for (candidate.profiles) |profile| {
            const core_path = try std.fmt.bufPrint(&buf, "profiles/{s}/cores/{s}_libretro.so", .{ profile, lower_buf[0..core.len] });
            if (findRecord(candidate.files, core_path) == null) return error.MissingCore;
        }
    }
}

/// Checks the first release's Mini Flip mapping before native code runs.
pub fn validateFlipRegistry(bytes: []const u8) !void {
    var in_flip = false;
    var found = false;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '[') {
            in_flip = std.mem.eql(u8, line, "[flip]");
            continue;
        }
        if (!in_flip) continue;
        const assignment = splitAssignment(line) catch return error.InvalidDeviceRegistry;
        if (std.mem.eql(u8, assignment.key, "profile")) {
            if (found or !std.mem.eql(u8, assignment.value, "\"armv7-neon-gnueabihf-glibc217\"")) return error.InvalidDeviceRegistry;
            found = true;
        }
    }
    if (!found) return error.InvalidDeviceRegistry;
}

fn parseProfiles(allocator: std.mem.Allocator, value: []const u8) ![][]u8 {
    if (value.len < 3 or value[0] != '[' or value[value.len - 1] != ']') return error.InvalidField;
    var result: std.ArrayList([]u8) = .empty;
    errdefer {
        for (result.items) |profile| allocator.free(profile);
        result.deinit(allocator);
    }
    var parts = std.mem.splitScalar(u8, value[1 .. value.len - 1], ',');
    while (parts.next()) |part| {
        const profile = try parseString(allocator, std.mem.trim(u8, part, " \t"));
        errdefer allocator.free(profile);
        if (profile.len == 0) return error.InvalidField;
        for (profile) |char| {
            if (!std.ascii.isAlphanumeric(char) and char != '-' and char != '_') return error.InvalidField;
        }
        for (result.items) |existing| if (std.mem.eql(u8, existing, profile)) return error.DuplicateField;
        try result.append(allocator, profile);
    }
    if (result.items.len == 0) return error.InvalidField;
    return result.toOwnedSlice(allocator);
}

fn validateProfileCoverage(candidate: Manifest) !void {
    if (findRecord(candidate.files, "devices.toml") == null or findRecord(candidate.files, ".tmp_update/updater") == null) return error.MissingProfile;
    var has_flip = false;
    for (candidate.profiles) |profile| {
        if (std.mem.eql(u8, profile, paths.flip_profile_id)) has_flip = true;
        var buf: [256]u8 = undefined;
        for ([_][]const u8{ "argon", "argon-update" }) |name| {
            const path = try std.fmt.bufPrint(&buf, "profiles/{s}/{s}", .{ profile, name });
            if (findRecord(candidate.files, path) == null) return error.MissingProfile;
        }
        const helper = try std.fmt.bufPrint(&buf, ".tmp_update/bootstrap/{s}/argon-update", .{profile});
        if (findRecord(candidate.files, helper) == null) return error.MissingProfile;
    }
    if (!has_flip) return error.MissingProfile;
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
        if (!paths.isSafePayloadPath(record.record.path)) return error.UnsafePath;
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const zip = ModuleTestOwner.zip;
} else struct {};
