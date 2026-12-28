//! Decodes overlay images and packs alpha-preserving pixel spans in upright logical order.

const std = @import("std");
const device = @import("device");
const OverlaySpan = @import("video_state.zig").OverlaySpan;
const c_stbi = @cImport(@cInclude("stb_image.h"));

/// Owns packed overlay spans and pixels allocated by the caller-supplied allocator.
pub const OverlayData = struct {
    spans: []OverlaySpan,
    pixels: []u32,
};

/// Packs nontransparent RGBA runs in upright logical order; assume the input exactly matches the supplied dimensions.
/// Presenters turn the overlay for the panel when they blend it.
pub fn preprocessOverlay(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) !OverlayData {
    return preprocessOverlayFor(.upright, allocator, rgba, width, height);
}

/// Packs nontransparent RGBA runs in the given orientation's panel order; assume the input exactly matches the supplied dimensions.
pub fn preprocessOverlayFor(comptime orientation: device.PanelOrientation, allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) !OverlayData {
    const pixel_count = @as(usize, width) * height;
    std.debug.assert(rgba.len == pixel_count * 4);

    var span_count: usize = 0;
    var packed_pixel_count: usize = 0;
    var staging_row: u32 = 0;
    while (staging_row < height) : (staging_row += 1) {
        const screen_row: u32 = @intCast(device.panel_order.index(orientation, staging_row, height));
        var staging_col: u32 = 0;
        while (staging_col < width) {
            const screen_col: u32 = @intCast(device.panel_order.index(orientation, staging_col, width));
            const source_index = (@as(usize, screen_row) * width + screen_col) * 4;
            if (rgba[source_index + 3] == 0) {
                staging_col += 1;
                continue;
            }

            span_count += 1;
            while (staging_col < width) : (staging_col += 1) {
                const run_screen_col: u32 = @intCast(device.panel_order.index(orientation, staging_col, width));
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
        const screen_row: u32 = @intCast(device.panel_order.index(orientation, staging_row, height));
        var staging_col: u32 = 0;
        while (staging_col < width) {
            const screen_col: u32 = @intCast(device.panel_order.index(orientation, staging_col, width));
            const source_index = (@as(usize, screen_row) * width + screen_col) * 4;
            if (rgba[source_index + 3] == 0) {
                staging_col += 1;
                continue;
            }

            const run_start = staging_col;
            const run_pixel_start = pixel_index;
            while (staging_col < width) : (staging_col += 1) {
                const run_screen_col: u32 = @intCast(device.panel_order.index(orientation, staging_col, width));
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const OverlaySpan = ModuleTestOwner.OverlaySpan;
} else struct {};
