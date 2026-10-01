//! Provides secure streaming access to update ZIP archives.

const std = @import("std");
const fs_compat = @import("fs_compat.zig");
const paths = @import("paths.zig");

const max_name_length = std.fs.max_path_bytes;
const local_header_size = 30;
const central_header_size = 46;
const end_record_size = 22;
const max_comment_length = std.math.maxInt(u16);

/// Reports malformed, unsafe, unsupported, or corrupt archive data.
pub const Error = error{
    TruncatedArchive,
    UnsupportedZip64,
    MultiDiskArchive,
    EncryptedEntry,
    DataDescriptor,
    UnsupportedFlags,
    UnsupportedVersion,
    UnsupportedCompression,
    DuplicateEntry,
    UnsafePath,
    SpecialEntry,
    InvalidEntry,
    CrcMismatch,
    SizeMismatch,
};

/// Identifies an archive entry’s supported compression method.
pub const CompressionMethod = enum(u16) {
    stored = 0,
    deflate = 8,
};

/// Describes one validated regular file; `name` borrows storage owned by its Archive.
pub const Entry = struct {
    /// Stores the Unix permission bits advertised by the archive.
    mode: u32,
    /// Borrows the archive-owned entry name.
    name: []const u8,
    /// Identifies the supported payload compression.
    compression: CompressionMethod,
    /// Stores the archive CRC for uncompressed bytes.
    crc32: u32,
    /// Stores the compressed payload size.
    compressed_size: u64,
    /// Stores the declared uncompressed payload size.
    uncompressed_size: u64,
    /// Stores the local-header byte offset.
    local_header_offset: u64,
    /// Stores the ZIP version required by the entry.
    version_needed: u16,
    /// Stores the entry flags validated during archive opening.
    flags: u16,
    /// Stores the archive modification time.
    modification_time: u16,
    /// Stores the archive modification date.
    modification_date: u16,
};

/// Owns validated entry metadata and the input file; deinit releases names and closes the file.
pub const Archive = struct {
    /// Allocates entry names and metadata.
    allocator: std.mem.Allocator,
    /// Provides filesystem operations for archive reads.
    io: std.Io,
    /// Owns the open archive input file.
    file: std.Io.File,
    /// Owns all validated entries and their names.
    entries: []Entry,

    /// Opens an archive and validates every central-directory entry.
    pub fn open(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File) !Archive {
        const stat = try fs_compat.statFile(file);
        if (stat.kind != .file) return error.InvalidEntry;

        var archive = Archive{
            .allocator = allocator,
            .io = io,
            .file = file,
            .entries = &.{},
        };
        errdefer archive.deinit();

        const end = try findEndRecord(file, io, stat.size);
        if (end.disk_number != 0 or end.central_directory_disk != 0 or
            end.entries_on_disk != end.entries_total)
        {
            return error.MultiDiskArchive;
        }
        if (end.entries_total == std.math.maxInt(u16) or
            end.central_directory_size == std.math.maxInt(u32) or
            end.central_directory_offset == std.math.maxInt(u32))
        {
            return error.UnsupportedZip64;
        }

        const central_start = @as(u64, end.central_directory_offset);
        const central_size = @as(u64, end.central_directory_size);
        const central_end = std.math.add(u64, central_start, central_size) catch return error.TruncatedArchive;
        if (central_end > stat.size or central_end > end.offset) return error.TruncatedArchive;

        var entries: std.ArrayList(Entry) = .empty;
        defer entries.deinit(allocator);
        errdefer for (entries.items) |entry| allocator.free(entry.name);
        var cursor = central_start;
        var index: u64 = 0;
        while (index < end.entries_total) : (index += 1) {
            if (cursor > central_end or central_end - cursor < central_header_size) return error.TruncatedArchive;
            var header: [central_header_size]u8 = undefined;
            try readExact(file, io, &header, cursor);
            if (!std.mem.eql(u8, header[0..4], "PK\x01\x02")) return error.InvalidEntry;

            const version_needed = readU16(header[6..8]);
            const flags = readU16(header[8..10]);
            const method_value = readU16(header[10..12]);
            const modification_time = readU16(header[12..14]);
            const modification_date = readU16(header[14..16]);
            const crc32 = readU32(header[16..20]);
            const compressed_size = readU32(header[20..24]);
            const uncompressed_size = readU32(header[24..28]);
            const name_length = readU16(header[28..30]);
            const extra_length = readU16(header[30..32]);
            const comment_length = readU16(header[32..34]);
            const disk_number = readU16(header[34..36]);
            const external_attributes = readU32(header[38..42]);
            const local_header_offset = readU32(header[42..46]);

            if (disk_number != 0) return error.MultiDiskArchive;
            if ((flags & 0x0041) != 0) return error.EncryptedEntry;
            if ((flags & 0x0008) != 0) return error.DataDescriptor;
            if (version_needed < 10 or version_needed > 20) return error.UnsupportedVersion;
            if ((flags & ~@as(u16, 0x0800)) != 0) return error.UnsupportedFlags;
            const compression: CompressionMethod = switch (method_value) {
                0 => .stored,
                8 => .deflate,
                else => return error.UnsupportedCompression,
            };
            if (compression == .deflate and compressed_size == 0) return error.TruncatedArchive;
            if (compressed_size == std.math.maxInt(u32) or
                uncompressed_size == std.math.maxInt(u32) or
                local_header_offset == std.math.maxInt(u32))
            {
                return error.UnsupportedZip64;
            }
            if (name_length == 0 or name_length > max_name_length) return error.UnsafePath;

            const variable_start = cursor + central_header_size;
            const variable_length = @as(u64, name_length) + extra_length + comment_length;
            const next_cursor = std.math.add(u64, variable_start, variable_length) catch return error.TruncatedArchive;
            if (next_cursor > central_end) return error.TruncatedArchive;

            var name = try allocator.alloc(u8, name_length);
            errdefer allocator.free(name);
            try readExact(file, io, name, variable_start);
            try validateName(name, external_attributes);
            try validateExtraFields(file, io, variable_start + name_length, extra_length);

            const canonical_name = canonicalPayloadPath(name);
            for (entries.items) |existing| {
                if (std.mem.eql(u8, canonicalPayloadPath(existing.name), canonical_name)) return error.DuplicateEntry;
            }

            entries.append(allocator, .{
                .mode = @as(u32, @truncate(external_attributes >> 16)) & 0x0fff,
                .name = name,
                .compression = compression,
                .crc32 = crc32,
                .compressed_size = compressed_size,
                .uncompressed_size = uncompressed_size,
                .local_header_offset = local_header_offset,
                .version_needed = version_needed,
                .flags = flags,
                .modification_time = modification_time,
                .modification_date = modification_date,
            }) catch return error.OutOfMemory;
            name = &.{};
            cursor = next_cursor;
        }

        if (cursor != central_end) return error.InvalidEntry;
        archive.entries = try entries.toOwnedSlice(allocator);
        return archive;
    }

    /// Finds an entry by its exact archive name.
    pub fn find(self: *const Archive, name: []const u8) ?Entry {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    /// Streams one entry into a caller-owned writer while checking its CRC.
    pub fn copyEntry(self: *const Archive, io: std.Io, entry: Entry, writer: *std.Io.Writer) !void {
        var local_header: [local_header_size]u8 = undefined;
        try readExact(self.file, io, &local_header, entry.local_header_offset);
        if (!std.mem.eql(u8, local_header[0..4], "PK\x03\x04")) return error.InvalidEntry;

        const local_flags = readU16(local_header[6..8]);
        const local_version_needed = readU16(local_header[4..6]);
        const local_method_value = readU16(local_header[8..10]);
        const local_crc32 = readU32(local_header[14..18]);
        const local_compressed_size = readU32(local_header[18..22]);
        const local_uncompressed_size = readU32(local_header[22..26]);
        const local_name_length = readU16(local_header[26..28]);
        const local_extra_length = readU16(local_header[28..30]);

        if ((local_flags & 0x0041) != 0) return error.EncryptedEntry;
        if ((local_flags & 0x0008) != 0) return error.DataDescriptor;
        if ((local_flags & ~@as(u16, 0x0800)) != 0) return error.UnsupportedFlags;
        if (local_version_needed != entry.version_needed or local_flags != entry.flags or
            local_method_value != @intFromEnum(entry.compression))
        {
            return error.InvalidEntry;
        }
        if (local_crc32 != entry.crc32) return error.CrcMismatch;
        if (local_compressed_size != entry.compressed_size or local_uncompressed_size != entry.uncompressed_size) {
            return error.SizeMismatch;
        }
        if (local_name_length != entry.name.len) return error.InvalidEntry;

        const local_variable_start = std.math.add(u64, entry.local_header_offset, local_header_size) catch return error.TruncatedArchive;
        const local_name = try self.allocator.alloc(u8, local_name_length);
        defer self.allocator.free(local_name);
        try readExact(self.file, io, local_name, local_variable_start);
        if (!std.mem.eql(u8, local_name, entry.name)) return error.InvalidEntry;
        try validateExtraFields(self.file, io, local_variable_start + local_name_length, local_extra_length);

        const data_offset = std.math.add(u64, local_variable_start, local_name_length + local_extra_length) catch return error.TruncatedArchive;
        const data_end = std.math.add(u64, data_offset, entry.compressed_size) catch return error.TruncatedArchive;
        const stat = try fs_compat.statFile(self.file);
        if (data_end > stat.size) return error.TruncatedArchive;
        if (entry.compression == .stored and entry.compressed_size != entry.uncompressed_size) return error.SizeMismatch;

        var input_reader = std.Io.File.reader(self.file, io, &.{});
        try input_reader.seekTo(data_offset);
        var limited_buffer: [64]u8 = undefined;
        var limited = input_reader.interface.limited(std.Io.Limit.limited64(entry.compressed_size), &limited_buffer);
        var hash_buffer: [256]u8 = undefined;
        var hashed = writer.hashed(std.hash.Crc32.init(), &hash_buffer);

        switch (entry.compression) {
            .stored => limited.interface.streamExact64(&hashed.writer, entry.uncompressed_size) catch |err| switch (err) {
                error.EndOfStream, error.ReadFailed => return error.TruncatedArchive,
                error.WriteFailed => return error.WriteFailed,
            },
            .deflate => {
                var flate_buffer: [std.compress.flate.max_window_len]u8 = undefined;
                var decompressor = std.compress.flate.Decompress.init(&limited.interface, .raw, &flate_buffer);
                decompressor.reader.streamExact64(&hashed.writer, entry.uncompressed_size) catch |err| switch (err) {
                    error.EndOfStream, error.ReadFailed => return error.TruncatedArchive,
                    error.WriteFailed => return error.WriteFailed,
                };
                var extra_output: [1]u8 = undefined;
                if (decompressor.reader.readSliceAll(&extra_output)) |_| {
                    return error.SizeMismatch;
                } else |err| switch (err) {
                    error.EndOfStream => {},
                    error.ReadFailed => return error.InvalidEntry,
                }
                if (limited.interface.bufferedLen() != 0 or limited.remaining != .nothing or
                    input_reader.logicalPos() != data_end)
                {
                    return error.SizeMismatch;
                }
            },
        }

        try hashed.writer.flush();
        if (hashed.hasher.final() != entry.crc32) return error.CrcMismatch;
    }

    /// Releases entry names and closes the archive file.
    pub fn deinit(self: *Archive) void {
        for (self.entries) |entry| self.allocator.free(entry.name);
        self.allocator.free(self.entries);
        self.file.close(self.io);
        self.* = undefined;
    }
};

const EndRecord = struct {
    offset: u64,
    disk_number: u16,
    central_directory_disk: u16,
    entries_on_disk: u16,
    entries_total: u16,
    central_directory_size: u32,
    central_directory_offset: u32,
};

fn findEndRecord(file: std.Io.File, io: std.Io, file_size: u64) !EndRecord {
    if (file_size < end_record_size) return error.TruncatedArchive;
    const tail_length = @min(file_size, end_record_size + max_comment_length);
    var tail: [end_record_size + max_comment_length]u8 = undefined;
    try readExact(file, io, tail[0..tail_length], file_size - tail_length);

    var index = tail_length - end_record_size;
    while (true) : (index -= 1) {
        if (std.mem.eql(u8, tail[index..][0..4], "PK\x05\x06")) {
            const comment_length = readU16(tail[index + 20 .. index + 22]);
            if (index + end_record_size + comment_length == tail_length) {
                return .{
                    .offset = file_size - tail_length + index,
                    .disk_number = readU16(tail[index + 4 .. index + 6]),
                    .central_directory_disk = readU16(tail[index + 6 .. index + 8]),
                    .entries_on_disk = readU16(tail[index + 8 .. index + 10]),
                    .entries_total = readU16(tail[index + 10 .. index + 12]),
                    .central_directory_size = readU32(tail[index + 12 .. index + 16]),
                    .central_directory_offset = readU32(tail[index + 16 .. index + 20]),
                };
            }
        }
        if (index == 0) break;
    }

    if (std.mem.lastIndexOf(u8, tail[0..tail_length], "PK\x06\x06") != null) return error.UnsupportedZip64;
    return error.TruncatedArchive;
}

fn readExact(file: std.Io.File, io: std.Io, buffer: []u8, offset: u64) !void {
    const count = try file.readPositionalAll(io, buffer, offset);
    if (count != buffer.len) return error.TruncatedArchive;
}

fn readU16(bytes: []const u8) u16 {
    return std.mem.readInt(u16, bytes[0..2], .little);
}

fn readU32(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .little);
}

fn validateName(name: []const u8, external_attributes: u32) !void {
    if (name.len == 0 or name[name.len - 1] == '/' or std.mem.indexOfScalar(u8, name, 0) != null) return error.SpecialEntry;
    const mode = @as(u16, @truncate(external_attributes >> 16));
    const file_type = mode & 0xf000;
    if ((external_attributes & 0x10) != 0 or (file_type != 0 and file_type != 0x8000)) return error.SpecialEntry;

    const payload_name = canonicalPayloadPath(name);
    var components = std.mem.splitScalar(u8, payload_name, '/');
    while (components.next()) |component| {
        if (component.len == 0 or std.mem.eql(u8, component, ".") or std.mem.eql(u8, component, "..")) return error.UnsafePath;
    }
    if (!std.mem.eql(u8, name, "manifest.toml") and !paths.isAllowedPayloadPath(payload_name)) {
        return error.UnsafePath;
    }
}

fn canonicalPayloadPath(name: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, name, "payload/")) name[8..] else name;
}

fn validateExtraFields(file: std.Io.File, io: std.Io, start: u64, length: u16) !void {
    var cursor = start;
    const end = std.math.add(u64, start, length) catch return error.TruncatedArchive;
    while (cursor < end) {
        if (end - cursor < 4) return error.TruncatedArchive;
        var header: [4]u8 = undefined;
        try readExact(file, io, &header, cursor);
        const field_id = readU16(header[0..2]);
        const field_length = readU16(header[2..4]);
        cursor += 4;
        const field_end = std.math.add(u64, cursor, field_length) catch return error.TruncatedArchive;
        if (field_end > end) return error.TruncatedArchive;
        if (field_id == 1) return error.UnsupportedZip64;
        cursor = field_end;
    }
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const central_header_size = ModuleTestOwner.central_header_size;
    /// Provides the original declaration for regression tests.
    pub const end_record_size = ModuleTestOwner.end_record_size;
    /// Provides the original declaration for regression tests.
    pub const local_header_size = ModuleTestOwner.local_header_size;
} else struct {};
