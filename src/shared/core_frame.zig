//! Versioned storage for packed, unmodified software frames from a libretro core.

const std = @import("std");

pub const record_magic = "ARFR";
pub const record_version: u16 = 1;
pub const header_size: usize = 24;

/// Identifies the core's native software-frame pixel representation.
pub const PixelFormat = enum(u8) {
    rgb565 = 1,
    xrgb8888 = 2,

    pub fn bytesPerPixel(self: PixelFormat) usize {
        return switch (self) {
            .rgb565 => 2,
            .xrgb8888 => 4,
        };
    }
};

/// Borrows a packed row-major core frame without source-pitch padding.
pub const FrameView = struct {
    width: u32,
    height: u32,
    format: PixelFormat,
    pixels: []const u8,
};

/// Owns the packed pixels decoded from a frame record.
pub const OwnedFrame = struct {
    width: u32 = 0,
    height: u32 = 0,
    format: PixelFormat = .rgb565,
    pixels: []u8 = &.{},

    pub fn deinit(self: *OwnedFrame, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        self.* = .{};
    }

    pub fn view(self: *const OwnedFrame) FrameView {
        return .{
            .width = self.width,
            .height = self.height,
            .format = self.format,
            .pixels = self.pixels,
        };
    }
};

fn expectedPayloadSize(width: u32, height: u32, format: PixelFormat) !usize {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    const row_bytes = try std.math.mul(usize, @as(usize, width), format.bytesPerPixel());
    return std.math.mul(usize, row_bytes, @as(usize, height));
}

/// Encodes a packed frame with a fixed little-endian ARFR v1 header.
pub fn encode(allocator: std.mem.Allocator, frame: FrameView) ![]u8 {
    const payload_size = try expectedPayloadSize(frame.width, frame.height, frame.format);
    if (frame.pixels.len != payload_size) return error.PayloadLengthMismatch;

    const record_size = try std.math.add(usize, header_size, payload_size);
    const encoded = try allocator.alloc(u8, record_size);
    errdefer allocator.free(encoded);

    @memcpy(encoded[0..4], record_magic);
    std.mem.writeInt(u16, encoded[4..6], record_version, .little);
    encoded[6] = @intFromEnum(frame.format);
    encoded[7] = 0;
    std.mem.writeInt(u32, encoded[8..12], frame.width, .little);
    std.mem.writeInt(u32, encoded[12..16], frame.height, .little);
    std.mem.writeInt(u64, encoded[16..24], @intCast(payload_size), .little);
    @memcpy(encoded[header_size..], frame.pixels);
    return encoded;
}

fn parseRecord(
    bytes: []const u8,
    max_width: u32,
    max_height: u32,
) !FrameView {
    if (bytes.len < header_size) return error.TruncatedHeader;
    if (!std.mem.eql(u8, bytes[0..4], record_magic)) return error.InvalidMagic;
    if (std.mem.readInt(u16, bytes[4..6], .little) != record_version) return error.UnsupportedVersion;
    if (bytes[7] != 0) return error.InvalidReservedByte;

    const format: PixelFormat = switch (bytes[6]) {
        @intFromEnum(PixelFormat.rgb565) => .rgb565,
        @intFromEnum(PixelFormat.xrgb8888) => .xrgb8888,
        else => return error.UnsupportedPixelFormat,
    };
    const width = std.mem.readInt(u32, bytes[8..12], .little);
    const height = std.mem.readInt(u32, bytes[12..16], .little);
    if (width == 0 or height == 0 or width > max_width or height > max_height) {
        return error.InvalidDimensions;
    }

    const payload_size = try expectedPayloadSize(width, height, format);
    const stored_payload_size = std.mem.readInt(u64, bytes[16..24], .little);
    if (stored_payload_size != @as(u64, @intCast(payload_size))) return error.PayloadLengthMismatch;
    const record_size = try std.math.add(usize, header_size, payload_size);
    if (bytes.len != record_size) return error.InvalidRecordLength;

    return .{
        .width = width,
        .height = height,
        .format = format,
        .pixels = bytes[header_size..],
    };
}

/// Validates a complete frame record and borrows its packed pixel payload.
pub fn decodeView(bytes: []const u8, max_width: u32, max_height: u32) !FrameView {
    return parseRecord(bytes, max_width, max_height);
}

/// Validates and decodes a complete frame record within caller-supplied limits.
pub fn decode(
    allocator: std.mem.Allocator,
    bytes: []const u8,
    max_width: u32,
    max_height: u32,
) !OwnedFrame {
    const frame = try parseRecord(bytes, max_width, max_height);

    const pixels = try allocator.alloc(u8, frame.pixels.len);
    errdefer allocator.free(pixels);
    @memcpy(pixels, frame.pixels);
    return .{
        .width = frame.width,
        .height = frame.height,
        .format = frame.format,
        .pixels = pixels,
    };
}

test "frame record round trips packed RGB565 pixels" {
    const source = [_]u8{ 0x34, 0x12, 0xcd, 0xab };
    const encoded = try encode(std.testing.allocator, .{
        .width = 2,
        .height = 1,
        .format = .rgb565,
        .pixels = &source,
    });
    defer std.testing.allocator.free(encoded);

    const decoded = try decodeView(encoded, 8, 8);
    try std.testing.expectEqual(@as(u32, 2), decoded.width);
    try std.testing.expectEqual(@as(u32, 1), decoded.height);
    try std.testing.expectEqual(PixelFormat.rgb565, decoded.format);
    try std.testing.expectEqualSlices(u8, &source, decoded.pixels);
}

test "frame record round trips packed XRGB8888 pixels" {
    const source = [_]u8{ 0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00 };
    const encoded = try encode(std.testing.allocator, .{
        .width = 2,
        .height = 1,
        .format = .xrgb8888,
        .pixels = &source,
    });
    defer std.testing.allocator.free(encoded);

    var owned = try decode(std.testing.allocator, encoded, 8, 8);
    defer owned.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 2), owned.width);
    try std.testing.expectEqual(@as(u32, 1), owned.height);
    try std.testing.expectEqual(PixelFormat.xrgb8888, owned.format);
    try std.testing.expectEqualSlices(u8, &source, owned.pixels);
}

test "frame record rejects malformed metadata and lengths" {
    const encoded = try encode(std.testing.allocator, .{
        .width = 1,
        .height = 1,
        .format = .rgb565,
        .pixels = &[_]u8{ 0x34, 0x12 },
    });
    defer std.testing.allocator.free(encoded);

    var malformed = try std.testing.allocator.dupe(u8, encoded);
    defer std.testing.allocator.free(malformed);
    malformed[7] = 1;
    try std.testing.expectError(error.InvalidReservedByte, decodeView(malformed, 8, 8));

    @memcpy(malformed, encoded);
    malformed[6] = 3;
    try std.testing.expectError(error.UnsupportedPixelFormat, decodeView(malformed, 8, 8));

    try std.testing.expectError(error.InvalidRecordLength, decodeView(encoded[0 .. encoded.len - 1], 8, 8));

    try std.testing.expectError(error.PayloadLengthMismatch, encode(std.testing.allocator, .{
        .width = 1,
        .height = 1,
        .format = .rgb565,
        .pixels = &[_]u8{0x34},
    }));
}
