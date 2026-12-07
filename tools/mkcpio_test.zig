const std = @import("std");
const mkcpio = @import("mkcpio.zig");

const io = std.testing.io;
const gpa = std.testing.allocator;

const Entry = struct {
    name: []const u8,
    mode: u32,
    rdev_major: u32,
    rdev_minor: u32,
    data: []const u8,
};

fn hexField(header: []const u8, index: usize) !u32 {
    const start = 6 + index * 8;
    return std.fmt.parseInt(u32, header[start .. start + 8], 16);
}

fn alignUp4(n: usize) usize {
    return (n + 3) & ~@as(usize, 3);
}

/// Splits an uncompressed newc archive into entries; slices point into `bytes`.
fn parse(bytes: []const u8, out: *std.ArrayList(Entry)) !void {
    var pos: usize = 0;
    while (true) {
        const header = bytes[pos .. pos + 110];
        try std.testing.expectEqualStrings("070701", header[0..6]);
        const mode = try hexField(header, 1);
        const file_size = try hexField(header, 6);
        const rdev_major = try hexField(header, 9);
        const rdev_minor = try hexField(header, 10);
        const name_size = try hexField(header, 11);
        const name = bytes[pos + 110 .. pos + 110 + name_size - 1];
        pos = alignUp4(pos + 110 + name_size);
        const data = bytes[pos .. pos + file_size];
        pos = alignUp4(pos + file_size);
        try out.append(gpa, .{ .name = name, .mode = mode, .rdev_major = rdev_major, .rdev_minor = rdev_minor, .data = data });
        if (std.mem.eql(u8, name, "TRAILER!!!")) return;
    }
}

const init_bytes = "\x7fELF fake init payload";
const spec =
    \\dir /dev 0755
    \\nod /dev/console 0600 c 5 1
    \\file /init 0755 init-src
    \\
;

fn buildArchive(dir: std.Io.Dir) ![]u8 {
    // The gzip writer needs a non-empty output buffer.
    var out = try std.Io.Writer.Allocating.initCapacity(gpa, 4096);
    errdefer out.deinit();
    try mkcpio.write(gpa, io, dir, spec, &out.writer);
    return out.toOwnedSlice();
}

fn gunzip(compressed: []const u8) ![]u8 {
    var input: std.Io.Reader = .fixed(compressed);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress: std.compress.flate.Decompress = .init(&input, .gzip, &window);
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    _ = try decompress.reader.streamRemaining(&out.writer);
    return out.toOwnedSlice();
}

test "archive lists entries in spec order" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "init-src", .data = init_bytes });

    const compressed = try buildArchive(tmp.dir);
    defer gpa.free(compressed);
    const raw = try gunzip(compressed);
    defer gpa.free(raw);

    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(gpa);
    try parse(raw, &entries);

    try std.testing.expectEqual(@as(usize, 4), entries.items.len);
    try std.testing.expectEqualStrings("dev", entries.items[0].name);
    try std.testing.expectEqual(@as(u32, 0o040755), entries.items[0].mode);
    try std.testing.expectEqualStrings("dev/console", entries.items[1].name);
    try std.testing.expectEqual(@as(u32, 0o020600), entries.items[1].mode);
    try std.testing.expectEqual(@as(u32, 5), entries.items[1].rdev_major);
    try std.testing.expectEqual(@as(u32, 1), entries.items[1].rdev_minor);
    try std.testing.expectEqualStrings("init", entries.items[2].name);
    try std.testing.expectEqual(@as(u32, 0o100755), entries.items[2].mode);
    try std.testing.expectEqualStrings(init_bytes, entries.items[2].data);
    try std.testing.expectEqualStrings("TRAILER!!!", entries.items[3].name);
}

test "archive is reproducible" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "init-src", .data = init_bytes });

    const first = try buildArchive(tmp.dir);
    defer gpa.free(first);
    const second = try buildArchive(tmp.dir);
    defer gpa.free(second);
    try std.testing.expectEqualSlices(u8, first, second);
}

test "spec rejects unknown kinds" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var out = try std.Io.Writer.Allocating.initCapacity(gpa, 4096);
    defer out.deinit();
    try std.testing.expectError(error.InvalidSpec, mkcpio.write(gpa, io, tmp.dir, "link /a 0777 b\n", &out.writer));
}
