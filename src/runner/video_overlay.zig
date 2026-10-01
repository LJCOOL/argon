//! Decodes overlay images and packs reversed alpha-preserving pixel spans.

const std = @import("std");
const device = @import("device");
const OverlaySpan = @import("video_state.zig").OverlaySpan;
const c_stbi = @cImport(@cInclude("stb_image.h"));

/// Owns packed overlay spans and pixels allocated by the caller-supplied allocator.
pub const OverlayData = struct {
    spans: []OverlaySpan,
    pixels: []u32,
};

/// Packs nontransparent RGBA runs in reversed display order; assume the input exactly matches the supplied dimensions.
pub fn preprocessOverlay(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) !OverlayData {
    const pixel_count = @as(usize, width) * height;
    std.debug.assert(rgba.len == pixel_count * 4);

    var span_count: usize = 0;
    var packed_pixel_count: usize = 0;
    var staging_row: u32 = 0;
    while (staging_row < height) : (staging_row += 1) {
        const screen_row = height - 1 - staging_row;
        var staging_col: u32 = 0;
        while (staging_col < width) {
            const screen_col = width - 1 - staging_col;
            const source_index = (@as(usize, screen_row) * width + screen_col) * 4;
            if (rgba[source_index + 3] == 0) {
                staging_col += 1;
                continue;
            }

            span_count += 1;
            while (staging_col < width) : (staging_col += 1) {
                const run_screen_col = width - 1 - staging_col;
                const run_source_index = (@as(usize, screen_row) * width + run_screen_col) * 4;
                if (rgba[run_source_index + 3] == 0) break;
                packed_pixel_count += 1;
            }
        }
    }

    const spans = try allocator.alloc(OverlaySpan, span_count);
    errdefer allocator.free(spans);
    const pixels = try allocator.alloc(u32, packed_pixel_count);
    errdefer allocator.free(pixels);

    var span_index: usize = 0;
    var pixel_index: usize = 0;
    staging_row = 0;
    while (staging_row < height) : (staging_row += 1) {
        const screen_row = height - 1 - staging_row;
        var staging_col: u32 = 0;
        while (staging_col < width) {
            const screen_col = width - 1 - staging_col;
            const source_index = (@as(usize, screen_row) * width + screen_col) * 4;
            if (rgba[source_index + 3] == 0) {
                staging_col += 1;
                continue;
            }

            const run_start = staging_col;
            const run_pixel_start = pixel_index;
            while (staging_col < width) : (staging_col += 1) {
                const run_screen_col = width - 1 - staging_col;
                const run_source_index = (@as(usize, screen_row) * width + run_screen_col) * 4;
                if (rgba[run_source_index + 3] == 0) break;
                pixels[pixel_index] = @as(u32, rgba[run_source_index + 2]) |
                    (@as(u32, rgba[run_source_index + 1]) << 8) |
                    (@as(u32, rgba[run_source_index]) << 16) |
                    (@as(u32, rgba[run_source_index + 3]) << 24);
                pixel_index += 1;
            }
            spans[span_index] = .{
                .dst_offset = staging_row * width + run_start,
                .len = staging_col - run_start,
                .pixels_offset = @intCast(run_pixel_start),
            };
            span_index += 1;
        }
    }

    return .{ .spans = spans, .pixels = pixels };
}

/// Returns the packed overlay pixel at a destination offset, or transparent black outside stored spans.
pub fn overlayPixelAt(spans: []const OverlaySpan, pixels: []const u32, offset: usize) u32 {
    var low: usize = 0;
    var high: usize = spans.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const span = spans[middle];
        const start = @as(usize, span.dst_offset);
        if (offset < start) {
            high = middle;
        } else if (offset - start >= span.len) {
            low = middle + 1;
        } else {
            const pixel_index = @as(usize, span.pixels_offset) + (offset - start);
            return if (pixel_index < pixels.len) pixels[pixel_index] else 0;
        }
    }
    return 0;
}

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

/// Classifies decoding without changing caller overlay policy or log messages.
pub const DecodeResult = union(enum) {
    loaded: OverlayData,
    decode_failed,
    wrong_size: struct { width: c_int, height: c_int },
    allocation_failed,
};

/// Decodes a display-sized image; assume a NUL-terminated path. Loaded arrays belong to the supplied allocator.
pub fn decodeOverlay(allocator: std.mem.Allocator, path: [*]const u8) DecodeResult {
    var width: c_int = 0;
    var height: c_int = 0;
    var channels: c_int = 0;
    const decoded = c_stbi.stbi_load(path, &width, &height, &channels, 4);
    if (decoded == null) return .decode_failed;
    defer c_stbi.stbi_image_free(decoded);
    if (width != @as(c_int, @intCast(device.config.screen_width)) or
        height != @as(c_int, @intCast(device.config.screen_height)))
    {
        return .{ .wrong_size = .{ .width = width, .height = height } };
    }
    const overlay = preprocessOverlay(
        allocator,
        decoded[0 .. device.config.screen_width * device.config.screen_height * 4],
        device.config.screen_width,
        device.config.screen_height,
    ) catch return .allocation_failed;
    return .{ .loaded = overlay };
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
