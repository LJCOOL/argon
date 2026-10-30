//! Warns when the PS1 BIOS directory lacks a recognised BIOS image.
const std = @import("std");
const linux = std.os.linux;
const argonrun_log = @import("runner_log");

/// Logs a warning when the BIOS directory is missing or holds no known PS1 BIOS file.
pub fn check(bios_dir: [:0]const u8) void {
    const known_bios = [_][]const u8{
        "scph5500.bin",    "scph5501.bin", "scph5502.bin",
        "psxonpsp660.bin", "scph101.bin",  "scph7001.bin",
        "scph1001.bin",
    };
    const fd_raw = linux.open(bios_dir.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: PS1 BIOS directory not found: {s}", .{bios_dir}) catch "runner: PS1 BIOS directory not found";
        argonrun_log.warn(msg);
        return;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    var found = false;
    var dirent_buf: [2048]u8 align(8) = undefined;
    outer: while (true) {
        const ret = linux.syscall3(.getdents64, @intCast(fd), @intFromPtr(&dirent_buf), dirent_buf.len);
        const ret_i: isize = @bitCast(ret);
        if (ret_i <= 0) break;
        var offset: usize = 0;
        const valid_bytes = @as(usize, @intCast(ret_i));
        while (offset < valid_bytes) {
            if (offset + 20 > valid_bytes) break;
            const reclen = std.mem.readInt(u16, dirent_buf[offset + 16 ..][0..2], .little);

            if (reclen < 20 or offset + reclen > valid_bytes) break;
            const name_start = offset + 19;
            const name_slice = dirent_buf[name_start .. offset + reclen];
            const name_end = std.mem.indexOfScalar(u8, name_slice, 0) orelse name_slice.len;
            const name = name_slice[0..name_end];
            for (known_bios) |bios| {
                if (std.ascii.eqlIgnoreCase(name, bios)) {
                    found = true;
                    break :outer;
                }
            }
            offset += reclen;
        }
    }
    if (!found) {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: no PS1 BIOS file found in {s}", .{bios_dir}) catch "runner: no PS1 BIOS file found";
        argonrun_log.warn(msg);
    }
}
