//! Writes deterministic ZIP32 archives for release payloads.

const std = @import("std");

const local_header_size = 30;
const central_header_size = 46;
const end_record_size = 22;
const output_buffer_size = 64 * 1024;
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

/// Streams files into a deterministic ZIP32 archive when callers provide stable entry ordering.
pub const Writer = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    output: std.Io.File.Writer,
    output_buffer: []u8,
    central: std.ArrayList(CentralEntry) = .empty,
    finished: bool = false,
    /// Restricts entry names to the declared card-relative bootstrap seed paths.
    seed: bool = false,

    /// Initializes a writer over an already-created output file.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File) !Writer {
        const output_buffer = try allocator.alloc(u8, output_buffer_size);
        errdefer allocator.free(output_buffer);
        return .{
            .allocator = allocator,
            .io = io,
            .output = file.writer(io, output_buffer),
            .output_buffer = output_buffer,
        };
    }

    /// Initializes a writer restricted to card-relative bootstrap seed entries.
    pub fn initSeed(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File) !Writer {
        var writer = try init(allocator, io, file);
        writer.seed = true;
        return writer;
    }

    /// Adds a byte slice as a regular archive entry in call order.
    pub fn addBytes(self: *Writer, name: []const u8, bytes: []const u8, mode: u32, compression: Compression) !void {
        var input = std.Io.Reader.fixed(bytes);
        try self.addReader(name, &input, .{
            .size = bytes.len,
            .crc32 = std.hash.Crc32.hash(bytes),
            .mode = mode,
            .compression = compression,
        });
    }

    /// Streams a seekable regular file into the archive in call order.
    pub fn addFile(self: *Writer, name: []const u8, file: std.Io.File, info: FileInfo) !void {
        var input_buffer: [64 * 1024]u8 = undefined;
        var input = file.reader(self.io, &input_buffer);
        try self.addReader(name, &input.interface, info);
    }

    /// Adds an empty directory entry; only seed writers accept `Bios/`, `Roms/` and `Roms/<system>/`.
    pub fn addDirectory(self: *Writer, name: []const u8) !void {
        if (!self.seed or !isSeedDirectory(name)) return error.UnsafePath;
        var input = std.Io.Reader.fixed("");
        try self.writeEntry(name, &input, .{ .size = 0, .crc32 = 0, .mode = 0o755 });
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
        self.allocator.free(self.output_buffer);
        self.* = undefined;
    }

    fn addReader(self: *Writer, name: []const u8, reader: *std.Io.Reader, info: FileInfo) !void {
        if (self.finished) return error.ArchiveFinished;
        if (self.seed) {
            if (!isBootstrapPath(name)) return error.UnsafePath;
        } else try validateName(name);
        try self.writeEntry(name, reader, info);
    }

    fn writeEntry(self: *Writer, name: []const u8, reader: *std.Io.Reader, info: FileInfo) !void {
        if (self.finished) return error.ArchiveFinished;
        for (self.central.items) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return error.DuplicateEntry;
        }
        if (info.size > std.math.maxInt(u32)) return error.ArchiveTooLarge;

        var compressed_size = info.size;

        const local_offset = self.output.logicalPos();
        const initial_compressed_size = if (info.compression == .stored) compressed_size else 0;
        try self.writeLocal(name, info, initial_compressed_size);
        if (info.compression == .stored) {
            try reader.streamExact64(&self.output.interface, info.size);
        } else {
            try self.output.interface.flush();
            const data_offset = self.output.logicalPos();
            var flate_buffer: [std.compress.flate.max_window_len]u8 = undefined;
            var compressor = try std.compress.flate.Compress.init(
                &self.output.interface,
                &flate_buffer,
                .raw,
                .default,
            );
            _ = try reader.streamRemaining(&compressor.writer);
            try compressor.finish();
            try self.output.interface.flush();
            compressed_size = self.output.logicalPos() - data_offset;
        }
        if (compressed_size > std.math.maxInt(u32)) return error.ArchiveTooLarge;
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

fn isSeedDirectory(name: []const u8) bool {
    if (std.mem.eql(u8, name, "Bios/") or std.mem.eql(u8, name, "Roms/")) return true;
    if (!std.mem.startsWith(u8, name, "Roms/") or !std.mem.endsWith(u8, name, "/")) return false;
    const system = name["Roms/".len .. name.len - 1];
    return system.len != 0 and !std.mem.eql(u8, system, ".") and !std.mem.eql(u8, system, "..") and
        std.mem.indexOfAny(u8, system, "/\\") == null;
}

fn validateName(name: []const u8) !void {
    if (std.mem.eql(u8, name, "manifest.toml")) return;
    if (!std.mem.startsWith(u8, name, "payload/")) return error.UnsafePath;
    if (!isAllowedPayloadPath(name["payload/".len..])) return error.UnsafePath;
}

/// Reports whether `path` is a card bootstrap file: a fixed boot file or one profile's update helper.
/// `.tmp_update/updater` is never one, so no seed or archive can carry a MinUI-style launcher.
fn isBootstrapPath(path: []const u8) bool {
    for ([_][]const u8{ "boot/00-argon-miyoo-loop.ko", "boot/10-argon-early.ko", "boot/argon-early-start", "boot/argon-supervisor", ".tmp_update/runtime.sh", "System/starts/00-argon.sh" }) |allowed| {
        if (std.mem.eql(u8, path, allowed)) return true;
    }
    if (!std.mem.startsWith(u8, path, "boot/bootstrap/")) return false;
    var parts = std.mem.splitScalar(u8, path["boot/bootstrap/".len..], '/');
    const profile = parts.next() orelse return false;
    const file = parts.next() orelse return false;
    if (profile.len == 0 or !std.mem.eql(u8, file, "argon-update") or parts.next() != null) return false;
    for (profile) |char| if (!std.ascii.isAlphanumeric(char) and char != '-' and char != '_') return false;
    return true;
}

fn isAllowedPayloadPath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    if (isBootstrapPath(path)) return true;
    if (std.mem.eql(u8, path, "runtime.sqfs") or std.mem.eql(u8, path, "devices.toml") or
        std.mem.eql(u8, path, ".tmp_update/argon-miyoo-loop.ko")) return true;
    if (std.mem.startsWith(u8, path, "common/")) return true;
    if (std.mem.startsWith(u8, path, "profiles/")) {
        var profile_parts = std.mem.splitScalar(u8, path["profiles/".len..], '/');
        const profile = profile_parts.next() orelse return false;
        return profile.len != 0 and profile_parts.next() != null;
    }
    if (std.mem.startsWith(u8, path, ".tmp_update/bootstrap/")) {
        var bootstrap_parts = std.mem.splitScalar(u8, path[".tmp_update/bootstrap/".len..], '/');
        const profile = bootstrap_parts.next() orelse return false;
        const file = bootstrap_parts.next() orelse return false;
        return profile.len != 0 and std.mem.eql(u8, file, "argon-update") and bootstrap_parts.next() == null;
    }
    return false;
}

fn writeU16(bytes: []u8, value: u16) void {
    std.mem.writeInt(u16, bytes[0..2], value, .little);
}

fn writeU32(bytes: []u8, value: u32) void {
    std.mem.writeInt(u32, bytes[0..4], value, .little);
}
