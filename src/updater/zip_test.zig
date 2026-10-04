//! Exercises zip behavior and regression cases.

const subject = @import("zip.zig");
const Archive = subject.Archive;
const CompressionMethod = subject.CompressionMethod;
const central_header_size = subject.TestAccess.central_header_size;
const end_record_size = subject.TestAccess.end_record_size;
const local_header_size = subject.TestAccess.local_header_size;
const std = @import("std");

const FixtureKind = enum {
    stored,
    deflate,
    directory,
    encrypted,
    zip64,
    duplicate,
    absolute,
    traversal,
    bad_crc,
    bad_size,
    truncated_directory,
    special,
    logical_duplicate,
    dot_traversal,
    deflate_trailing,
    deflate_truncated,
    deflate_empty,
    deflate_extra_output,
    strong_encryption,
    unsupported_flags,
    unsupported_version,
    repeated_separator,
};

const RejectPhase = enum {
    open,
    copy_entry,
};

const ZipFixture = struct {
    tmp: std.testing.TmpDir,

    fn stored(name: []const u8, data: []const u8) !ZipFixture {
        return init(.stored, name, data);
    }

    fn deflate(name: []const u8, data: []const u8) !ZipFixture {
        return init(.deflate, name, data);
    }

    fn init(kind: FixtureKind, name: []const u8, data: []const u8) !ZipFixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();

        var archive: std.ArrayList(u8) = .empty;
        defer archive.deinit(std.testing.allocator);
        try appendArchive(&archive, kind, name, data);
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "argon.zip", .data = archive.items });
        return .{ .tmp = tmp };
    }

    fn expectEntry(self: *ZipFixture, name: []const u8, expected: []const u8) !void {
        const input = try self.tmp.dir.openFile(std.testing.io, "argon.zip", .{});
        var archive = try Archive.open(std.testing.allocator, std.testing.io, input);
        defer archive.deinit();

        const entry = archive.find(name) orelse return error.TestUnexpectedResult;
        const output = try self.tmp.dir.createFile(std.testing.io, "output", .{});
        defer output.close(std.testing.io);
        var output_buffer: [64]u8 = undefined;
        var output_writer = output.writer(std.testing.io, &output_buffer);
        try archive.copyEntry(std.testing.io, entry, &output_writer.interface);
        try output_writer.end();

        const actual = try self.tmp.dir.readFileAlloc(std.testing.io, "output", std.testing.allocator, std.Io.Limit.limited(1024));
        defer std.testing.allocator.free(actual);
        try std.testing.expectEqualStrings(expected, actual);
    }

    fn expectReject(kind: FixtureKind, phase: RejectPhase, expected: anyerror) !void {
        const name = switch (kind) {
            .absolute => "/.bin/argon",
            .traversal => "../.bin/argon",
            .dot_traversal => "payload/common/system/./theme.dat",
            .repeated_separator => "payload/common/system//theme.dat",
            .directory => "payload/common/system/",
            .special => "payload/common/system/special",
            else => "payload/profiles/armv7-neon-gnueabihf-glibc217/argon",
        };
        const data = if (kind == .deflate_empty) "" else "argon";
        var fixture = try init(kind, name, data);
        defer fixture.deinit();

        const input = try fixture.tmp.dir.openFile(std.testing.io, "argon.zip", .{});
        switch (phase) {
            .open => {
                var archive = Archive.open(std.testing.allocator, std.testing.io, input) catch |err| {
                    try std.testing.expectEqual(expected, err);
                    return;
                };
                archive.deinit();
                return error.TestExpectedError;
            },
            .copy_entry => {
                var archive = try Archive.open(std.testing.allocator, std.testing.io, input);
                defer archive.deinit();

                const entry = archive.find(name) orelse return error.TestUnexpectedResult;
                const output = try fixture.tmp.dir.createFile(std.testing.io, "output", .{});
                defer output.close(std.testing.io);
                var output_buffer: [64]u8 = undefined;
                var output_writer = output.writer(std.testing.io, &output_buffer);
                try std.testing.expectError(expected, archive.copyEntry(std.testing.io, entry, &output_writer.interface));
            },
        }
    }

    fn deinit(self: *ZipFixture) void {
        self.tmp.cleanup();
    }
};

fn appendArchive(archive: *std.ArrayList(u8), kind: FixtureKind, name: []const u8, data: []const u8) !void {
    var central: std.ArrayList(u8) = .empty;
    defer central.deinit(std.testing.allocator);

    const entry_data = if (kind == .directory) "" else data;
    const compression: CompressionMethod = if (kind == .deflate or kind == .deflate_trailing or kind == .deflate_truncated or kind == .deflate_empty or kind == .deflate_extra_output) .deflate else .stored;
    const compressed_data = if (compression == .deflate)
        (switch (kind) {
            .deflate_trailing => "\x2b\xc9\x48\xcd\x4d\x05\x00\xaa",
            .deflate_truncated => "\x2b\xc9\x48\xcd\x4d\x05",
            .deflate_empty => "",
            .deflate_extra_output => "\x4b\x2c\x4a\xcf\xcf\x8b\x00\x00",
            else => "\x2b\xc9\x48\xcd\x4d\x05\x00",
        })
    else
        entry_data;
    const crc32 = std.hash.Crc32.hash(entry_data);
    const central_crc32 = if (kind == .bad_crc) crc32 ^ 1 else crc32;
    const central_uncompressed_size = if (kind == .bad_size) entry_data.len + 1 else entry_data.len;
    const flags: u16 = switch (kind) {
        .encrypted => 1,
        .strong_encryption => 0x0040,
        .unsupported_flags => 2,
        else => 0,
    };
    const version_needed: u16 = if (kind == .unsupported_version) 21 else 20;
    const external_attributes: u32 = if (kind == .special) 0xa0000000 else 0;

    const local_offset = archive.items.len;
    try appendLocal(archive, name, compressed_data, entry_data, compression, crc32, flags, version_needed);
    try appendCentral(&central, name, compressed_data.len, central_uncompressed_size, compression, central_crc32, flags, external_attributes, local_offset, version_needed);

    var entry_count: u16 = 1;
    if (kind == .duplicate or kind == .logical_duplicate) {
        const duplicate_offset = archive.items.len;
        const duplicate_name = if (kind == .logical_duplicate) name[8..] else name;
        try appendLocal(archive, duplicate_name, compressed_data, entry_data, compression, crc32, flags, version_needed);
        try appendCentral(&central, duplicate_name, compressed_data.len, entry_data.len, compression, crc32, flags, external_attributes, duplicate_offset, version_needed);
        entry_count = 2;
    }

    const central_offset = archive.items.len;
    try archive.appendSlice(std.testing.allocator, central.items);
    try appendEnd(archive, entry_count, central.items.len, central_offset);

    if (kind == .encrypted) {
        writeU16(archive.items[local_offset + 6 .. local_offset + 8], 1);
        writeU16(archive.items[central_offset + 8 .. central_offset + 10], 1);
    } else if (kind == .zip64) {
        writeU32(archive.items[central_offset + 24 .. central_offset + 28], std.math.maxInt(u32));
    } else if (kind == .truncated_directory) {
        archive.items.len -= 1;
    }
}

fn appendLocal(archive: *std.ArrayList(u8), name: []const u8, compressed: []const u8, data: []const u8, compression: CompressionMethod, crc32: u32, flags: u16, version_needed: u16) !void {
    var header: [local_header_size]u8 = @splat(0);
    @memcpy(header[0..4], "PK\x03\x04");
    writeU16(header[4..6], version_needed);
    writeU16(header[6..8], flags);
    writeU16(header[8..10], @intFromEnum(compression));
    writeU32(header[14..18], crc32);
    writeU32(header[18..22], @intCast(compressed.len));
    writeU32(header[22..26], @intCast(data.len));
    writeU16(header[26..28], @intCast(name.len));
    try archive.appendSlice(std.testing.allocator, &header);
    try archive.appendSlice(std.testing.allocator, name);
    try archive.appendSlice(std.testing.allocator, compressed);
}

fn appendCentral(central: *std.ArrayList(u8), name: []const u8, compressed_size: usize, uncompressed_size: usize, compression: CompressionMethod, crc32: u32, flags: u16, external_attributes: u32, local_offset: usize, version_needed: u16) !void {
    var header: [central_header_size]u8 = @splat(0);
    @memcpy(header[0..4], "PK\x01\x02");
    writeU16(header[4..6], 20);
    writeU16(header[6..8], version_needed);
    writeU16(header[8..10], flags);
    writeU16(header[10..12], @intFromEnum(compression));
    writeU32(header[16..20], crc32);
    writeU32(header[20..24], @intCast(compressed_size));
    writeU32(header[24..28], @intCast(uncompressed_size));
    writeU16(header[28..30], @intCast(name.len));
    writeU32(header[38..42], external_attributes);
    writeU32(header[42..46], @intCast(local_offset));
    try central.appendSlice(std.testing.allocator, &header);
    try central.appendSlice(std.testing.allocator, name);
}

fn appendEnd(archive: *std.ArrayList(u8), entry_count: u16, central_size: usize, central_offset: usize) !void {
    var end: [end_record_size]u8 = @splat(0);
    @memcpy(end[0..4], "PK\x05\x06");
    writeU16(end[8..10], entry_count);
    writeU16(end[10..12], entry_count);
    writeU32(end[12..16], @intCast(central_size));
    writeU32(end[16..20], @intCast(central_offset));
    try archive.appendSlice(std.testing.allocator, &end);
}

fn writeU16(bytes: []u8, value: u16) void {
    std.mem.writeInt(u16, bytes[0..2], value, .little);
}

fn writeU32(bytes: []u8, value: u32) void {
    std.mem.writeInt(u32, bytes[0..4], value, .little);
}

test "zip opens and streams a stored entry" {
    var fixture = try ZipFixture.stored("payload/profiles/armv7-neon-gnueabihf-glibc217/argon", "argon");
    defer fixture.deinit();
    try fixture.expectEntry("payload/profiles/armv7-neon-gnueabihf-glibc217/argon", "argon");
}

test "zip opens and streams a deflate entry" {
    var fixture = try ZipFixture.deflate("payload/common/system/theme.dat", "theme");
    defer fixture.deinit();
    try fixture.expectEntry("payload/common/system/theme.dat", "theme");
}

test "zip rejects encrypted and zip64 entries" {
    try ZipFixture.expectReject(.encrypted, .open, error.EncryptedEntry);
    try ZipFixture.expectReject(.zip64, .open, error.UnsupportedZip64);
}

test "zip rejects duplicate absolute and traversal names" {
    try ZipFixture.expectReject(.duplicate, .open, error.DuplicateEntry);
    try ZipFixture.expectReject(.absolute, .open, error.UnsafePath);
    try ZipFixture.expectReject(.traversal, .open, error.UnsafePath);
    try ZipFixture.expectReject(.directory, .open, error.SpecialEntry);
    try ZipFixture.expectReject(.special, .open, error.SpecialEntry);
}

test "zip rejects logical duplicate payload aliases" {
    try ZipFixture.expectReject(.logical_duplicate, .open, error.DuplicateEntry);
}

test "zip rejects dot traversal components" {
    try ZipFixture.expectReject(.dot_traversal, .open, error.UnsafePath);
}

test "zip rejects repeated separator components" {
    try ZipFixture.expectReject(.repeated_separator, .open, error.UnsafePath);
}

test "zip rejects deflate trailing compressed bytes" {
    try ZipFixture.expectReject(.deflate_trailing, .copy_entry, error.SizeMismatch);
}

test "zip rejects a truncated deflate stream during copying" {
    try ZipFixture.expectReject(.deflate_truncated, .copy_entry, error.TruncatedArchive);
}

test "zip rejects a zero-byte deflate entry while opening" {
    try ZipFixture.expectReject(.deflate_empty, .open, error.TruncatedArchive);
}

test "zip rejects deflate output beyond the declared size" {
    try ZipFixture.expectReject(.deflate_extra_output, .copy_entry, error.SizeMismatch);
}

test "zip rejects strong encryption unsupported flags and versions" {
    try ZipFixture.expectReject(.strong_encryption, .open, error.EncryptedEntry);
    try ZipFixture.expectReject(.unsupported_flags, .open, error.UnsupportedFlags);
    try ZipFixture.expectReject(.unsupported_version, .open, error.UnsupportedVersion);
}

test "zip rejects CRC and size mismatches" {
    try ZipFixture.expectReject(.bad_crc, .copy_entry, error.CrcMismatch);
    try ZipFixture.expectReject(.bad_size, .copy_entry, error.SizeMismatch);
}

test "zip rejects a truncated central directory" {
    try ZipFixture.expectReject(.truncated_directory, .open, error.TruncatedArchive);
}
