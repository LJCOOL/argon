//! Validates borrowed core frames, packs active rows, and computes deterministic hashes.

const std = @import("std");
const device = @import("device");
const libretro = @import("libretro.zig");
const video_state = @import("video_state.zig");
const benchmark_hash_offset: u64 = 1469598103934665603;
const benchmark_hash_prime: u64 = 1099511628211;

/// Describes borrowed software pixels with dimensions, pitch, and raw format.
pub const SoftwareFrame = struct {
    bytes: [*]const u8,
    width: u32,
    height: u32,
    pitch: usize,
    bytes_per_pixel: usize,
    format: video_state.RawCoreFormat,
};

/// Copies active rows into packed storage; assume both spans fit the supplied geometry.
pub fn copyRawCoreFrame(
    destination: []u8,
    source: []const u8,
    source_pitch: usize,
    width: u32,
    height: u32,
    bytes_per_pixel: usize,
) void {
    if (width == 0 or height == 0) return;

    const row_bytes = @as(usize, width) * bytes_per_pixel;
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const source_offset = @as(usize, row) * source_pitch;
        const destination_offset = @as(usize, row) * row_bytes;
        @memcpy(
            destination[destination_offset..][0..row_bytes],
            source[source_offset..][0..row_bytes],
        );
    }
}

/// Rejects invalid formats, pitch, overflow, or insufficient optional storage.
pub fn validateSoftwareFrameSpan(frame: SoftwareFrame, storage_len: ?usize) bool {
    const expected_bytes_per_pixel: usize = switch (frame.format) {
        .rgb565 => 2,
        .xrgb8888 => 4,
    };
    if (frame.width == 0 or frame.height == 0 or frame.bytes_per_pixel != expected_bytes_per_pixel) return false;
    const row_bytes = std.math.mul(usize, @as(usize, frame.width), expected_bytes_per_pixel) catch return false;
    if (frame.pitch < row_bytes or frame.pitch % expected_bytes_per_pixel != 0 or frame.pitch > std.math.maxInt(u32)) return false;
    const span = std.math.mul(usize, frame.pitch, @as(usize, frame.height)) catch return false;
    if (storage_len) |available| if (span > available) return false;
    return true;
}

/// Returns a validated software descriptor; rejects unsupported formats, sentinel pointers, and malformed dimensions or pitch.
pub fn validateSoftwareFrame(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
    pixel_format: u32,
) ?SoftwareFrame {
    const ptr = data orelse return null;
    if (@intFromPtr(ptr) == std.math.maxInt(usize)) return null;

    const format: video_state.RawCoreFormat = switch (pixel_format) {
        libretro.RETRO_PIXEL_FORMAT_XRGB8888 => .xrgb8888,
        libretro.RETRO_PIXEL_FORMAT_RGB565 => .rgb565,
        else => return null,
    };
    const w: u32 = @intCast(width);
    const h: u32 = @intCast(height);
    if (w == 0 or h == 0 or w > device.config.screen_width * 4 or h > device.config.screen_height * 4) return null;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(ptr),
        .width = w,
        .height = h,
        .pitch = pitch,
        .bytes_per_pixel = if (format == .xrgb8888) 4 else 2,
        .format = format,
    };
    if (!validateSoftwareFrameSpan(frame, null)) return null;
    return frame;
}

fn benchmarkHashMixByte(hash: *u64, byte: u8) void {
    hash.* ^= byte;
    hash.* *%= benchmark_hash_prime;
}

fn benchmarkHashMixU32(hash: *u64, value: u32) void {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, value, .little);
    for (bytes) |byte| benchmarkHashMixByte(hash, byte);
}

/// Hashes dimensions, pixel size, and active row bytes without source padding; assume a validated frame.
pub fn benchmarkFrameHash(frame: SoftwareFrame) u64 {
    var hash = benchmark_hash_offset;
    benchmarkHashMixU32(&hash, frame.width);
    benchmarkHashMixU32(&hash, frame.height);
    benchmarkHashMixU32(&hash, @intCast(frame.bytes_per_pixel));

    const row_bytes = frame.width * frame.bytes_per_pixel;
    var row: u32 = 0;
    while (row < frame.height) : (row += 1) {
        const row_start = @as(usize, row) * frame.pitch;
        for (frame.bytes[row_start..][0..row_bytes]) |byte| benchmarkHashMixByte(&hash, byte);
    }
    return hash;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const libretro = ModuleTestOwner.libretro;
} else struct {};

/// Writes the scanline row lookup for the configured panel orientation.
pub fn fillScanlineRows(
    destination: []u32,
    frame_height: u32,
    y_offset: u32,
    safe_h: u32,
    row_lut: []const u32,
) void {
    fillScanlineRowsFor(device.config.panel_orientation, destination, frame_height, y_offset, safe_h, row_lut);
}

/// Writes the scanline row lookup for `orientation`; ignores invalid geometry.
pub fn fillScanlineRowsFor(
    comptime orientation: device.PanelOrientation,
    destination: []u32,
    frame_height: u32,
    y_offset: u32,
    safe_h: u32,
    row_lut: []const u32,
) void {
    if (frame_height == 0 or destination.len < frame_height or safe_h == 0 or
        @as(usize, @intCast(safe_h)) > row_lut.len or y_offset > frame_height or
        safe_h > frame_height - y_offset)
    {
        return;
    }

    @memset(destination[0..frame_height], 0);
    const dst_y = device.panel_order.rect(orientation, .{ .x = 0, .y = y_offset, .width = 1, .height = safe_h }, 1, frame_height).y;
    var destination_row: u32 = 0;
    while (destination_row < safe_h) : (destination_row += 1) {
        const source_row = row_lut[device.panel_order.index(orientation, destination_row, safe_h)];
        destination[dst_y + destination_row] = source_row;
    }
}
