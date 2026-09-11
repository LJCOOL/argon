//! Writes deterministic ZIP32 archives for release payloads.

const std = @import("std");

const local_header_size = 30;
const central_header_size = 46;
const end_record_size = 22;
const fixed_time: u16 = 0;
const fixed_date: u16 = 33;

/// Identifies the two ZIP compression methods supported by the updater.
pub const Compression = enum(u16) {
    stored = 0,
    deflate = 8,
};

/// Reports archive format and release-path violations.
pub const Error = error{
    ArchiveFinished,
    ArchiveTooLarge,
    DuplicateEntry,
    UnsafePath,
};

/// Supplies sizes, checksum, mode, and compression metadata for one file.
pub const FileInfo = struct {
    /// Stores the uncompressed byte count.
    size: u64,
    /// Stores the ZIP checksum of uncompressed bytes.
    crc32: u32,
    /// Stores archive permission bits for the regular file.
    mode: u32,
    /// Selects stored or raw-deflate payload encoding.
    compression: Compression = .stored,
};

const CentralEntry = struct {
    name: []u8,
    info: FileInfo,
    compressed_size: u64,
    local_offset: u64,
};

/// Streams files into a deterministic ZIP32 archive.
pub const Writer = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    output: std.Io.File.Writer,
    output_buffer: [64 * 1024]u8 = undefined,
    central: std.ArrayList(CentralEntry) = .empty,
    finished: bool = false,

    /// Initializes a writer over an already-created output file.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File) Writer {
        var writer: Writer = .{
            .allocator = allocator,
            .io = io,
            .output = undefined,
        };
        writer.output = file.writer(io, &writer.output_buffer);
        return writer;
    }

    /// Adds a byte slice as a regular archive entry.
    pub fn addBytes(self: *Writer, name: []const u8, bytes: []const u8, mode: u32, compression: Compression) !void {
        var input = std.Io.Reader.fixed(bytes);
        try self.addReader(name, &input, .{
            .size = bytes.len,
            .crc32 = std.hash.Crc32.hash(bytes),
            .mode = mode,
            .compression = compression,
        });
    }

    /// Adds a seekable regular file without buffering its stored contents.
    pub fn addFile(self: *Writer, name: []const u8, file: std.Io.File, info: FileInfo) !void {
        var input_buffer: [64 * 1024]u8 = undefined;
        var input = file.reader(self.io, &input_buffer);
        try self.addReader(name, &input.interface, info);
    }

    /// Finalizes central-directory records and the ZIP end record.
    pub fn finish(self: *Writer) !void {
        if (self.finished) return error.ArchiveFinished;
        self.finished = true;

        try self.output.interface.flush();
        const central_offset = self.output.logicalPos();
        for (self.central.items) |entry| try self.writeCentral(entry);
        const central_size = self.output.logicalPos() - central_offset;
        if (central_offset > std.math.maxInt(u32) or central_size > std.math.maxInt(u32) or
            self.central.items.len > std.math.maxInt(u16)) return error.ArchiveTooLarge;

        var end: [end_record_size]u8 = @splat(0);
        @memcpy(end[0..4], "PK\x05\x06");
        writeU16(end[8..10], @intCast(self.central.items.len));
        writeU16(end[10..12], @intCast(self.central.items.len));
        writeU32(end[12..16], @intCast(central_size));
        writeU32(end[16..20], @intCast(central_offset));
        try self.output.interface.writeAll(&end);
        try self.output.interface.flush();
    }

    /// Releases copied central-directory names without closing the output file.
    pub fn deinit(self: *Writer) void {
        for (self.central.items) |entry| self.allocator.free(entry.name);
        self.central.deinit(self.allocator);
        self.* = undefined;
    }

    fn addReader(self: *Writer, name: []const u8, reader: *std.Io.Reader, info: FileInfo) !void {
        if (self.finished) return error.ArchiveFinished;
        try validateName(name);
        for (self.central.items) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return error.DuplicateEntry;
        }
        if (info.size > std.math.maxInt(u32)) return error.ArchiveTooLarge;

        var compressed: ?[]u8 = null;
        var compressed_reader: std.Io.Reader = undefined;
        var data_reader = reader;
        defer if (compressed) |bytes| self.allocator.free(bytes);
        var compressed_size = info.size;
        if (info.compression == .deflate) {
            var compressed_writer: std.Io.Writer.Allocating = .init(self.allocator);
            defer compressed_writer.deinit();
            var flate_buffer: [std.compress.flate.max_window_len]u8 = undefined;
            var compressor = try std.compress.flate.Compress.init(
                &compressed_writer.writer,
                &flate_buffer,
                .raw,
                .default,
            );
            _ = try data_reader.streamRemaining(&compressor.writer);
            try compressor.finish();
            compressed = try compressed_writer.toOwnedSlice();
            compressed_size = compressed.?.len;
            compressed_reader = std.Io.Reader.fixed(compressed.?);
            data_reader = &compressed_reader;
            if (compressed_size > std.math.maxInt(u32)) return error.ArchiveTooLarge;
        }

        const local_offset = self.output.logicalPos();
        try self.writeLocal(name, info, compressed_size);
        if (info.compression == .stored) {
            try data_reader.streamExact64(&self.output.interface, info.size);
        } else {
            try data_reader.streamExact64(&self.output.interface, compressed_size);
        }
        try self.output.interface.flush();
        const end_offset = self.output.logicalPos();
        try self.patchLocal(local_offset, info, compressed_size);
        try self.output.seekTo(end_offset);

        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        try self.central.append(self.allocator, .{
            .name = owned_name,
            .info = info,
            .compressed_size = compressed_size,
            .local_offset = local_offset,
        });
    }

    fn writeLocal(self: *Writer, name: []const u8, info: FileInfo, compressed_size: u64) !void {
        if (name.len > std.math.maxInt(u16)) return error.ArchiveTooLarge;
        var header: [local_header_size]u8 = @splat(0);
        @memcpy(header[0..4], "PK\x03\x04");
        writeU16(header[4..6], 20);
        writeU16(header[6..8], 0x0800);
        writeU16(header[8..10], @intFromEnum(info.compression));
        writeU16(header[10..12], fixed_time);
        writeU16(header[12..14], fixed_date);
        writeU32(header[14..18], info.crc32);
        writeU32(header[18..22], @intCast(compressed_size));
        writeU32(header[22..26], @intCast(info.size));
        writeU16(header[26..28], @intCast(name.len));
        try self.output.interface.writeAll(&header);
        try self.output.interface.writeAll(name);
    }

    fn patchLocal(self: *Writer, local_offset: u64, info: FileInfo, compressed_size: u64) !void {
        try self.output.seekTo(local_offset + 12);
        try self.output.interface.writeInt(u16, fixed_date, .little);
        try self.output.interface.writeInt(u32, info.crc32, .little);
        try self.output.interface.writeInt(u32, @intCast(compressed_size), .little);
        try self.output.interface.writeInt(u32, @intCast(info.size), .little);
        try self.output.interface.flush();
    }

    fn writeCentral(self: *Writer, entry: CentralEntry) !void {
        if (entry.name.len > std.math.maxInt(u16) or entry.local_offset > std.math.maxInt(u32)) {
            return error.ArchiveTooLarge;
        }
        var header: [central_header_size]u8 = @splat(0);
        @memcpy(header[0..4], "PK\x01\x02");
        writeU16(header[4..6], 20);
        writeU16(header[6..8], 20);
        writeU16(header[8..10], 0x0800);
        writeU16(header[10..12], @intFromEnum(entry.info.compression));
        writeU16(header[12..14], fixed_time);
        writeU16(header[14..16], fixed_date);
        writeU32(header[16..20], entry.info.crc32);
        writeU32(header[20..24], @intCast(entry.compressed_size));
        writeU32(header[24..28], @intCast(entry.info.size));
        writeU16(header[28..30], @intCast(entry.name.len));
        writeU32(header[38..42], (entry.info.mode & 0x0fff) << 16);
        writeU32(header[42..46], @intCast(entry.local_offset));
        try self.output.interface.writeAll(&header);
        try self.output.interface.writeAll(entry.name);
    }
};

fn validateName(name: []const u8) !void {
    if (std.mem.eql(u8, name, "manifest.toml")) return;
    if (!std.mem.startsWith(u8, name, "payload/")) return error.UnsafePath;
    if (!isAllowedPayloadPath(name["payload/".len..])) return error.UnsafePath;
}

fn isAllowedPayloadPath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    if (std.mem.eql(u8, path, ".") or std.mem.eql(u8, path, "..")) return false;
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

fn writeU16(bytes: []u8, value: u16) void {
    std.mem.writeInt(u16, bytes[0..2], value, .little);
}

fn writeU32(bytes: []u8, value: u32) void {
    std.mem.writeInt(u32, bytes[0..4], value, .little);
}
