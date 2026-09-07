//! Caches decoded screenshots with allocator ownership.

const std = @import("std");
const device = @import("device");
const log = @import("log");

/// Gives cached screenshot width in pixels.
pub const SS_CARD_W: u32 = 412;

/// Gives cached screenshot height in pixels.
pub const SS_CARD_H: u32 = 307;

const SRC_W: u32 = 752;

const SRC_H: u32 = 560;

/// Gives the number of cache entries.
pub const CACHE_SIZE: usize = 3;

/// Gives the retained slot-neighbor radius.
pub const CACHE_RADIUS: usize = 1;

const EXPECTED_BYTES: usize = SRC_W * SRC_H * 2;

const SCALED_BYTES: usize = SS_CARD_W * SS_CARD_H * 4;

/// Identifies one save-preview window published by the worker.
pub const ScreenshotIdentity = struct {
    request_id: u64 = 0,
    caller_id: u64 = 0,
    selected_slot: usize = 0,
    neighborhood_id: u64 = 0,
    save_generation: u32 = 0,

    /// Reports whether two screenshot windows describe the same browse state.
    pub fn eql(self: ScreenshotIdentity, other: ScreenshotIdentity) bool {
        return self.request_id == other.request_id and self.caller_id == other.caller_id and
            self.selected_slot == other.selected_slot and self.neighborhood_id == other.neighborhood_id and
            self.save_generation == other.save_generation;
    }
};

/// Identifies the cache-view caller.
pub const CallerInfo = struct {
    system_tag: []const u8,
    stem: []const u8,
};

/// Stores one decoded screenshot.
pub const ScreenshotEntry = struct {
    slot_index: usize,

    pixels: ?[]u8,
    width: u32,
    height: u32,

    loaded: bool,
};

/// Owns pixels through the initialization allocator.
pub const ScreenshotCache = struct {
    entries: [CACHE_SIZE]ScreenshotEntry,
    allocator: std.mem.Allocator,

    root_path: []const u8 = device.savestates_path,

    caller_valid: bool = false,
    caller_tag: [128]u8 = undefined,
    caller_tag_len: u8 = 0,
    caller_stem: [256]u8 = undefined,
    caller_stem_len: u16 = 0,

    identity: ScreenshotIdentity = .{},

    /// Initializes an empty cache borrowing `allocator`.
    pub fn init(allocator: std.mem.Allocator) ScreenshotCache {
        return ScreenshotCache{
            .entries = std.mem.zeroes([CACHE_SIZE]ScreenshotEntry),
            .allocator = allocator,
        };
    }

    /// Records the caller, truncating identifiers.
    pub fn setCaller(self: *ScreenshotCache, tag: []const u8, stem: []const u8) void {
        self.caller_tag_len = @intCast(@min(tag.len, self.caller_tag.len));
        @memcpy(self.caller_tag[0..self.caller_tag_len], tag[0..self.caller_tag_len]);
        self.caller_stem_len = @intCast(@min(stem.len, self.caller_stem.len));
        @memcpy(self.caller_stem[0..self.caller_stem_len], stem[0..self.caller_stem_len]);
        self.caller_valid = true;
    }

    /// Reports whether identifiers match the caller.
    pub fn callerMatches(self: *const ScreenshotCache, tag: []const u8, stem: []const u8) bool {
        if (!self.caller_valid) return false;
        if (self.caller_tag_len != tag.len or self.caller_stem_len != stem.len) return false;
        return std.mem.eql(u8, self.caller_tag[0..self.caller_tag_len], tag) and
            std.mem.eql(u8, self.caller_stem[0..self.caller_stem_len], stem);
    }

    /// Frees owned pixels and clears entries.
    pub fn deinit(self: *ScreenshotCache) void {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.pixels != null) {
                self.allocator.free(entry.pixels.?);
            }
            entry.* = std.mem.zeroes(ScreenshotEntry);
        }
    }

    /// Frees marked entries and clears them.
    pub fn freeOwned(self: *ScreenshotCache, owned: *const [CACHE_SIZE]bool) void {
        for (&self.entries, 0..) |*entry, slot| {
            if (owned[slot]) {
                if (entry.loaded and entry.pixels != null) {
                    self.allocator.free(entry.pixels.?);
                }
                entry.* = std.mem.zeroes(ScreenshotEntry);
            }
        }
    }

    /// Returns borrowed BGRA pixels, or null.
    pub fn getPixels(self: *const ScreenshotCache, slot_index: usize) ?[]const u8 {
        for (&self.entries) |*entry| {
            if (entry.loaded and entry.slot_index == slot_index) {
                return entry.pixels;
            }
        }
        return null;
    }

    /// Loads and scales a save-slot screenshot.
    pub fn loadScreenshot(
        self: *ScreenshotCache,
        io: std.Io,
        slot: *ScreenshotEntry,
        slot_index: usize,
        slot_number: u8,
        caller: CallerInfo,
    ) void {
        var path_buf: [512]u8 = undefined;
        const ss_path = if (slot_number == 0)
            std.fmt.bufPrintZ(&path_buf, "{s}/{s}/{s}/restore.screenshot.raw", .{ self.root_path, caller.system_tag, caller.stem }) catch {
                slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
                return;
            }
        else
            std.fmt.bufPrintZ(&path_buf, "{s}/{s}/{s}/manual_{d:0>2}.screenshot.raw", .{
                self.root_path,
                caller.system_tag,
                caller.stem,
                slot_number,
            }) catch {
                slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
                return;
            };

        const file = std.Io.Dir.openFileAbsolute(io, ss_path, .{}) catch {
            slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
            return;
        };
        defer file.close(io);

        const raw = self.allocator.alloc(u8, EXPECTED_BYTES) catch {
            log.err("screenshot_cache: alloc raw failed");
            slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
            return;
        };
        defer self.allocator.free(raw);

        var total: usize = 0;
        while (total < EXPECTED_BYTES) {
            const n = file.readPositionalAll(io, raw[total..], @intCast(total)) catch {
                log.err("screenshot_cache: short read or I/O error");
                slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
                return;
            };
            if (n == 0) {
                log.err("screenshot_cache: short read or I/O error");
                slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
                return;
            }
            total += n;
        }
        if (total != EXPECTED_BYTES) {
            log.err("screenshot_cache: size mismatch");
            slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
            return;
        }

        const scaled = self.allocator.alloc(u8, SCALED_BYTES) catch {
            log.err("screenshot_cache: alloc scaled failed");
            slot.* = .{ .slot_index = slot_index, .pixels = null, .width = 0, .height = 0, .loaded = true };
            return;
        };

        var dy: u32 = 0;
        while (dy < SS_CARD_H) : (dy += 1) {
            var dx: u32 = 0;
            while (dx < SS_CARD_W) : (dx += 1) {
                const sx_f: f32 = (@as(f32, @floatFromInt(dx)) + 0.5) * @as(f32, @floatFromInt(SRC_W)) / @as(f32, @floatFromInt(SS_CARD_W)) - 0.5;
                const sy_f: f32 = (@as(f32, @floatFromInt(dy)) + 0.5) * @as(f32, @floatFromInt(SRC_H)) / @as(f32, @floatFromInt(SS_CARD_H)) - 0.5;

                const sx0_i: i32 = @max(0, @min(@as(i32, @intFromFloat(@floor(sx_f))), @as(i32, @intCast(SRC_W)) - 1));
                const sy0_i: i32 = @max(0, @min(@as(i32, @intFromFloat(@floor(sy_f))), @as(i32, @intCast(SRC_H)) - 1));
                const sx0: u32 = @intCast(sx0_i);
                const sy0: u32 = @intCast(sy0_i);
                const sx1: u32 = @min(sx0 + 1, SRC_W - 1);
                const sy1: u32 = @min(sy0 + 1, SRC_H - 1);

                const wx: f32 = sx_f - @floor(sx_f);
                const wy: f32 = sy_f - @floor(sy_f);
                const wx_inv: f32 = 1.0 - wx;
                const wy_inv: f32 = 1.0 - wy;

                const s00 = (sy0 * SRC_W + sx0) * 2;
                const s10 = (sy0 * SRC_W + sx1) * 2;
                const s01 = (sy1 * SRC_W + sx0) * 2;
                const s11 = (sy1 * SRC_W + sx1) * 2;

                const bgra = bilinearRgb565ToBgra(
                    raw,
                    s00,
                    s10,
                    s01,
                    s11,
                    wx,
                    wy,
                    wx_inv,
                    wy_inv,
                );

                const di = (dy * SS_CARD_W + dx) * 4;

                scaled[di + 0] = bgra.b;
                scaled[di + 1] = bgra.g;
                scaled[di + 2] = bgra.r;
                scaled[di + 3] = 0xFF;
            }
        }

        slot.* = .{
            .slot_index = slot_index,
            .pixels = scaled,
            .width = SS_CARD_W,
            .height = SS_CARD_H,
            .loaded = true,
        };
    }

    /// Moves entries without pixel copies.
    pub fn moveEntryFrom(self: *ScreenshotCache, src: *const ScreenshotCache, src_slot: usize, dst_slot: usize) void {
        self.entries[dst_slot] = src.entries[src_slot];
    }
};

/// Interpolates four RGB565 samples into BGRA.
pub inline fn bilinearRgb565ToBgra(
    raw: []const u8,
    s00: usize,
    s10: usize,
    s01: usize,
    s11: usize,
    wx: f32,
    wy: f32,
    wx_inv: f32,
    wy_inv: f32,
) struct { b: u8, g: u8, r: u8 } {
    const p00 = expandRgb565(raw[s00], raw[s00 + 1]);
    const p10 = expandRgb565(raw[s10], raw[s10 + 1]);
    const p01 = expandRgb565(raw[s01], raw[s01 + 1]);
    const p11 = expandRgb565(raw[s11], raw[s11 + 1]);

    const r = @as(u8, @intFromFloat(@round(@min(
        @as(f32, @floatFromInt(p00.r)) * wx_inv * wy_inv +
            @as(f32, @floatFromInt(p10.r)) * wx * wy_inv +
            @as(f32, @floatFromInt(p01.r)) * wx_inv * wy +
            @as(f32, @floatFromInt(p11.r)) * wx * wy,
        255.0,
    ))));
    const g = @as(u8, @intFromFloat(@round(@min(
        @as(f32, @floatFromInt(p00.g)) * wx_inv * wy_inv +
            @as(f32, @floatFromInt(p10.g)) * wx * wy_inv +
            @as(f32, @floatFromInt(p01.g)) * wx_inv * wy +
            @as(f32, @floatFromInt(p11.g)) * wx * wy,
        255.0,
    ))));
    const b = @as(u8, @intFromFloat(@round(@min(
        @as(f32, @floatFromInt(p00.b)) * wx_inv * wy_inv +
            @as(f32, @floatFromInt(p10.b)) * wx * wy_inv +
            @as(f32, @floatFromInt(p01.b)) * wx_inv * wy +
            @as(f32, @floatFromInt(p11.b)) * wx * wy,
        255.0,
    ))));

    return .{ .b = b, .g = g, .r = r };
}

/// Expands little-endian RGB565 channels.
pub inline fn expandRgb565(lo: u8, hi: u8) struct { r: u8, g: u8, b: u8 } {
    const pixel: u16 = @as(u16, lo) | (@as(u16, hi) << 8);
    const r5: u8 = @truncate((pixel >> 11) & 0x1f);
    const g6: u8 = @truncate((pixel >> 5) & 0x3f);
    const b5: u8 = @truncate(pixel & 0x1f);
    const r8: u8 = (r5 << 3) | (r5 >> 2);
    const g8: u8 = (g6 << 2) | (g6 >> 4);
    const b8: u8 = (b5 << 3) | (b5 >> 2);
    return .{ .r = r8, .g = g8, .b = b8 };
}

test "expandRgb565: all-zero 0x0000" {
    const result = expandRgb565(0x00, 0x00);
    try std.testing.expectEqual(@as(u8, 0), result.r);
    try std.testing.expectEqual(@as(u8, 0), result.g);
    try std.testing.expectEqual(@as(u8, 0), result.b);
}

test "expandRgb565: all-ones 0xFFFF" {
    const result = expandRgb565(0xFF, 0xFF);
    try std.testing.expectEqual(@as(u8, 255), result.r);
    try std.testing.expectEqual(@as(u8, 255), result.g);
    try std.testing.expectEqual(@as(u8, 255), result.b);
}

test "expandRgb565: blue max 0x001F" {
    const result = expandRgb565(0x1F, 0x00);
    try std.testing.expectEqual(@as(u8, 0), result.r);
    try std.testing.expectEqual(@as(u8, 0), result.g);
    try std.testing.expectEqual(@as(u8, 255), result.b);
}

test "expandRgb565: green max 0x07E0" {
    const result = expandRgb565(0xE0, 0x07);
    try std.testing.expectEqual(@as(u8, 0), result.r);
    try std.testing.expectEqual(@as(u8, 255), result.g);
    try std.testing.expectEqual(@as(u8, 0), result.b);
}

test "expandRgb565: red max 0xF800" {
    const result = expandRgb565(0x00, 0xF8);
    try std.testing.expectEqual(@as(u8, 255), result.r);
    try std.testing.expectEqual(@as(u8, 0), result.g);
    try std.testing.expectEqual(@as(u8, 0), result.b);
}

test "expandRgb565: mid-range 0x8410" {
    const result = expandRgb565(0x10, 0x84);
    try std.testing.expectEqual(@as(u8, 132), result.r);
    try std.testing.expectEqual(@as(u8, 130), result.g);
    try std.testing.expectEqual(@as(u8, 132), result.b);
}

test "bilinearRgb565ToBgra: wx=0 wy=0 returns pure s00" {
    var raw: [8]u8 = .{
        0x00, 0x00,
        0xFF, 0xFF,
        0xFF, 0xFF,
        0xFF, 0xFF,
    };
    const result = bilinearRgb565ToBgra(&raw, 0, 2, 4, 6, 0.0, 0.0, 1.0, 1.0);
    try std.testing.expectEqual(@as(u8, 0), result.r);
    try std.testing.expectEqual(@as(u8, 0), result.g);
    try std.testing.expectEqual(@as(u8, 0), result.b);
}

test "bilinearRgb565ToBgra: wx=1 wy=0 returns pure s10" {
    var raw: [8]u8 = .{
        0x00, 0x00,
        0xFF, 0xFF,
        0xFF, 0xFF,
        0xFF, 0xFF,
    };
    const result = bilinearRgb565ToBgra(&raw, 0, 2, 4, 6, 1.0, 0.0, 0.0, 1.0);
    try std.testing.expectEqual(@as(u8, 255), result.r);
    try std.testing.expectEqual(@as(u8, 255), result.g);
    try std.testing.expectEqual(@as(u8, 255), result.b);
}

test "bilinearRgb565ToBgra: wx=0 wy=1 returns pure s01" {
    var raw: [8]u8 = .{
        0x00, 0x00,
        0xFF, 0xFF,
        0xFF, 0xFF,
        0xFF, 0xFF,
    };
    const result = bilinearRgb565ToBgra(&raw, 0, 2, 4, 6, 0.0, 1.0, 1.0, 0.0);
    try std.testing.expectEqual(@as(u8, 255), result.r);
    try std.testing.expectEqual(@as(u8, 255), result.g);
    try std.testing.expectEqual(@as(u8, 255), result.b);
}

test "bilinearRgb565ToBgra: wx=1 wy=1 returns pure s11" {
    var raw: [8]u8 = .{
        0x00, 0x00,
        0xFF, 0xFF,
        0xFF, 0xFF,
        0xFF, 0xFF,
    };
    const result = bilinearRgb565ToBgra(&raw, 0, 2, 4, 6, 1.0, 1.0, 0.0, 0.0);
    try std.testing.expectEqual(@as(u8, 255), result.r);
    try std.testing.expectEqual(@as(u8, 255), result.g);
    try std.testing.expectEqual(@as(u8, 255), result.b);
}

test "bilinearRgb565ToBgra: all white homogeneous weighted" {
    var raw: [8]u8 = .{
        0xFF, 0xFF,
        0xFF, 0xFF,
        0xFF, 0xFF,
        0xFF, 0xFF,
    };
    const result = bilinearRgb565ToBgra(&raw, 0, 2, 4, 6, 0.5, 0.5, 0.5, 0.5);
    try std.testing.expectEqual(@as(u8, 255), result.r);
    try std.testing.expectEqual(@as(u8, 255), result.g);
    try std.testing.expectEqual(@as(u8, 255), result.b);
}

test "bilinearRgb565ToBgra: 4-corner interpolation mix" {
    var raw: [8]u8 = .{
        0x00, 0x00,
        0x00, 0xF8,
        0xE0, 0x07,
        0x1F, 0x00,
    };
    const result = bilinearRgb565ToBgra(&raw, 0, 2, 4, 6, 0.5, 0.5, 0.5, 0.5);
    try std.testing.expectEqual(@as(u8, 64), result.r);
    try std.testing.expectEqual(@as(u8, 64), result.g);
    try std.testing.expectEqual(@as(u8, 64), result.b);
}

test "loadScreenshot: Restore slot reads restore screenshot" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GBA/Game");

    const raw_len: usize = 752 * 560 * 2;
    const raw = try std.testing.allocator.alloc(u8, raw_len);
    defer std.testing.allocator.free(raw);
    @memset(raw, 0);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "GBA/Game/restore.screenshot.raw", .data = raw });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var cache = ScreenshotCache.init(std.testing.allocator);
    defer cache.deinit();
    cache.root_path = root_buf[0..root_len];

    var entry: ScreenshotEntry = undefined;
    cache.loadScreenshot(std.testing.io, &entry, 0, 0, .{ .system_tag = "GBA", .stem = "Game" });
    defer if (entry.pixels) |pixels| std.testing.allocator.free(pixels);
    try std.testing.expect(entry.loaded);
    try std.testing.expect(entry.pixels != null);
}
