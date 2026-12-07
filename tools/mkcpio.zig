//! Builds a reproducible gzip-compressed newc cpio archive from a line spec.
//!
//! Usage: `mkcpio <out> <spec>`. Spec lines (blank lines and `#` comments ignored):
//!   dir  <path> <mode>
//!   file <path> <mode> <src>          (src is relative to the spec's directory)
//!   nod  <path> <mode> c <maj> <min>
//! Every entry has uid/gid 0 and mtime 0; inode numbers follow spec order.

const std = @import("std");

const max_source_size = 64 * 1024 * 1024;

/// Writes the gzip-compressed archive described by `spec` to `out`; `file`
/// sources are read from `source_dir`.
pub fn write(gpa: std.mem.Allocator, io: std.Io, source_dir: std.Io.Dir, spec: []const u8, out: *std.Io.Writer) !void {
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var compress = try std.compress.flate.Compress.init(out, &window, .gzip, .default);
    const w = &compress.writer;

    var ino: u32 = 1;
    var lines = std.mem.splitScalar(u8, spec, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const kind = fields.next() orelse return error.InvalidSpec;
        const path = std.mem.trimStart(u8, fields.next() orelse return error.InvalidSpec, "/");
        const perm = std.fmt.parseInt(u32, fields.next() orelse return error.InvalidSpec, 8) catch return error.InvalidSpec;
        if (path.len == 0 or perm > 0o7777) return error.InvalidSpec;

        if (std.mem.eql(u8, kind, "dir")) {
            try expectEnd(&fields);
            try writeEntry(w, .{ .ino = ino, .mode = 0o040000 | perm, .nlink = 2, .name = path });
        } else if (std.mem.eql(u8, kind, "file")) {
            const src = fields.next() orelse return error.InvalidSpec;
            try expectEnd(&fields);
            const data = try source_dir.readFileAlloc(io, src, gpa, .limited(max_source_size));
            defer gpa.free(data);
            try writeEntry(w, .{ .ino = ino, .mode = 0o100000 | perm, .name = path, .data = data });
        } else if (std.mem.eql(u8, kind, "nod")) {
            const node_type = fields.next() orelse return error.InvalidSpec;
            if (!std.mem.eql(u8, node_type, "c")) return error.InvalidSpec;
            const major = std.fmt.parseInt(u32, fields.next() orelse return error.InvalidSpec, 10) catch return error.InvalidSpec;
            const minor = std.fmt.parseInt(u32, fields.next() orelse return error.InvalidSpec, 10) catch return error.InvalidSpec;
            try expectEnd(&fields);
            try writeEntry(w, .{ .ino = ino, .mode = 0o020000 | perm, .name = path, .rdev_major = major, .rdev_minor = minor });
        } else return error.InvalidSpec;
        ino += 1;
    }
    try writeEntry(w, .{ .ino = 0, .mode = 0, .nlink = 1, .name = "TRAILER!!!" });
    try compress.finish();
    try out.flush();
}

fn expectEnd(fields: anytype) !void {
    if (fields.next() != null) return error.InvalidSpec;
}

const Entry = struct {
    ino: u32,
    mode: u32,
    nlink: u32 = 1,
    name: []const u8,
    data: []const u8 = "",
    rdev_major: u32 = 0,
    rdev_minor: u32 = 0,
};

const zeros = [_]u8{0} ** 4;

fn padding(len: usize) []const u8 {
    return zeros[0 .. (4 - len % 4) % 4];
}

fn writeEntry(w: *std.Io.Writer, entry: Entry) !void {
    const name_size = entry.name.len + 1;
    // ino mode uid gid nlink mtime filesize devmajor devminor rdevmajor rdevminor namesize check
    try w.print("070701{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}{x:0>8}", .{
        entry.ino,                          entry.mode, 0, 0,                entry.nlink,      0,
        @as(u32, @intCast(entry.data.len)), 0,          0, entry.rdev_major, entry.rdev_minor, @as(u32, @intCast(name_size)),
        0,
    });
    try w.writeAll(entry.name);
    try w.writeByte(0);
    try w.writeAll(padding(110 + name_size));
    try w.writeAll(entry.data);
    try w.writeAll(padding(entry.data.len));
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) return error.InvalidArguments;

    const cwd = std.Io.Dir.cwd();
    const spec = try cwd.readFileAlloc(io, args[2], gpa, .limited(1024 * 1024));
    defer gpa.free(spec);
    const source_dir = try cwd.openDir(io, std.fs.path.dirname(args[2]) orelse ".", .{});
    defer source_dir.close(io);

    const out_file = try cwd.createFile(io, args[1], .{ .truncate = true });
    defer out_file.close(io);
    var buffer: [64 * 1024]u8 = undefined;
    var file_writer = out_file.writer(io, &buffer);
    try write(gpa, io, source_dir, spec, &file_writer.interface);
}
