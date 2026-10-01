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

test "copyRawCoreFrame packs active rows without source padding" {
    const source = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0xee, 0xef,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0xfe, 0xff,
    };
    var destination = [_]u8{0xa5} ** 20;
    const expected = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18,
        0xa5, 0xa5, 0xa5, 0xa5,
    };

    copyRawCoreFrame(destination[0..], source[0..], 10, 2, 2, 4);

    try std.testing.expectEqualSlices(u8, &expected, &destination);
}

test "copyRawCoreFrame leaves the destination unchanged for empty dimensions" {
    const source = [_]u8{ 0x01, 0x02, 0x03, 0x04 };
    const expected = [_]u8{0xa5} ** 8;
    var destination = expected;

    copyRawCoreFrame(destination[0..], source[0..], 4, 0, 1, 4);
    copyRawCoreFrame(destination[0..], source[0..], 4, 1, 0, 4);

    try std.testing.expectEqualSlices(u8, &expected, &destination);
}

test "software frame validation rejects an overflowing presentation span" {
    const pixel: u32 = 0;
    const oversized_pitch = std.math.maxInt(usize) / 2 + 1;

    try std.testing.expect(validateSoftwareFrame(
        &pixel,
        1,
        2,
        oversized_pitch,
        libretro.RETRO_PIXEL_FORMAT_XRGB8888,
    ) == null);
}
