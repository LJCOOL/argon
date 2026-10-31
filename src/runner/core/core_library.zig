//! Opens a libretro core shared object and logs loader diagnostics on failure.
const std = @import("std");
const argonrun_log = @import("runner_log");

/// Opens the core library, or logs the dlerror text and returns null.
pub fn open(core_so_path: [:0]const u8) ?std.DynLib {
    const dlerror_fn: *const fn () callconv(.c) ?[*:0]const u8 = @ptrCast(&std.c.dlerror);
    logMemory("runner: memory before core open");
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
        logMemory("runner: memory at failed core open");
        return null;
    };
}

/// Logs commit and free-memory figures plus this process's mapped size, for diagnosing failed core maps.
pub fn logMemory(label: []const u8) void {
    var out: [768]u8 = undefined;
    var w: usize = 0;
    w += copyInto(out[w..], label);
    const meminfo_keys = [_][]const u8{ "MemFree:", "MemAvailable:", "Cached:", "CommitLimit:", "Committed_AS:" };
    w += appendFields(out[w..], "/proc/meminfo", &meminfo_keys);
    const status_keys = [_][]const u8{ "VmSize:", "VmRSS:" };
    w += appendFields(out[w..], "/proc/self/status", &status_keys);
    w += appendFields(out[w..], "/proc/sys/vm/overcommit_memory", &.{""});
    argonrun_log.info(out[0..w]);
}

extern "c" fn malloc_trim(pad: usize) c_int;

/// Returns free pages from every malloc arena, including those core threads left behind.
pub fn trimHeap() void {
    _ = malloc_trim(0);
}

fn copyInto(dst: []u8, src: []const u8) usize {
    const n = @min(dst.len, src.len);
    @memcpy(dst[0..n], src[0..n]);
    return n;
}

/// Appends " key value" for each key found at a line start; an empty key takes the first line.
fn appendFields(dst: []u8, path: [*:0]const u8, keys: []const []const u8) usize {
    var buf: [4096]u8 = undefined;
    const fd = std.c.open(path, .{ .ACCMODE = .RDONLY });
    if (fd < 0) return 0;
    defer _ = std.c.close(fd);
    const got = std.c.read(fd, &buf, buf.len);
    if (got <= 0) return 0;
    const text = buf[0..@intCast(got)];
    var w: usize = 0;
    for (keys) |key| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, key)) continue;
            const value = std.mem.trim(u8, line[key.len..], " \t");
            w += copyInto(dst[w..], " ");
            w += copyInto(dst[w..], if (key.len == 0) "overcommit=" else key);
            w += copyInto(dst[w..], value);
            break;
        }
    }
    return w;
}

