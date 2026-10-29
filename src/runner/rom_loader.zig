//! Loads ROM content for a core, from a ZIP archive or the filesystem, as the core requires.
const std = @import("std");
const libretro = @import("libretro.zig");
const rom_zip = @import("rom_zip.zig");
const archive_file = @import("archive_file");
const argonrun_log = @import("log.zig");

/// Owns ROM buffers that the game info points into.
pub const Loaded = struct {
    /// Describes the content handed to retro_load_game.
    game_info: libretro.c.retro_game_info,
    /// Reports whether the ROM path is a ZIP archive.
    is_zip: bool,
    /// Owns the ROM bytes read for cores that do not need the full path.
    rom_data: ?[]u8,
    /// Owns extracted ZIP content.
    zip_content: ?rom_zip.Content,

    /// Releases ZIP content and ROM bytes, in that order.
    pub fn deinit(self: *Loaded, allocator: std.mem.Allocator) void {
        if (self.zip_content) |*content| content.deinit();
        if (self.rom_data) |d| allocator.free(d);
    }
};

/// Reports loaded content, or a launcher message (possibly null) after the core was deinitialised.
pub const Result = union(enum) {
    /// Holds content ready for retro_load_game.
    loaded: Loaded,
    /// Carries the launcher error after the failed load deinitialised the core.
    failed: ?[]const u8,
};

/// Resolves ROM content for the core, calling retro_deinit on every failure.
pub fn load(
    allocator: std.mem.Allocator,
    io: std.Io,
    core_name: []const u8,
    rom_path: [:0]const u8,
    rom_extensions: []const []const u8,
    fns: *const libretro.CoreFns,
    sys_info: libretro.c.retro_system_info,
) Result {
    const loaded = read(allocator, io, core_name, rom_path, rom_extensions, sys_info) catch |err| {
        fns.retro_deinit();
        return .{ .failed = failureMessage(err) };
    };
    return .{ .loaded = loaded };
}

/// Maps ZIP read failures to launcher messages; plain ROM failures yield null.
pub fn failureMessage(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.NoMatchingRom => "ZIP contains no ROM for this system",
        error.MultipleRoms => "ZIP contains multiple matching ROMs",
        error.InvalidRomSize => "ZIP ROM is empty or exceeds 256 MiB",
        error.CrcMismatch, error.SizeMismatch => "ZIP ROM is corrupt",
        error.ZipOutOfMemory => "Not enough memory to load ZIP ROM",
        error.RomOpenFailed, error.RomStatFailed, error.RomReadFailed, error.RomOutOfMemory => null,
        else => "Cannot load ZIP: invalid or unsupported archive",
    };
}

/// Reads ROM content without calling the core, so it may run off the main thread.
pub fn read(
    allocator: std.mem.Allocator,
    io: std.Io,
    core_name: []const u8,
    rom_path: [:0]const u8,
    rom_extensions: []const []const u8,
    sys_info: libretro.c.retro_system_info,
) !Loaded {
    var zip_content: ?rom_zip.Content = null;
    const is_zip = std.ascii.eqlIgnoreCase(std.fs.path.extension(rom_path), ".zip");
    const core_extensions = if (sys_info.valid_extensions != null) std.mem.span(sys_info.valid_extensions) else "";
    if (is_zip and !rom_zip.useNativeZip(core_name, core_extensions)) {
        zip_content = rom_zip.load(allocator, io, rom_path, rom_extensions, sys_info.need_fullpath) catch |err| {
            var error_buf: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&error_buf, "runner: ZIP load failed: {s}", .{@errorName(err)}) catch "runner: ZIP load failed";
            argonrun_log.err(message);
            return if (err == error.OutOfMemory) error.ZipOutOfMemory else err;
        };
    }

    if (zip_content) |content| {
        return .{
            .game_info = .{
                .path = content.path.ptr,
                .data = if (content.data) |data| data.ptr else null,
                .size = if (content.data) |data| data.len else 0,
                .meta = null,
            },
            .is_zip = is_zip,
            .rom_data = null,
            .zip_content = zip_content,
        };
    }
    if (sys_info.need_fullpath) {
        return .{
            .game_info = .{ .path = rom_path.ptr, .data = null, .size = 0, .meta = null },
            .is_zip = is_zip,
            .rom_data = null,
            .zip_content = null,
        };
    }

    const file = std.Io.Dir.openFileAbsolute(io, rom_path, .{}) catch {
        argonrun_log.err("runner: RomOpenFailed");
        return error.RomOpenFailed;
    };
    defer file.close(io);
    var reader = archive_file.reader(file, io, &.{}) catch {
        argonrun_log.err("runner: RomStatFailed");
        return error.RomStatFailed;
    };
    const rom_size_u64 = reader.getSize() catch 0;
    if (rom_size_u64 == 0 or rom_size_u64 > 0x1000_0000) {
        argonrun_log.err("runner: RomStatFailed");
        return error.RomStatFailed;
    }
    const rom_data = allocator.alloc(u8, @intCast(rom_size_u64)) catch {
        argonrun_log.err("runner: OutOfMemory");
        return error.RomOutOfMemory;
    };
    errdefer allocator.free(rom_data);
    reader.interface.readSliceAll(rom_data) catch {
        argonrun_log.err("runner: RomReadFailed");
        return error.RomReadFailed;
    };
    return .{
        .game_info = .{ .path = rom_path.ptr, .data = rom_data.ptr, .size = rom_data.len, .meta = null },
        .is_zip = is_zip,
        .rom_data = rom_data,
        .zip_content = null,
    };
}
