//! Captures development-only launcher and runner frames as numbered PNG files.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");

var pending_request = false;
var next_index: u32 = 1;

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
    pending_request = true;
}

/// Reports whether a development screenshot is waiting for a rendered frame.
pub fn pending() bool {
    return pending_request;
}

/// Clears the pending development screenshot request.
pub fn complete() void {
    pending_request = false;
}

/// Exports a rendered surface to the next numbered development screenshot path.
pub fn capture(io: std.Io, surface: z2d.surface.Surface) !void {
    try captureInDirectory(io, surface, device.data_path ++ "/screenshots");
}

fn captureInDirectory(io: std.Io, surface: z2d.surface.Surface, directory: []const u8) !void {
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

    try captureInDirectory(std.testing.io, surface, directory);
    try captureInDirectory(std.testing.io, surface, directory);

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
