//! Loads raw screenshots for launcher backgrounds.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const log = @import("log");
const core_frame = @import("core_frame");

/// Owns the encoded bytes that back a validated launcher source frame.
pub const CoreFrameRecord = struct {
    allocator: std.mem.Allocator,
    bytes: []u8,
    frame: core_frame.FrameView,

    /// Releases the encoded backing bytes; the frame view becomes invalid.
    pub fn deinit(self: *CoreFrameRecord) void {
        self.allocator.free(self.bytes);
    }
};

fn blendedPixel(r8: u8, g8: u8, b8: u8, background: u32, need_dim: bool) z2d.pixel.ARGB {
    const bg_r = (background >> 16) & 0xFF;
    const bg_g = (background >> 8) & 0xFF;
    const bg_b = background & 0xFF;
    var pixel = z2d.pixel.ARGB{
        .r = @truncate(255 - (@as(u32, 255 - r8) * (255 - bg_r)) / 255),
        .g = @truncate(255 - (@as(u32, 255 - g8) * (255 - bg_g)) / 255),
        .b = @truncate(255 - (@as(u32, 255 - b8) * (255 - bg_b)) / 255),
        .a = 0xff,
    };
    if (need_dim) {
        pixel.r = @intFromFloat(@as(f32, @floatFromInt(pixel.r)) * 0.4);
        pixel.g = @intFromFloat(@as(f32, @floatFromInt(pixel.g)) * 0.4);
        pixel.b = @intFromFloat(@as(f32, @floatFromInt(pixel.b)) * 0.4);
    }
    return pixel;
}

fn renderFrameBackground(frame: core_frame.FrameView, buf: []z2d.pixel.ARGB, background: u32, need_dim: bool) void {
    const Rgb = struct { r: u8, g: u8, b: u8 };
    const bytes_per_pixel = frame.format.bytesPerPixel();
    var dst_y: u32 = 0;
    while (dst_y < device.config.screen_height) : (dst_y += 1) {
        const src_y: u32 = @intCast((@as(u64, dst_y) * frame.height) / device.config.screen_height);
        var dst_x: u32 = 0;
        while (dst_x < device.config.screen_width) : (dst_x += 1) {
            const src_x: u32 = @intCast((@as(u64, dst_x) * frame.width) / device.config.screen_width);
            const pixel_index = (@as(usize, src_y) * @as(usize, frame.width) + @as(usize, src_x)) * bytes_per_pixel;
            const rgb: Rgb = switch (frame.format) {
                .rgb565 => blk: {
                    const value = std.mem.readInt(u16, frame.pixels[pixel_index..][0..2], .little);
                    const r5: u8 = @truncate((value >> 11) & 0x1f);
                    const g6: u8 = @truncate((value >> 5) & 0x3f);
                    const b5: u8 = @truncate(value & 0x1f);
                    break :blk .{
                        .r = (r5 << 3) | (r5 >> 2),
                        .g = (g6 << 2) | (g6 >> 4),
                        .b = (b5 << 3) | (b5 >> 2),
                    };
                },
                .xrgb8888 => blk: {
                    const value = std.mem.readInt(u32, frame.pixels[pixel_index..][0..4], .little);
                    break :blk .{
                        .r = @as(u8, @truncate((value >> 16) & 0xff)),
                        .g = @as(u8, @truncate((value >> 8) & 0xff)),
                        .b = @as(u8, @truncate(value & 0xff)),
                    };
                },
            };
            buf[@as(usize, dst_y) * @as(usize, device.config.screen_width) + @as(usize, dst_x)] = blendedPixel(rgb.r, rgb.g, rgb.b, background, need_dim);
        }
    }
}

/// Reads a validated native frame record, returning null for missing or legacy data.
pub fn loadCoreFrameRecord(allocator: std.mem.Allocator, io: std.Io, path: [:0]const u8) !?CoreFrameRecord {
    var file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);

    var header: [core_frame.header_size]u8 = undefined;
    const header_bytes = try file.readPositionalAll(io, &header, 0);
    if (header_bytes < core_frame.record_magic.len or
        !std.mem.eql(u8, header[0..core_frame.record_magic.len], core_frame.record_magic)) return null;
    if (header_bytes != core_frame.header_size) return error.TruncatedCoreFrameHeader;

    const format: core_frame.PixelFormat = switch (header[6]) {
        @intFromEnum(core_frame.PixelFormat.rgb565) => .rgb565,
        @intFromEnum(core_frame.PixelFormat.xrgb8888) => .xrgb8888,
        else => return error.UnsupportedCoreFrameFormat,
    };
    const width = std.mem.readInt(u32, header[8..12], .little);
    const height = std.mem.readInt(u32, header[12..16], .little);
    const max_width: u32 = @as(u32, device.config.screen_width) * 4;
    const max_height: u32 = @as(u32, device.config.screen_height) * 4;
    if (width == 0 or height == 0 or width > max_width or height > max_height) return error.InvalidCoreFrameDimensions;

    const pixel_count = try std.math.mul(usize, @as(usize, width), @as(usize, height));
    const payload_size = try std.math.mul(usize, pixel_count, format.bytesPerPixel());
    if (std.mem.readInt(u64, header[16..24], .little) != @as(u64, @intCast(payload_size))) return error.InvalidCoreFramePayload;
    const record_size = try std.math.add(usize, core_frame.header_size, payload_size);
    const max_pixels = try std.math.mul(usize, @as(usize, max_width), @as(usize, max_height));
    const max_payload = try std.math.mul(usize, max_pixels, 4);
    const max_record_size = try std.math.add(usize, core_frame.header_size, max_payload);
    if (record_size > max_record_size) return error.InvalidCoreFrameSize;

    const read_size = try std.math.add(usize, record_size, 1);
    const bytes = try allocator.alloc(u8, read_size);
    errdefer allocator.free(bytes);
    const total = try file.readPositionalAll(io, bytes, 0);
    if (total != record_size) return error.InvalidCoreFrameSize;
    const frame = try core_frame.decodeView(bytes[0..record_size], max_width, max_height);
    return .{ .allocator = allocator, .bytes = bytes, .frame = frame };
}

/// Applies the existing launcher background blend and dim treatment to a composed frame.
pub fn blendRenderedBackground(buf: []z2d.pixel.ARGB, background: u32) bool {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    if (buf.len != pixel_count) return false;
    const bg_r = (background >> 16) & 0xFF;
    const bg_g = (background >> 8) & 0xFF;
    const bg_b = background & 0xFF;
    const need_dim = (bg_r + bg_g + bg_b) / 3 < 100;
    for (buf) |*pixel| pixel.* = blendedPixel(pixel.r, pixel.g, pixel.b, background, need_dim);
    return true;
}

/// Writes the launcher blend of a composed frame into separate storage, leaving the source unchanged.
pub fn blendRenderedBackgroundInto(dst: []z2d.pixel.ARGB, src: []const z2d.pixel.ARGB, background: u32) bool {
    const pixel_count: usize = @as(usize, device.config.screen_width) * @as(usize, device.config.screen_height);
    if (dst.len != pixel_count or src.len != pixel_count) return false;
    const bg_r = (background >> 16) & 0xFF;
    const bg_g = (background >> 8) & 0xFF;
    const bg_b = background & 0xFF;
    const need_dim = (bg_r + bg_g + bg_b) / 3 < 100;
    for (dst, src) |*out, pixel| out.* = blendedPixel(pixel.r, pixel.g, pixel.b, background, need_dim);
    return true;
}

/// Loads a native frame record or a legacy fixed-size RGB565 image into ARGB storage.
pub fn loadScreenshotBg(allocator: std.mem.Allocator, buf: []z2d.pixel.ARGB, path: [:0]const u8, background: u32) bool {
    return loadScreenshotBgFor(device.config.panel_orientation, allocator, buf, path, background);
}

fn loadScreenshotBgFor(comptime panel: device.PanelOrientation, allocator: std.mem.Allocator, buf: []z2d.pixel.ARGB, path: [:0]const u8, background: u32) bool {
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

    const bg_r = @as(u32, background >> 16) & 0xFF;
    const bg_g = @as(u32, background >> 8) & 0xFF;
    const bg_b = @as(u32, background >> 0) & 0xFF;
    const bg_brightness = (bg_r + bg_g + bg_b) / 3;
    const need_dim = bg_brightness < 100;

    var header: [core_frame.header_size]u8 = undefined;
    const header_bytes = file.readPositionalAll(io, &header, 0) catch {
        log.err("loadScreenshotBg: header read failed");
        return false;
    };
    const is_frame_record = header_bytes >= core_frame.record_magic.len and
        std.mem.eql(u8, header[0..core_frame.record_magic.len], core_frame.record_magic);

    if (is_frame_record) {
        if (header_bytes != core_frame.header_size) {
            log.err("loadScreenshotBg: truncated core frame header");
            return false;
        }

        const max_width: u32 = @as(u32, device.config.screen_width) * 4;
        const max_height: u32 = @as(u32, device.config.screen_height) * 4;
        const max_pixels = std.math.mul(usize, @as(usize, max_width), @as(usize, max_height)) catch return false;
        const max_payload = std.math.mul(usize, max_pixels, 4) catch return false;
        const max_record_size = std.math.add(usize, core_frame.header_size, max_payload) catch return false;

        if (std.mem.readInt(u16, header[4..6], .little) != core_frame.record_version or header[7] != 0) {
            log.err("loadScreenshotBg: unsupported core frame header");
            return false;
        }
        const format: core_frame.PixelFormat = switch (header[6]) {
            @intFromEnum(core_frame.PixelFormat.rgb565) => .rgb565,
            @intFromEnum(core_frame.PixelFormat.xrgb8888) => .xrgb8888,
            else => {
                log.err("loadScreenshotBg: unsupported core frame format");
                return false;
            },
        };
        const frame_width = std.mem.readInt(u32, header[8..12], .little);
        const frame_height = std.mem.readInt(u32, header[12..16], .little);
        if (frame_width == 0 or frame_height == 0 or frame_width > max_width or frame_height > max_height) {
            log.err("loadScreenshotBg: invalid core frame dimensions");
            return false;
        }
        const frame_pixels = std.math.mul(usize, @as(usize, frame_width), @as(usize, frame_height)) catch return false;
        const payload_size = std.math.mul(usize, frame_pixels, format.bytesPerPixel()) catch return false;
        if (std.mem.readInt(u64, header[16..24], .little) != @as(u64, @intCast(payload_size))) {
            log.err("loadScreenshotBg: invalid core frame payload size");
            return false;
        }
        const record_size = std.math.add(usize, core_frame.header_size, payload_size) catch return false;
        if (record_size > max_record_size) return false;

        const read_buffer_size = std.math.add(usize, record_size, 1) catch return false;
        const raw = allocator.alloc(u8, read_buffer_size) catch {
            log.err("loadScreenshotBg: alloc failed");
            return false;
        };
        defer allocator.free(raw);

        const total = file.readPositionalAll(io, raw, 0) catch {
            log.err("loadScreenshotBg: frame read failed");
            return false;
        };
        if (total != record_size) return false;

        const decoded = core_frame.decodeView(raw[0..record_size], max_width, max_height) catch {
            log.err("loadScreenshotBg: invalid core frame record");
            return false;
        };
        renderFrameBackground(decoded, buf, background, need_dim);
        return true;
    }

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
        log.err("loadScreenshotBg: legacy image size mismatch");
        return false;
    }

    // Legacy captures use the panel's physical layout; store them in the
    // same logical orientation as decoded native core frames.
    var i: usize = 0;
    while (i < buf.len) : (i += 1) {
        const pixel: u16 = @as(u16, raw[i * 2]) | (@as(u16, raw[i * 2 + 1]) << 8);
        const r5: u8 = @truncate((pixel >> 11) & 0x1f);
        const g6: u8 = @truncate((pixel >> 5) & 0x3f);
        const b5: u8 = @truncate(pixel & 0x1f);
        const r8: u8 = (r5 << 3) | (r5 >> 2);
        const g8: u8 = (g6 << 2) | (g6 >> 4);
        const b8: u8 = (b5 << 3) | (b5 >> 2);
        buf[legacyLogicalIndex(panel, i, buf.len)] = blendedPixel(r8, g8, b8, background, need_dim);
    }
    return true;
}

/// Maps a legacy capture's panel-order pixel index to its logical index.
fn legacyLogicalIndex(comptime panel: device.PanelOrientation, physical: usize, len: usize) usize {
    const w = device.config.screen_width;
    const h = device.config.screen_height;
    return switch (panel) {
        .upright, .rotated_180 => device.panel_order.index(panel, physical, len),
        // A quarter-turned panel's rows are `h` pixels wide; invert `panel_order.point`.
        .rotated_90 => (h - 1 - physical % h) * w + physical / h,
        .rotated_270 => (physical % h) * w + (w - 1 - physical / h),
    };
}

/// Returns `name` without its final extension.
pub fn romStem(name: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name;
    return name[0..dot];
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const core_frame = ModuleTestOwner.core_frame;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const loadScreenshotBgFor = ModuleTestOwner.loadScreenshotBgFor;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
