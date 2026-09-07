//! Loads and selects launcher screenshot backgrounds.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const browse = @import("browse");
const log = @import("log");
const linux = std.os.linux;

/// Tracks screenshot-selection changes for cache invalidation.
pub var save_epoch: u64 = 0;

/// Removes autosave; clears the caller buffer.
pub fn clearScreenshot(bg_pixels: *?[]z2d.pixel.ARGB) void {
    _ = linux.unlinkat(linux.AT.FDCWD, device.last_screenshot_path, 0);
    bg_pixels.* = null;
}

/// Loads RGB565 into caller-owned ARGB storage.
pub fn loadScreenshotBg(allocator: std.mem.Allocator, buf: []z2d.pixel.ARGB, path: [:0]const u8, background: u32) bool {
    const EXPECTED_BYTES: usize = device.config.screen_width * device.config.screen_height * 2;

    const fd_raw = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        log.err("loadScreenshotBg: open failed");
        return false;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    const raw = allocator.alloc(u8, EXPECTED_BYTES) catch {
        log.err("loadScreenshotBg: alloc failed");
        return false;
    };
    defer allocator.free(raw);

    var total: usize = 0;
    while (total < EXPECTED_BYTES) {
        const n: isize = @bitCast(linux.read(fd, raw.ptr + total, EXPECTED_BYTES - total));
        if (n <= 0) {
            log.err("loadScreenshotBg: short read or I/O error");
            return false;
        }
        total += @intCast(n);
    }
    if (total != EXPECTED_BYTES) {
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

/// Loads entry autosave and updates `bg`.
pub fn loadScreenshotForEntry(allocator: std.mem.Allocator, buf: []z2d.pixel.ARGB, bg: *?[]z2d.pixel.ARGB, entry: browse.RomEntry, background: u32) void {
    var ss_buf: [512]u8 = undefined;
    const stem = romStem(std.fs.path.basename(entry.file_path));
    if (std.fmt.bufPrintZ(&ss_buf, "{s}/{s}/{s}.screenshot.raw", .{ device.savestates_path, entry.system.tag, stem })) |ss_path| {
        bg.* = if (loadScreenshotBg(allocator, buf, ss_path, background)) buf else null;
    } else |_| {}
}

/// Returns `name` without its final extension.
pub fn romStem(name: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name;
    return name[0..dot];
}

/// Identifies the displayed slot screenshot.
pub const BgSource = enum { none, autosave, manual };

/// Selects the next slot-background operation.
pub const BgAction = enum { keep, load_manual, load_autosave };

/// Chooses manual, autosave, or unchanged loading.
pub fn decideSlotBg(is_occupied: bool, current: BgSource) BgAction {
    if (is_occupied) return .load_manual;
    if (current == .autosave) return .keep;
    return .load_autosave;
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

/// Loads manual screenshot into caller storage.
pub fn loadSlotScreenshotBg(allocator: std.mem.Allocator, buf: []z2d.pixel.ARGB, bg: *?[]z2d.pixel.ARGB, tag: []const u8, stem: []const u8, slot_number: u8, background: u32) bool {
    var path_buf: [512]u8 = undefined;
    const path = slotScreenshotPath(&path_buf, tag, stem, slot_number) orelse {
        bg.* = null;
        return false;
    };
    const ok = loadScreenshotBg(allocator, buf, path, background);
    bg.* = if (ok) buf else null;
    return ok;
}

/// Loads autosave into caller storage.
pub fn loadAutosaveScreenshotBg(allocator: std.mem.Allocator, buf: []z2d.pixel.ARGB, bg: *?[]z2d.pixel.ARGB, tag: []const u8, stem: []const u8, background: u32) bool {
    var path_buf: [512]u8 = undefined;
    const path = autosaveScreenshotPath(&path_buf, tag, stem) orelse {
        bg.* = null;
        return false;
    };
    const ok = loadScreenshotBg(allocator, buf, path, background);
    bg.* = if (ok) buf else null;
    return ok;
}

test "decideSlotBg: occupied slot with none current loads the manual screenshot (D-04)" {
    try std.testing.expectEqual(BgAction.load_manual, decideSlotBg(true, .none));
}

test "decideSlotBg: occupied slot always reloads manual even when manual is current (overwrite refresh, D-04)" {
    try std.testing.expectEqual(BgAction.load_manual, decideSlotBg(true, .manual));
}

test "decideSlotBg: occupied slot never trusts an autosave source (Pitfall 7)" {
    try std.testing.expectEqual(BgAction.load_manual, decideSlotBg(true, .autosave));
}

test "decideSlotBg: empty slot with autosave current keeps it (intra-session no-op, D-05/D-06)" {
    try std.testing.expectEqual(BgAction.keep, decideSlotBg(false, .autosave));
}

test "decideSlotBg: empty slot with stale manual current loads the autosave (D-05)" {
    try std.testing.expectEqual(BgAction.load_autosave, decideSlotBg(false, .manual));
}

test "decideSlotBg: empty slot with none current loads the autosave (entry-frame re-decision, D-08)" {
    try std.testing.expectEqual(BgAction.load_autosave, decideSlotBg(false, .none));
}

test "slotScreenshotPath: manual_{d:0>2} format with 1-based slot_number (Pitfall 3)" {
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

test "autosaveScreenshotPath: matches loadScreenshotForEntry format (screenshot.zig:104)" {
    var path_buf: [512]u8 = undefined;
    var expected_buf: [512]u8 = undefined;
    const path = autosaveScreenshotPath(&path_buf, "GBA", "metroid-fusion");
    const expected = std.fmt.bufPrint(&expected_buf, "{s}/GBA/metroid-fusion.screenshot.raw", .{device.savestates_path}) catch unreachable;
    try std.testing.expectEqualStrings(expected, path orelse "");
}
