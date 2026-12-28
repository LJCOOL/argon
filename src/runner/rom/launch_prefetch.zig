//! Opens a core and reads its ROM on a worker thread ahead of runner startup.
const std = @import("std");
const libretro = @import("libretro");
const rom_loader = @import("rom_loader.zig");
const core_library = @import("../core/root.zig");
const argonrun_log = @import("runner_log");

/// Names the core and ROM to prefetch; `start` copies every path.
pub const Request = struct {
    /// Identifies the core for ZIP handling policy.
    core_name: []const u8,
    /// Locates the core shared object.
    core_so_path: [:0]const u8,
    /// Locates the runner ROM path.
    rom_path: [:0]const u8,
    /// Borrows system extensions, which must outlive the prefetch.
    rom_extensions: []const []const u8,
};

/// Transfers an open core and optional ROM; valid only while its Prefetch lives.
pub const Claimed = struct {
    /// Owns the opened core library.
    lib: std.DynLib,
    /// Owns ROM content, or null when the runner must read it.
    rom: ?rom_loader.Loaded,
};

const path_capacity = std.fs.max_path_bytes + 1;

/// Owns one worker and its result; must not move between `start` and `deinit`.
pub const Prefetch = struct {
    /// Allocates ROM buffers.
    allocator: std.mem.Allocator = undefined,
    /// Performs ROM file I/O.
    io: std.Io = undefined,
    /// Holds the running worker until joined.
    thread: ?std.Thread = null,
    /// Stores the copied core name.
    core_name_buf: [256]u8 = undefined,
    /// Counts used core name bytes.
    core_name_len: usize = 0,
    /// Stores the copied core path with a sentinel.
    core_so_buf: [path_capacity]u8 = undefined,
    /// Counts used core path bytes.
    core_so_len: usize = 0,
    /// Stores the copied ROM path; plain ROM game info points here.
    rom_buf: [path_capacity]u8 = undefined,
    /// Counts used ROM path bytes.
    rom_len: usize = 0,
    /// Borrows system ROM extensions.
    rom_extensions: []const []const u8 = &.{},
    /// Owns the opened core until claimed or released.
    lib: ?std.DynLib = null,
    /// Owns read ROM content until claimed or released.
    rom: ?rom_loader.Loaded = null,

    /// Spawns the worker; oversized paths or spawn failure leave nothing to claim.
    pub fn start(self: *Prefetch, allocator: std.mem.Allocator, io: std.Io, request: Request) void {
        std.debug.assert(self.thread == null);
        if (request.core_name.len > self.core_name_buf.len or
            request.core_so_path.len >= path_capacity or
            request.rom_path.len >= path_capacity) return;
        self.allocator = allocator;
        self.io = io;
        self.core_name_len = copyInto(&self.core_name_buf, request.core_name);
        self.core_so_len = copyZ(&self.core_so_buf, request.core_so_path);
        self.rom_len = copyZ(&self.rom_buf, request.rom_path);
        self.rom_extensions = request.rom_extensions;
        self.thread = std.Thread.spawn(.{}, work, .{self}) catch null;
    }

    /// Waits for the worker; safe to call repeatedly.
    pub fn join(self: *Prefetch) void {
        if (self.thread) |thread| {
            thread.join();
            self.thread = null;
        }
    }

    /// Joins, then yields the result once when both paths match; otherwise releases it.
    pub fn claim(self: *Prefetch, core_so_path: []const u8, rom_path: []const u8) ?Claimed {
        self.join();
        const matches = self.lib != null and
            std.mem.eql(u8, core_so_path, self.coreSoPath()) and
            std.mem.eql(u8, rom_path, self.romPath());
        if (!matches) {
            self.release();
            return null;
        }
        const claimed: Claimed = .{ .lib = self.lib.?, .rom = self.rom };
        self.lib = null;
        self.rom = null;
        return claimed;
    }

    /// Joins and releases anything left unclaimed.
    pub fn deinit(self: *Prefetch) void {
        self.join();
        self.release();
    }

    fn release(self: *Prefetch) void {
        if (self.rom) |*rom| rom.deinit(self.allocator);
        self.rom = null;
        if (self.lib) |*lib| lib.close();
        self.lib = null;
    }

    fn coreSoPath(self: *const Prefetch) [:0]const u8 {
        return self.core_so_buf[0..self.core_so_len :0];
    }

    fn romPath(self: *const Prefetch) [:0]const u8 {
        return self.rom_buf[0..self.rom_len :0];
    }

    fn work(self: *Prefetch) void {
        var lib = core_library.openCoreLibrary(self.coreSoPath()) orelse return;
        // Static metadata; libretro permits this call before retro_init.
        const get_info = lib.lookup(*const fn (*libretro.c.retro_system_info) callconv(.c) void, "retro_get_system_info") orelse {
            lib.close();
            return;
        };
        var sys_info: libretro.c.retro_system_info = undefined;
        get_info(&sys_info);
        self.lib = lib;
        self.rom = rom_loader.read(
            self.allocator,
            self.io,
            self.core_name_buf[0..self.core_name_len],
            self.romPath(),
            self.rom_extensions,
            sys_info,
        ) catch null;
        argonrun_log.info("runner: prefetch done");
    }
};

fn copyInto(dest: []u8, src: []const u8) usize {
    @memcpy(dest[0..src.len], src);
    return src.len;
}

fn copyZ(dest: []u8, src: []const u8) usize {
    @memcpy(dest[0..src.len], src);
    dest[src.len] = 0;
    return src.len;
}
