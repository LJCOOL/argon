//! Exercises dev screenshot behavior and regression cases.

const subject = @import("dev_screenshot.zig");
const captureInDirectory = subject.TestAccess.captureInDirectory;
const claim = subject.claim;
const complete = subject.complete;
const completeClaim = subject.completeClaim;
const devModeEnabledAt = subject.devModeEnabledAt;
const pending = subject.pending;
const request = subject.request;
const restoreClaim = subject.restoreClaim;
const rotatePixels180 = subject.TestAccess.rotatePixels180;
const std = @import("std");
const z2d = subject.TestAccess.z2d;

test "development mode follows marker file existence" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(std.testing.io, &path_buf);
    const marker = try std.fmt.bufPrintZ(path_buf[dir_len..], "/dev_mode", .{});
    const path: [*:0]const u8 = @ptrCast(path_buf[0 .. dir_len + marker.len :0]);

    try std.testing.expect(!devModeEnabledAt(path));
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "dev_mode", .data = "" });
    try std.testing.expect(devModeEnabledAt(path));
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
    const name = try std.fmt.bufPrint(&name_buf, "argon-{d:0>4}.png", .{subject.TestAccess.next_index.*});
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path_len = try tmp.dir.realPath(std.testing.io, &path_buf);
    try captureInDirectory(std.testing.io, surface, path_buf[0..path_len], .panel_reversed);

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

test "capture orientation follows panel orientation" {
    try std.testing.expectEqual(subject.CaptureOrientation.logical, subject.CaptureOrientation.forPanel(.upright));
    try std.testing.expectEqual(subject.CaptureOrientation.panel_reversed, subject.CaptureOrientation.forPanel(.rotated_180));
}
