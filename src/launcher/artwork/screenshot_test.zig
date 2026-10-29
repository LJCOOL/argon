//! Exercises screenshot behavior and regression cases.

const subject = @import("screenshot.zig");
const core_frame = subject.TestAccess.core_frame;
const device = subject.TestAccess.device;
const loadScreenshotBg = subject.loadScreenshotBg;
const std = @import("std");
const z2d = subject.TestAccess.z2d;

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

test "loadScreenshotBg: composes an unmodified native XRGB core frame" {
    const encoded = try core_frame.encode(std.testing.allocator, .{
        .width = 1,
        .height = 1,
        .format = .xrgb8888,
        .pixels = &[_]u8{ 0x33, 0x22, 0x11, 0x00 },
    });
    defer std.testing.allocator.free(encoded);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "native.raw", .data = encoded });
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const path = try tempScreenshotPath(&tmp, &path_buf, "native.raw");
    const pixel_count = @as(usize, device.config.screen_width) * device.config.screen_height;
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);

    try std.testing.expect(loadScreenshotBg(std.testing.allocator, pixels, path, 0x000000));
    const expected = z2d.pixel.ARGB{ .r = 6, .g = 13, .b = 20, .a = 0xff };
    try std.testing.expectEqual(expected, pixels[0]);
    try std.testing.expectEqual(expected, pixels[pixels.len - 1]);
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

test "loadScreenshotBg: legacy raw pixels follow panel order" {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    const raw = try std.testing.allocator.alloc(u8, pixel_count * 2);
    defer std.testing.allocator.free(raw);
    @memset(raw, 0);
    // First physical pixel is pure red, last is pure blue.
    raw[0] = 0x00;
    raw[1] = 0xF8;
    raw[raw.len - 2] = 0x1F;
    raw[raw.len - 1] = 0x00;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "legacy.raw", .data = raw });
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const path = try tempScreenshotPath(&tmp, &path_buf, "legacy.raw");
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);

    inline for ([_]device.PanelOrientation{ .rotated_180, .upright }) |panel| {
        try std.testing.expect(subject.TestAccess.loadScreenshotBgFor(panel, std.testing.allocator, pixels, path, 0x000000));
        const red_index = if (panel == .rotated_180) pixel_count - 1 else 0;
        const blue_index = pixel_count - 1 - red_index;
        try std.testing.expect(pixels[red_index].r > 0);
        try std.testing.expectEqual(@as(u8, 0), pixels[red_index].b);
        try std.testing.expect(pixels[blue_index].b > 0);
        try std.testing.expectEqual(@as(u8, 0), pixels[blue_index].r);
    }
}

test "blendRenderedBackgroundInto matches in-place blend and preserves source" {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    const src = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(src);
    const expected = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(expected);
    const dst = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(dst);
    for (src, 0..) |*pixel, index| pixel.* = .{ .r = @truncate(index), .g = @truncate(index >> 3), .b = 0x80, .a = 0xff };

    for ([_]u32{ 0xff101820, 0xffe8e0d0 }) |theme| {
        @memcpy(expected, src);
        try std.testing.expect(subject.blendRenderedBackground(expected, theme));
        const before = src[7];
        try std.testing.expect(subject.blendRenderedBackgroundInto(dst, src, theme));
        try std.testing.expectEqualSlices(z2d.pixel.ARGB, expected, dst);
        try std.testing.expectEqual(before, src[7]);
    }
}

test "blendRenderedBackgroundInto rejects wrong length" {
    var src = [_]z2d.pixel.ARGB{.{ .r = 1, .g = 2, .b = 3, .a = 0xff }};
    var dst = [_]z2d.pixel.ARGB{.{ .r = 0, .g = 0, .b = 0, .a = 0 }};
    try std.testing.expect(!subject.blendRenderedBackgroundInto(&dst, &src, 0xff000000));
}
