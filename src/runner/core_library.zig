//! Opens a libretro core shared object and logs loader diagnostics on failure.
const std = @import("std");
const argonrun_log = @import("runner_log");

/// Opens the core library, or logs the dlerror text and returns null.
pub fn open(core_so_path: [:0]const u8) ?std.DynLib {
    const dlerror_fn: *const fn () callconv(.c) ?[*:0]const u8 = @ptrCast(&std.c.dlerror);
    return std.DynLib.open(core_so_path) catch |err| {
        var dl_buf: [512]u8 = undefined;
        const dl_msg: []const u8 = if (dlerror_fn()) |s| blk: {
            var i: usize = 0;
            while (s[i] != 0 and i < dl_buf.len - 1) : (i += 1) dl_buf[i] = s[i];
            break :blk dl_buf[0..i];
        } else "(no dlerror)";
        var buf: [512]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "runner: DynLib.open failed: {s}: {s}", .{ @errorName(err), dl_msg }) catch "runner: DynLib.open failed";
        argonrun_log.err(msg);
        return null;
    };
}
