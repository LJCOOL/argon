//! Loads raw screenshots for launcher backgrounds and foreground cards.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const log = @import("log");

/// Tracks foreground screenshot changes for cache invalidation.
pub var save_epoch: u64 = 0;

/// Loads RGB565 into caller-owned ARGB storage.
pub fn loadScreenshotBg(allocator: std.mem.Allocator, buf: []z2d.pixel.ARGB, path: [:0]const u8, background: u32) bool {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    const expected_bytes = pixel_count * 2;
    if (buf.len != pixel_count) {
        log.err("loadScreenshotBg: pixel buffer size mismatch");
        return false;
    }

    const io = std.Io.Threaded.global_single_threaded.io();
    var file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch {
        log.err("loadScreenshotBg: open failed");
        return false;
    };
    defer file.close(io);

    const raw = allocator.alloc(u8, expected_bytes + 1) catch {
        log.err("loadScreenshotBg: alloc failed");
        return false;
    };
    defer allocator.free(raw);

    const total = file.readPositionalAll(io, raw, 0) catch {
        log.err("loadScreenshotBg: short read or I/O error");
        return false;
    };
    if (total != expected_bytes) {
        log.err("loadScreenshotBg: size mismatch");
        return false;
    }

    const bg_r = @as(u32, background >> 16) & 0xFF;
    const bg_g = @as(u32, background >> 8) & 0xFF;
    const bg_b = @as(u32, background >> 0) & 0xFF;
    const bg_brightness = (bg_r + bg_g + bg_b) / 3;
    const need_dim = bg_brightness < 100;
    var i: usize = 0;
    while (i < buf.len) : (i += 1) {
        const pixel: u16 = @as(u16, raw[i * 2]) | (@as(u16, raw[i * 2 + 1]) << 8);
        const r5: u8 = @truncate((pixel >> 11) & 0x1f);
        const g6: u8 = @truncate((pixel >> 5) & 0x3f);
        const b5: u8 = @truncate(pixel & 0x1f);
        const r8: u8 = (r5 << 3) | (r5 >> 2);
        const g8: u8 = (g6 << 2) | (g6 >> 4);
        const b8: u8 = (b5 << 3) | (b5 >> 2);
        const blended_r = 255 - (@as(u32, 255 - r8) * (255 - bg_r)) / 255;
        const blended_g = 255 - (@as(u32, 255 - g8) * (255 - bg_g)) / 255;
        const blended_b = 255 - (@as(u32, 255 - b8) * (255 - bg_b)) / 255;
        buf[i] = z2d.pixel.ARGB{
            .r = @as(u8, @truncate(blended_r)),
            .g = @as(u8, @truncate(blended_g)),
            .b = @as(u8, @truncate(blended_b)),
            .a = 0xff,
        };
        if (need_dim) {
            buf[i].r = @intFromFloat(@as(f32, @floatFromInt(buf[i].r)) * 0.4);
            buf[i].g = @intFromFloat(@as(f32, @floatFromInt(buf[i].g)) * 0.4);
            buf[i].b = @intFromFloat(@as(f32, @floatFromInt(buf[i].b)) * 0.4);
        }
    }
    return true;
}

/// Returns `name` without its final extension.
pub fn romStem(name: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name;
    return name[0..dot];
}

/// Formats save-slot screenshot paths.
pub fn slotScreenshotPath(path_buf: *[512]u8, tag: []const u8, stem: []const u8, slot_number: u8) ?[:0]const u8 {
    if (slot_number == 0) {
        return std.fmt.bufPrintZ(path_buf, "{s}/{s}/{s}/restore.screenshot.raw", .{ device.savestates_path, tag, stem }) catch null;
    }
    return std.fmt.bufPrintZ(path_buf, "{s}/{s}/{s}/manual_{d:0>2}.screenshot.raw", .{ device.savestates_path, tag, stem, slot_number }) catch null;
}

/// Formats autosave paths.
pub fn autosaveScreenshotPath(path_buf: *[512]u8, tag: []const u8, stem: []const u8) ?[:0]const u8 {
    return std.fmt.bufPrintZ(path_buf, "{s}/{s}/{s}.screenshot.raw", .{ device.savestates_path, tag, stem }) catch null;
}

fn tempScreenshotPath(tmp: *std.testing.TmpDir, path_buf: []u8, name: []const u8) ![:0]const u8 {
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    return std.fmt.bufPrintZ(path_buf, "{s}/{s}", .{ root_buf[0..root_len], name });
}

fn expectUnchangedInvalidScreenshot(data: []const u8) !void {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "invalid.raw", .data = data });

    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const path = try tempScreenshotPath(&tmp, &path_buf, "invalid.raw");
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);
    const sentinel = z2d.pixel.ARGB{ .r = 0x12, .g = 0x34, .b = 0x56, .a = 0x78 };
    @memset(pixels, sentinel);

    try std.testing.expect(!loadScreenshotBg(std.testing.allocator, pixels, path, 0xFFFFFFFF));
    for (pixels) |pixel| try std.testing.expectEqual(sentinel, pixel);
}

test "loadScreenshotBg: loads a complete raw screenshot" {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    const expected_bytes = pixel_count * 2;
    const raw = try std.testing.allocator.alloc(u8, expected_bytes);
    defer std.testing.allocator.free(raw);
    @memset(raw, 0xFF);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "valid.raw", .data = raw });
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const path = try tempScreenshotPath(&tmp, &path_buf, "valid.raw");
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);

    try std.testing.expect(loadScreenshotBg(std.testing.allocator, pixels, path, 0xFFFFFFFF));
    for (pixels) |pixel| {
        try std.testing.expectEqual(z2d.pixel.ARGB{ .r = 0xFF, .g = 0xFF, .b = 0xFF, .a = 0xFF }, pixel);
    }
}

test "loadScreenshotBg: rejects a missing raw screenshot" {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const path = try tempScreenshotPath(&tmp, &path_buf, "missing.raw");

    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);
    const sentinel = z2d.pixel.ARGB{ .r = 1, .g = 2, .b = 3, .a = 4 };
    @memset(pixels, sentinel);
    try std.testing.expect(!loadScreenshotBg(std.testing.allocator, pixels, path, 0xFFFFFFFF));
    for (pixels) |pixel| try std.testing.expectEqual(sentinel, pixel);
}

test "loadScreenshotBg: rejects a truncated raw screenshot" {
    try expectUnchangedInvalidScreenshot(&[_]u8{0xFF});
}

test "loadScreenshotBg: rejects an oversized raw screenshot" {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    const raw = try std.testing.allocator.alloc(u8, pixel_count * 2 + 1);
    defer std.testing.allocator.free(raw);
    @memset(raw, 0xFF);
    try expectUnchangedInvalidScreenshot(raw);
}

test "slotScreenshotPath: formats 1-based manual slots" {
    var path_buf: [512]u8 = undefined;
    var expected_buf: [512]u8 = undefined;

    const path1 = slotScreenshotPath(&path_buf, "NES", "super-mario-bros", 1);
    const expected1 = std.fmt.bufPrint(&expected_buf, "{s}/NES/super-mario-bros/manual_01.screenshot.raw", .{device.savestates_path}) catch unreachable;
    try std.testing.expectEqualStrings(expected1, path1 orelse "");

    const path10 = slotScreenshotPath(&path_buf, "NES", "super-mario-bros", 10);
    const expected10 = std.fmt.bufPrint(&expected_buf, "{s}/NES/super-mario-bros/manual_10.screenshot.raw", .{device.savestates_path}) catch unreachable;
    try std.testing.expectEqualStrings(expected10, path10 orelse "");
}

test "slotScreenshotPath: zero slot formats the Restore screenshot" {
    var path_buf: [512]u8 = undefined;
    var expected_buf: [512]u8 = undefined;
    const path = slotScreenshotPath(&path_buf, "NES", "super-mario-bros", 0);
    const expected = std.fmt.bufPrint(&expected_buf, "{s}/NES/super-mario-bros/restore.screenshot.raw", .{device.savestates_path}) catch unreachable;
    try std.testing.expectEqualStrings(expected, path orelse "");
}

test "autosaveScreenshotPath: formats the foreground autosave card path" {
    var path_buf: [512]u8 = undefined;
    var expected_buf: [512]u8 = undefined;
    const path = autosaveScreenshotPath(&path_buf, "GBA", "metroid-fusion");
    const expected = std.fmt.bufPrint(&expected_buf, "{s}/GBA/metroid-fusion.screenshot.raw", .{device.savestates_path}) catch unreachable;
    try std.testing.expectEqualStrings(expected, path orelse "");
}
