//! Asks the Brick launcher, which draws on its own display-engine layer, to put its frame back into fb0.

const std = @import("std");
const linux = std.os.linux;
const fb_mod = @import("fb");
const disp = @import("brick_disp");
const config = @import("device.zig").config;
const shared = @import("../hand_back.zig");
const HandBack = shared.HandBack;
const LogFn = shared.LogFn;

pub const poll_ms: u32 = 5;
pub const timeout_ms: u32 = 250;

/// Describes which part of fb0 is shown.
pub const Page = struct { yoffset: u32, yres: u32, yres_virtual: u32 = 0 };

/// Runs in the power daemon: asks `owner` for the screen and waits for its answer.
pub fn take(owner: linux.pid_t, log: LogFn) HandBack {
    var ops = SystemOps{ .owner = owner };
    return takeWith(&ops, log);
}

/// Asks a launcher drawing through its own display layer to copy its frame into fb0 and switch
/// the layer off, waiting for fb0 to leave the transparent page.
pub fn takeWith(ops: anytype, log: LogFn) HandBack {
    if (!ops.open()) return .failed;
    defer ops.close();
    const before = ops.page() orelse {
        log("shutdown: hand-back skipped, fb0 var unreadable");
        return .failed;
    };
    ops.logLayers("before", log);
    const is_wanted = wanted(before);
    logFmt(log, "shutdown: fb0 yoffset={d} yres={d} yres_virtual={d} hand_back={}", .{ before.yoffset, before.yres, before.yres_virtual, is_wanted });
    if (!is_wanted) return .not_needed;
    if (!ops.signalOwner()) {
        log("shutdown: hand-back signal failed");
        return .failed;
    }
    var waited_ms: u32 = 0;
    while (waited_ms < timeout_ms) : (waited_ms += poll_ms) {
        ops.sleepMs(poll_ms);
        const now = ops.page() orelse return .failed;
        if (now.yoffset != before.yoffset) {
            logFmt(log, "shutdown: launcher handed back after {d} ms, fb0 yoffset={d}", .{ waited_ms + poll_ms, now.yoffset });
            ops.logLayers("after", log);
            return .frame_returned;
        }
    }
    log("shutdown: launcher did not hand back its display layer");
    ops.logLayers("after", log);
    return .no_answer;
}

/// Reports whether fb0 shows a page past the launcher's two, as the GPU presenter's transparent
/// page does. Only then is its signal handler installed; without one the signal would kill.
fn wanted(page: Page) bool {
    return page.yres != 0 and page.yoffset >= 2 * page.yres;
}

fn logFmt(log: LogFn, comptime format: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    log(std.fmt.bufPrint(&buf, format, args) catch return);
}

/// Reaches fb0 and the launcher process through Linux.
const SystemOps = struct {
    owner: linux.pid_t,
    fd: i32 = -1,

    fn open(self: *SystemOps) bool {
        // display-owner-exception: read-only yoffset poll for the presenter hand-back handshake; no mapping wanted in the daemon
        const raw = linux.open(config.fb_device, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(raw)) < 0) return false;
        self.fd = @intCast(raw);
        return true;
    }

    fn close(self: *SystemOps) void {
        _ = linux.close(self.fd);
    }

    fn page(self: *SystemOps) ?Page {
        var info: fb_mod.FbVarScreenInfo = undefined;
        if (@as(isize, @bitCast(linux.ioctl(self.fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&info)))) < 0) return null;
        return .{ .yoffset = info.yoffset, .yres = info.yres, .yres_virtual = info.yres_virtual };
    }

    fn signalOwner(self: *SystemOps) bool {
        return @as(isize, @bitCast(linux.kill(self.owner, disp.hand_back_signal))) >= 0;
    }

    fn sleepMs(_: *SystemOps, ms: u32) void {
        const req: linux.timespec = .{ .sec = 0, .nsec = @intCast(ms * std.time.ns_per_ms) };
        _ = linux.nanosleep(&req, null);
    }

    /// Logs the kernel's enabled display-engine layers, for shutdown diagnostics.
    fn logLayers(_: *SystemOps, when: []const u8, log: LogFn) void {
        const raw = linux.open("/sys/class/disp/disp/attr/sys", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(raw)) < 0) return;
        const fd: i32 = @intCast(raw);
        defer _ = linux.close(fd);
        var buf: [8192]u8 = undefined;
        var len: usize = 0;
        while (len < buf.len) {
            const n: isize = @bitCast(linux.read(fd, buf[len..].ptr, buf.len - len));
            if (n <= 0) break;
            len += @intCast(n);
        }
        var lines = std.mem.splitScalar(u8, buf[0..len], '\n');
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, " enable ") == null) continue;
            const text = std.mem.trim(u8, line, " \t");
            logFmt(log, "shutdown: layers {s}: {s}", .{ when, text[0..@min(text.len, 160)] });
        }
    }
};
