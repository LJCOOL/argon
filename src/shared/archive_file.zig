//! Opens positional archive readers without requiring statx on older kernels.
const std = @import("std");
const builtin = @import("builtin");

/// Supplies the file size through libc's legacy seek API before ZIP parsing.
pub fn reader(file: std.Io.File, io: std.Io, buffer: []u8) !std.Io.File.Reader {
    const size = if (builtin.os.tag == .linux)
        std.c.lseek64(file.handle, 0, std.c.SEEK.END)
    else
        std.c.lseek(file.handle, 0, std.c.SEEK.END);
    if (size < 0) return error.ArchiveSeekFailed;
    var result = std.Io.File.Reader.initSize(file, io, buffer, @intCast(size));
    result.mode = .positional_simple;
    return result;
}
