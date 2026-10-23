//! Loads ROM content for a core, from a ZIP archive or the filesystem, as the core requires.
const std = @import("std");
const linux = std.os.linux;
const libretro = @import("libretro.zig");
const rom_zip = @import("rom_zip.zig");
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
    var rom_data_opt: ?[]u8 = null;
    var zip_content: ?rom_zip.Content = null;
    const is_zip = std.ascii.eqlIgnoreCase(std.fs.path.extension(rom_path), ".zip");
    const core_extensions = if (sys_info.valid_extensions != null) std.mem.span(sys_info.valid_extensions) else "";
    if (is_zip and !rom_zip.useNativeZip(core_name, core_extensions)) {
        zip_content = rom_zip.load(allocator, io, rom_path, rom_extensions, sys_info.need_fullpath) catch |err| {
            var error_buf: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&error_buf, "runner: ZIP load failed: {s}", .{@errorName(err)}) catch "runner: ZIP load failed";
            argonrun_log.err(message);
            fns.retro_deinit();
            return .{ .failed = switch (err) {
                error.NoMatchingRom => "ZIP contains no ROM for this system",
                error.MultipleRoms => "ZIP contains multiple matching ROMs",
                error.InvalidRomSize => "ZIP ROM is empty or exceeds 256 MiB",
                error.CrcMismatch, error.SizeMismatch => "ZIP ROM is corrupt",
                error.OutOfMemory => "Not enough memory to load ZIP ROM",
                else => "Cannot load ZIP: invalid or unsupported archive",
            } };
        };
    }

    const game_info: libretro.c.retro_game_info = blk: {
        if (zip_content) |content| {
            break :blk .{
                .path = content.path.ptr,
                .data = if (content.data) |data| data.ptr else null,
                .size = if (content.data) |data| data.len else 0,
                .meta = null,
            };
        }
        if (sys_info.need_fullpath) {
            break :blk .{
                .path = rom_path.ptr,
                .data = null,
                .size = 0,
                .meta = null,
            };
        } else {
            const rom_fd_raw: isize = @bitCast(linux.open(rom_path.ptr, .{ .ACCMODE = .RDONLY }, 0));
            if (rom_fd_raw < 0) {
                argonrun_log.err("runner: RomOpenFailed");
                fns.retro_deinit();
                return .{ .failed = null };
            }
            const rom_fd: i32 = @intCast(rom_fd_raw);
            defer _ = linux.close(rom_fd);

            var rom_size_u64: u64 = 0;
            _ = linux.llseek(rom_fd, 0, &rom_size_u64, 2);
            var seek_result: u64 = 0;
            _ = linux.llseek(rom_fd, 0, &seek_result, 0);
            if (rom_size_u64 == 0 or rom_size_u64 > 0x1000_0000) {
                argonrun_log.err("runner: RomStatFailed");
                fns.retro_deinit();
                return .{ .failed = null };
            }
            const rom_size: usize = @intCast(rom_size_u64);
            const rom_data = allocator.alloc(u8, rom_size) catch {
                argonrun_log.err("runner: OutOfMemory");
                fns.retro_deinit();
                return .{ .failed = null };
            };
            var total: usize = 0;
            while (total < rom_size) {
                const n: isize = @bitCast(linux.pread(rom_fd, rom_data.ptr + total, rom_size - total, @intCast(total)));
                if (n <= 0) {
                    argonrun_log.err("runner: RomReadFailed");
                    allocator.free(rom_data);
                    fns.retro_deinit();
                    return .{ .failed = null };
                }
                total += @intCast(n);
            }
            rom_data_opt = rom_data;
            break :blk .{
                .path = rom_path.ptr,
                .data = rom_data.ptr,
                .size = rom_data.len,
                .meta = null,
            };
        }
    };

    return .{ .loaded = .{
        .game_info = game_info,
        .is_zip = is_zip,
        .rom_data = rom_data_opt,
        .zip_content = zip_content,
    } };
}
