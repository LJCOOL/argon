//! Loads one cartridge ROM from an archive for a libretro core.
const std = @import("std");
const archive_file = @import("archive_file");

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;

// Matches the runner's existing limit for uncompressed ROM data.
const max_rom_size = 0x1000_0000;

/// Owns the core-facing path, optional ROM bytes, and temporary extraction directory.
pub const Content = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    path: [:0]u8,
    data: ?[]u8 = null,
    temp_dir: ?[:0]u8 = null,

    /// Releases content after core unload, including files left by failed launches.
    pub fn deinit(self: *Content) void {
        if (self.temp_dir) |dir| {
            std.Io.Dir.cwd().deleteTree(self.io, dir) catch {}; // best-effort: temp extraction cleanup must not fail unload
            self.allocator.free(dir);
        }
        if (self.data) |data| self.allocator.free(data);
        self.allocator.free(self.path);
        self.* = undefined;
    }
};

/// Preserves DSperate's existing path-based archive loader.
pub fn useNativeZip(core: []const u8, extensions: []const u8) bool {
    if (!std.ascii.eqlIgnoreCase(core, "dsperate")) return false;
    var it = std.mem.splitScalar(u8, extensions, '|');
    while (it.next()) |ext| {
        if (std.ascii.eqlIgnoreCase(ext, "zip")) return true;
    }
    return false;
}

/// Selects exactly one system-compatible ROM and verifies its payload before use.
pub fn load(allocator: std.mem.Allocator, io: std.Io, path: [:0]const u8, extensions: []const []const u8, fullpath: bool) !Content {
    const file = try std.Io.Dir.openFileAbsolute(io, path, .{});
    defer file.close(io);
    var read_buffer: [4096]u8 = undefined;
    var reader = try archive_file.reader(file, io, &read_buffer);
    var iterator = try std.zip.Iterator.init(&reader);
    const file_size = try reader.getSize();
    const cd_end = try std.math.add(u64, iterator.cd_zip_offset, iterator.cd_size);
    if (cd_end > file_size) return error.InvalidArchive;
    var selected: ?std.zip.Iterator.Entry = null;
    var selected_name_buf: [std.fs.max_path_bytes]u8 = undefined;
    var selected_name_len: usize = 0;
    var name_buf: [std.fs.max_path_bytes]u8 = undefined;
    while (try iterator.next()) |entry| {
        if (entry.filename_len == 0 or entry.filename_len > name_buf.len) return error.UnsafePath;
        const name = name_buf[0..entry.filename_len];
        try reader.seekTo(entry.header_zip_offset + @sizeOf(std.zip.CentralDirectoryFileHeader));
        try reader.interface.readSliceAll(name);
        try validateName(name);
        if (name[name.len - 1] == '/') continue;
        const base = std.fs.path.basename(name);
        if (base[0] == '.' or std.mem.startsWith(u8, name, "__MACOSX/")) continue;
        const ext = std.fs.path.extension(base);
        var matches = false;
        for (extensions) |allowed| {
            if (!std.ascii.eqlIgnoreCase(allowed, ".zip") and std.ascii.eqlIgnoreCase(ext, allowed)) {
                matches = true;
                break;
            }
        }
        if (!matches) continue;
        if (selected != null) return error.MultipleRoms;
        // A cartridge must be a regular file, never a Unix symlink or special file.
        try reader.seekTo(entry.header_zip_offset + 38);
        const attributes = try reader.interface.takeInt(u32, .little);
        const kind = (attributes >> 16) & 0o170000;
        if (kind != 0 and kind != 0o100000) return error.InvalidArchive;
        selected = entry;
        @memcpy(selected_name_buf[0..name.len], name);
        selected_name_len = name.len;
    }
    const entry = selected orelse return error.NoMatchingRom;
    if (entry.uncompressed_size == 0 or entry.uncompressed_size > max_rom_size) return error.InvalidRomSize;
    const name = selected_name_buf[0..selected_name_len];
    const ext = std.fs.path.extension(name);
    const zip_ext = std.fs.path.extension(path);
    const stem = path[0 .. path.len - zip_ext.len];

    if (!fullpath) {
        var content = Content{
            .allocator = allocator,
            .io = io,
            .path = try std.fmt.allocPrintSentinel(allocator, "{s}{s}", .{ stem, ext }, 0),
        };
        errdefer content.deinit();
        content.data = try allocator.alloc(u8, @intCast(entry.uncompressed_size));
        var writer = std.Io.Writer.fixed(content.data.?);
        try copyPayload(&reader, iterator.cd_zip_offset, entry, name, &writer);
        return content;
    }

    var template = "/tmp/argon-rom-XXXXXX".*;
    const dir_z = try allocator.dupeZ(u8, &template);
    errdefer allocator.free(dir_z);
    if (mkdtemp(dir_z.ptr) == null) return error.TempDirectoryFailed;
    errdefer std.Io.Dir.cwd().deleteTree(io, dir_z) catch {}; // best-effort: temp extraction cleanup must not mask the original error
    const output_path = try std.fmt.allocPrintSentinel(allocator, "{s}/{s}{s}", .{ dir_z, std.fs.path.basename(stem), ext }, 0);
    errdefer allocator.free(output_path);
    const output = try std.Io.Dir.createFileAbsolute(io, output_path, .{ .exclusive = true });
    defer output.close(io);
    var output_buffer: [4096]u8 = undefined;
    var writer = output.writer(io, &output_buffer);
    try copyPayload(&reader, iterator.cd_zip_offset, entry, name, &writer.interface);
    try writer.end();
    return .{ .allocator = allocator, .io = io, .path = output_path, .temp_dir = dir_z };
}

fn validateName(name: []const u8) !void {
    if (name[0] == '/' or std.mem.indexOfAny(u8, name, "\\\x00:") != null) return error.UnsafePath;
    var parts = std.mem.splitScalar(u8, name, '/');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "..")) return error.UnsafePath;
    }
}

fn copyPayload(reader: *std.Io.File.Reader, cd_start: u64, entry: std.zip.Iterator.Entry, name: []const u8, writer: *std.Io.Writer) !void {
    switch (entry.compression_method) {
        .store, .deflate => {},
        else => return error.UnsupportedCompression,
    }
    const flags: u16 = @bitCast(entry.flags);
    // Allow UTF-8 names, streaming data descriptors, and deflate compression-level flags.
    if (flags & ~@as(u16, 0x080e) != 0) return error.UnsupportedFlags;
    try reader.seekTo(entry.file_offset);
    const header = try reader.interface.takeStruct(std.zip.LocalFileHeader, .little);
    if (!std.mem.eql(u8, &header.signature, &std.zip.local_file_header_sig) or
        header.compression_method != entry.compression_method or
        @as(u16, @bitCast(header.flags)) != flags or header.filename_len != name.len)
        return error.InvalidArchive;
    if (flags & 8 == 0) {
        if (header.crc32 != entry.crc32) return error.CrcMismatch;
        if (header.compressed_size != entry.compressed_size or header.uncompressed_size != entry.uncompressed_size)
            return error.SizeMismatch;
    }
    var local_name_buf: [std.fs.max_path_bytes]u8 = undefined;
    const local_name = local_name_buf[0..name.len];
    try reader.interface.readSliceAll(local_name);
    if (!std.mem.eql(u8, local_name, name)) return error.InvalidArchive;
    const data_offset = try std.math.add(u64, entry.file_offset, @sizeOf(std.zip.LocalFileHeader) + @as(u64, header.filename_len) + header.extra_len);
    const data_end = try std.math.add(u64, data_offset, entry.compressed_size);
    if (data_end > cd_start or entry.file_offset >= cd_start) return error.InvalidArchive;
    if (entry.compression_method == .store and entry.compressed_size != entry.uncompressed_size) return error.SizeMismatch;
    try reader.seekTo(data_offset);
    var limited_buffer: [256]u8 = undefined;
    var limited = reader.interface.limited(std.Io.Limit.limited64(entry.compressed_size), &limited_buffer);
    var hash_buffer: [256]u8 = undefined;
    var hashed = writer.hashed(std.hash.Crc32.init(), &hash_buffer);
    switch (entry.compression_method) {
        .store => try limited.interface.streamExact64(&hashed.writer, entry.uncompressed_size),
        .deflate => {
            var flate_buffer: [std.compress.flate.max_window_len]u8 = undefined;
            var decompressor = std.compress.flate.Decompress.init(&limited.interface, .raw, &flate_buffer);
            try decompressor.reader.streamExact64(&hashed.writer, entry.uncompressed_size);
            if (decompressor.reader.takeByte()) |_| {
                return error.SizeMismatch;
            } else |err| switch (err) {
                error.EndOfStream => {},
                else => return error.InvalidArchive,
            }
            if (limited.interface.bufferedLen() != 0 or limited.remaining != .nothing or reader.logicalPos() != data_end)
                return error.SizeMismatch;
        },
        else => unreachable,
    }
    try hashed.writer.flush();
    if (hashed.hasher.final() != entry.crc32) return error.CrcMismatch;
}
