//! Captures development-only launcher and runner frames as numbered PNG files.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");

const request_pending: u8 = 1 << 0;
const request_claimed: u8 = 1 << 1;

var request_state = std.atomic.Value(u8).init(0);
var next_index: u32 = 1;

/// Describes how captured pixels are arranged before PNG normalization.
pub const CaptureOrientation = enum {
    /// Indicates that pixels already use logical top-left screen coordinates.
    logical,
    /// Indicates that pixels use the framebuffer's 180-degree physical layout.
    framebuffer_rotated_180,
};

/// Returns whether the supplied environment value enables development screenshots.
pub fn devModeEnabledValue(value: ?[]const u8) bool {
    return if (value) |text| std.mem.eql(u8, text, "1") else false;
}

/// Reads ARGON_DEV_MODE and returns whether development screenshots are enabled.
pub fn devModeEnabled() bool {
    const value = if (std.c.getenv("ARGON_DEV_MODE")) |text| std.mem.span(text) else null;
    return devModeEnabledValue(value);
}

/// Queues one pending development screenshot request.
pub fn request() void {
    _ = request_state.fetchOr(request_pending, .release);
}

/// Reports whether a development screenshot is waiting for a rendered frame.
pub fn pending() bool {
    return request_state.load(.acquire) & request_pending != 0;
}

/// Claims one pending development screenshot for a single capture consumer.
pub fn claim() bool {
    var state = request_state.load(.acquire);
    while (state & request_pending != 0 and state & request_claimed == 0) {
        const claimed_state = (state & ~request_pending) | request_claimed;
        if (request_state.cmpxchgWeak(state, claimed_state, .acq_rel, .acquire)) |observed| {
            state = observed;
        } else {
            return true;
        }
    }
    return false;
}

/// Completes a previously claimed screenshot after a successful capture.
pub fn completeClaim() void {
    _ = request_state.fetchAnd(~request_claimed, .acq_rel);
}

/// Restores a previously claimed screenshot after a failed or discarded capture.
pub fn restoreClaim() void {
    var state = request_state.load(.acquire);
    while (state & request_claimed != 0) {
        const restored_state = (state | request_pending) & ~request_claimed;
        if (request_state.cmpxchgWeak(state, restored_state, .acq_rel, .acquire)) |observed| {
            state = observed;
        } else {
            return;
        }
    }
}

/// Clears an unclaimed pending development screenshot request.
pub fn complete() void {
    var state = request_state.load(.acquire);
    while (state & request_pending != 0 and state & request_claimed == 0) {
        const completed_state = state & ~request_pending;
        if (request_state.cmpxchgWeak(state, completed_state, .acq_rel, .acquire)) |observed| {
            state = observed;
        } else {
            return;
        }
    }
}

/// Exports a rendered surface, normalizing framebuffer-oriented pixels before PNG encoding.
pub fn capture(io: std.Io, surface: z2d.surface.Surface, orientation: CaptureOrientation) !void {
    try captureInDirectory(io, surface, device.data_path ++ "/screenshots", orientation);
}

fn captureInDirectory(
    io: std.Io,
    surface: z2d.surface.Surface,
    directory: []const u8,
    orientation: CaptureOrientation,
) !void {
    std.Io.Dir.createDirAbsolute(io, directory, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    var candidate = next_index;
    while (true) : (candidate += 1) {
        const path = try std.fmt.bufPrint(&path_buf, "{s}/argon-{d:0>4}.png", .{ directory, candidate });
        std.Io.Dir.accessAbsolute(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => {
                const rotate_for_export = orientation == .framebuffer_rotated_180;
                if (rotate_for_export) {
                    try rotateSurface180(surface);
                }
                defer if (rotate_for_export) rotateSurface180(surface) catch unreachable;
                try z2d.png_exporter.writeToPNGFile(io, surface, path, .{});
                next_index = candidate + 1;
                return;
            },
            else => return err,
        };
    }
}

test "development mode requires the exact value 1" {
    try std.testing.expect(devModeEnabledValue("1"));
    try std.testing.expect(!devModeEnabledValue("0"));
    try std.testing.expect(!devModeEnabledValue("01"));
    try std.testing.expect(!devModeEnabledValue(null));
}

test "capture requests coalesce and complete clears the edge" {
    complete();
    request();
    request();
    try std.testing.expect(pending());
    complete();
    try std.testing.expect(!pending());
}

test "capture claims have one consumer and preserve a newer request" {
    complete();
    request();

    try std.testing.expect(claim());
    try std.testing.expect(!pending());
    try std.testing.expect(!claim());

    request();
    completeClaim();
    try std.testing.expect(pending());

    try std.testing.expect(claim());
    restoreClaim();
    try std.testing.expect(pending());
    complete();
}

const ClaimRaceContext = struct {
    start: *std.atomic.Value(bool),
    claims: *std.atomic.Value(u32),
};

fn claimRaceWorker(context: *ClaimRaceContext) void {
    while (!context.start.load(.acquire)) std.atomic.spinLoopHint();
    if (claim()) _ = context.claims.fetchAdd(1, .acq_rel);
}

test "capture claims are single-consumer under concurrent access" {
    complete();
    request();

    var start = std.atomic.Value(bool).init(false);
    var claims = std.atomic.Value(u32).init(0);
    var context = ClaimRaceContext{ .start = &start, .claims = &claims };
    var workers: [8]std.Thread = undefined;
    for (&workers) |*worker| worker.* = try std.Thread.spawn(.{}, claimRaceWorker, .{&context});

    start.store(true, .release);
    for (workers) |worker| worker.join();

    try std.testing.expectEqual(@as(u32, 1), claims.load(.acquire));
    completeClaim();
    try std.testing.expect(!pending());
}

test "capture skips occupied names and exports PNG dimensions" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "argon-0001.png",
        .data = "existing",
    });

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path_len = try tmp.dir.realPath(std.testing.io, &path_buf);
    const directory = path_buf[0..path_len];

    var pixels = [_]z2d.pixel.ARGB{
        .{ .b = 0x10, .g = 0x20, .r = 0x30, .a = 0xff },
        .{ .b = 0x40, .g = 0x50, .r = 0x60, .a = 0xff },
    };
    const surface = z2d.Surface.initBuffer(.image_surface_argb, null, &pixels, 2, 1);

    try captureInDirectory(std.testing.io, surface, directory, .logical);
    try captureInDirectory(std.testing.io, surface, directory, .logical);

    const first = try tmp.dir.readFileAlloc(std.testing.io, "argon-0002.png", std.testing.allocator, std.Io.Limit.limited(4096));
    defer std.testing.allocator.free(first);
    const second = try tmp.dir.readFileAlloc(std.testing.io, "argon-0003.png", std.testing.allocator, std.Io.Limit.limited(4096));
    defer std.testing.allocator.free(second);

    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", first[0..8]);
    try std.testing.expectEqualSlices(u8, "IHDR", first[12..16]);
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, first[16..20], .big));
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, first[20..24], .big));
    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", second[0..8]);
}

fn rotateSurface180(surface: z2d.surface.Surface) !void {
    switch (surface) {
        .image_surface_argb => |image| rotatePixels180(image.buf),
        else => return error.UnsupportedSurfaceFormat,
    }
}

fn rotatePixels180(pixels: []z2d.pixel.ARGB) void {
    var index: usize = 0;
    while (index < pixels.len / 2) : (index += 1) {
        const opposite = pixels.len - 1 - index;
        std.mem.swap(z2d.pixel.ARGB, &pixels[index], &pixels[opposite]);
    }
}

test "rotates framebuffer pixels 180 degrees for logical screenshots" {
    var pixels = [_]z2d.pixel.ARGB{
        .{ .b = 0x01, .g = 0x02, .r = 0x03, .a = 0xff },
        .{ .b = 0x11, .g = 0x12, .r = 0x13, .a = 0xff },
        .{ .b = 0x21, .g = 0x22, .r = 0x23, .a = 0xff },
        .{ .b = 0x31, .g = 0x32, .r = 0x33, .a = 0xff },
    };

    rotatePixels180(pixels[0..]);

    try std.testing.expectEqual(@as(u8, 0x31), pixels[0].b);
    try std.testing.expectEqual(@as(u8, 0x21), pixels[1].b);
    try std.testing.expectEqual(@as(u8, 0x11), pixels[2].b);
    try std.testing.expectEqual(@as(u8, 0x01), pixels[3].b);
}

test "rotated captures encode logical PNG scanline order" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var pixels = [_]z2d.pixel.ARGB{
        .{ .b = 0x01, .g = 0x02, .r = 0x03, .a = 0xff },
        .{ .b = 0x11, .g = 0x12, .r = 0x13, .a = 0xff },
        .{ .b = 0x21, .g = 0x22, .r = 0x23, .a = 0xff },
        .{ .b = 0x31, .g = 0x32, .r = 0x33, .a = 0xff },
    };
    const original = pixels;
    const surface: z2d.Surface = .{ .image_surface_argb = .{ .buf = &pixels, .width = 2, .height = 2 } };

    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "argon-{d:0>4}.png", .{next_index});
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path_len = try tmp.dir.realPath(std.testing.io, &path_buf);
    try captureInDirectory(std.testing.io, surface, path_buf[0..path_len], .framebuffer_rotated_180);

    const png = try tmp.dir.readFileAlloc(std.testing.io, name, std.testing.allocator, std.Io.Limit.limited(4096));
    defer std.testing.allocator.free(png);

    const decode = struct {
        fn run(data: []const u8, output: []u8) !void {
            var compressed: [4096]u8 = undefined;
            var compressed_len: usize = 0;
            var offset: usize = 8;
            while (offset + 12 <= data.len) {
                const chunk_len: usize = @intCast(std.mem.readInt(u32, data[offset..][0..4], .big));
                const chunk_start = offset + 8;
                const chunk_end = chunk_start + chunk_len;
                if (chunk_end + 4 > data.len) return error.InvalidPng;
                if (std.mem.eql(u8, data[offset + 4 .. offset + 8], "IDAT")) {
                    if (compressed_len + chunk_len > compressed.len) return error.InvalidPng;
                    @memcpy(compressed[compressed_len .. compressed_len + chunk_len], data[chunk_start..chunk_end]);
                    compressed_len += chunk_len;
                }
                offset = chunk_end + 4;
            }

            var input = std.Io.Reader.fixed(compressed[0..compressed_len]);
            var window: [std.compress.flate.max_window_len]u8 = undefined;
            var decompressor = std.compress.flate.Decompress.init(&input, .zlib, &window);
            try decompressor.reader.readSliceAll(output);
        }
    }.run;

    var scanlines: [18]u8 = undefined;
    try decode(png, &scanlines);
    try std.testing.expectEqualSlices(u8, &[_]u8{
        0x00, 0x33, 0x32, 0x31, 0xff, 0x23, 0x22, 0x21, 0xff,
        0x00, 0x13, 0x12, 0x11, 0xff, 0x03, 0x02, 0x01, 0xff,
    }, &scanlines);
    try std.testing.expectEqualDeep(original, pixels);
}
