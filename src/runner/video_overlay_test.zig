//! Exercises video overlay behavior and regression cases.

const subject = @import("video_overlay.zig");
const device = @import("device");
const OverlaySpan = subject.TestAccess.OverlaySpan;
const decodeOverlay = subject.decodeOverlay;
const preprocessOverlay = subject.preprocessOverlay;
const std = @import("std");

test "preprocessOverlay preserves nonzero source alpha in reversed staging order" {
    const rgba = [_]u8{
        0xff, 0x00, 0x00, 0xff,
        0x00, 0xff, 0x00, 0x00,
        0x00, 0x00, 0xff, 0x7f,
    };
    const overlay = try preprocessOverlay(std.testing.allocator, &rgba, 3, 1);
    defer {
        std.testing.allocator.free(overlay.spans);
        std.testing.allocator.free(overlay.pixels);
    }

    try std.testing.expectEqual(@as(usize, 2), overlay.spans.len);
    try std.testing.expectEqual(OverlaySpan{ .dst_offset = 0, .len = 1, .pixels_offset = 0 }, overlay.spans[0]);
    try std.testing.expectEqual(OverlaySpan{ .dst_offset = 2, .len = 1, .pixels_offset = 1 }, overlay.spans[1]);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 0x7f0000ff, 0xffff0000 }, overlay.pixels);
}

test "overlay decoding preserves outcomes and releases allocations" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    try tmp.dir.writeFile(io, .{ .sub_path = "display.png", .data = @embedFile("video_overlay_testdata/display_overlay.png") });
    try tmp.dir.writeFile(io, .{ .sub_path = "small.png", .data = @embedFile("video_overlay_testdata/wrong_size_overlay.png") });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(io, &root_buf);
    const display_path = try std.fmt.allocPrintSentinel(allocator, "{s}/display.png", .{root_buf[0..root_len]}, 0);
    defer allocator.free(display_path);
    const small_path = try std.fmt.allocPrintSentinel(allocator, "{s}/small.png", .{root_buf[0..root_len]}, 0);
    defer allocator.free(small_path);
    const missing_path = try std.fmt.allocPrintSentinel(allocator, "{s}/missing.png", .{root_buf[0..root_len]}, 0);
    defer allocator.free(missing_path);
    const loaded = switch (decodeOverlay(allocator, display_path.ptr)) {
        .loaded => |data| data,
        else => return error.ExpectedLoadedOverlay,
    };
    defer allocator.free(loaded.spans);
    defer allocator.free(loaded.pixels);
    try std.testing.expectEqual(@as(usize, 560), loaded.spans.len);
    try std.testing.expectEqual(@as(usize, 752 * 560), loaded.pixels.len);
    try std.testing.expectEqual(@as(u32, 0xffffffff), loaded.pixels[0]);
    try std.testing.expect(decodeOverlay(allocator, missing_path.ptr) == .decode_failed);
    const wrong_size = switch (decodeOverlay(allocator, small_path.ptr)) {
        .wrong_size => |size| size,
        else => return error.ExpectedWrongSize,
    };
    try std.testing.expectEqual(@as(c_int, 16), wrong_size.width);
    try std.testing.expectEqual(@as(c_int, 24), wrong_size.height);
    for (0..2) |fail_index| {
        var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = fail_index });
        try std.testing.expect(decodeOverlay(failing.allocator(), display_path.ptr) == .allocation_failed);
        try std.testing.expect(failing.has_induced_failure);
    }
}

test "preprocessOverlayFor packs spans in each orientation's panel order" {
    const rgba = [_]u8{
        0xff, 0x00, 0x00, 0xff,
        0x00, 0xff, 0x00, 0x00,
        0x00, 0x00, 0xff, 0x7f,
    };
    inline for (@typeInfo(device.PanelOrientation).@"enum".fields) |field| {
        const orientation: device.PanelOrientation = @enumFromInt(field.value);
        const overlay = try subject.preprocessOverlayFor(orientation, std.testing.allocator, &rgba, 3, 1);
        defer {
            std.testing.allocator.free(overlay.spans);
            std.testing.allocator.free(overlay.pixels);
        }
        try std.testing.expectEqual(@as(usize, 2), overlay.spans.len);
        try std.testing.expectEqual(OverlaySpan{ .dst_offset = 0, .len = 1, .pixels_offset = 0 }, overlay.spans[0]);
        try std.testing.expectEqual(OverlaySpan{ .dst_offset = 2, .len = 1, .pixels_offset = 1 }, overlay.spans[1]);
        const expected = switch (orientation) {
            .rotated_180 => [_]u32{ 0x7f0000ff, 0xffff0000 },
            .upright => [_]u32{ 0xffff0000, 0x7f0000ff },
        };
        try std.testing.expectEqualSlices(u32, &expected, overlay.pixels);
    }
}

test "preprocessOverlayFor stores each staging offset from the oriented source pixel" {
    const width = 3;
    const height = 2;
    var rgba: [width * height * 4]u8 = undefined;
    for (0..width * height) |i| {
        rgba[i * 4 + 0] = @intCast(0x10 + i * 0x11);
        rgba[i * 4 + 1] = @intCast(0x80 + i * 0x07);
        rgba[i * 4 + 2] = @intCast(0x20 + i * 0x13);
        rgba[i * 4 + 3] = if (i == 0 or i == 1 or i == 3) 0 else @intCast(0x90 + i);
    }
    inline for (@typeInfo(device.PanelOrientation).@"enum".fields) |field| {
        const orientation: device.PanelOrientation = @enumFromInt(field.value);
        const overlay = try subject.preprocessOverlayFor(orientation, std.testing.allocator, &rgba, width, height);
        defer {
            std.testing.allocator.free(overlay.spans);
            std.testing.allocator.free(overlay.pixels);
        }
        for (0..height) |row| {
            for (0..width) |col| {
                const src_row = device.panel_order.index(orientation, row, height);
                const src_col = device.panel_order.index(orientation, col, width);
                const base = (src_row * width + src_col) * 4;
                const want: u32 = if (rgba[base + 3] == 0) 0 else @as(u32, rgba[base + 2]) |
                    (@as(u32, rgba[base + 1]) << 8) | (@as(u32, rgba[base]) << 16) | (@as(u32, rgba[base + 3]) << 24);
                try std.testing.expectEqual(want, subject.overlayPixelAt(overlay.spans, overlay.pixels, row * width + col));
            }
        }
    }
}
