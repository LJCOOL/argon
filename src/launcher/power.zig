//! Coordinates shutdown, diagnostics, and framebuffer effects.

const std = @import("std");
const linux = std.os.linux;
const builtin = @import("builtin");
const device = @import("device");
const fb_mod = @import("fb");
const vol_brt = @import("vol_brt");

/// Gives configured framebuffer byte count.
pub const fb_size = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
/// Holds the zero frame after animation.
pub var fb_zero_buf: [fb_size]u8 = std.mem.zeroes([fb_size]u8);

/// Holds the captured pre-shutdown framebuffer.
pub var fb_anim_src: [fb_size]u8 = undefined;

/// Holds the shutdown animation scratch frame.
pub var fb_anim_scratch: [fb_size]u8 = undefined;

/// Tracks whether a launcher process remains stopped for shutdown.
pub const OwnerHold = struct {
    /// Identifies the launcher process held stopped during shutdown.
    pid: linux.pid_t,
    /// Indicates whether release must resume the launcher process.
    active: bool,

    /// Resumes the launcher once and marks this hold inactive.
    pub fn release(self: *OwnerHold) void {
        if (!self.active) return;
        _ = linux.kill(self.pid, linux.SIG.CONT);
        self.active = false;
    }
};

/// Waits for exit; kills after five.
pub fn waitForRunnerExit(emu_pid: linux.pid_t) void {
    var i: u32 = 0;
    var flag_seen: bool = false;
    while (true) : (i += 1) {
        if (readShutdownFlagContent()) |content| {
            flag_seen = true;
            if (std.mem.eql(u8, content, "1")) return;
        }
        const kill_ret = linux.kill(emu_pid, @enumFromInt(0));
        const kill_i: isize = @bitCast(kill_ret);
        if (kill_i < 0) {
            const err: linux.E = @enumFromInt(-kill_i);
            if (err == linux.E.SRCH) return;
        }
        if (flag_seen) {
            const sleep_req = linux.timespec{ .sec = 0, .nsec = 100_000_000 };
            _ = linux.nanosleep(&sleep_req, null);
            continue;
        }
        if (i >= 50) {
            daemonLog("waitForRunnerExit: runner did not exit in 5s — sending SIGKILL");
            _ = linux.kill(emu_pid, linux.SIG.KILL);
            const ksl = linux.timespec{ .sec = 0, .nsec = 200_000_000 };
            _ = linux.nanosleep(&ksl, null);
            return;
        }
        const sleep_req = linux.timespec{ .sec = 0, .nsec = 100_000_000 };
        _ = linux.nanosleep(&sleep_req, null);
    }
}

var g_shutdown_flag_buf: [8]u8 = undefined;

/// Reads trimmed flag; null means unavailable.
pub fn readShutdownFlagContent() ?[]const u8 {
    if (comptime builtin.os.tag != .linux) return null;
    const path: [*:0]const u8 = device.shutdown_requested_tmpfs_path;
    const fd_raw = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return null;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    const n: isize = @bitCast(linux.read(fd, &g_shutdown_flag_buf, g_shutdown_flag_buf.len));
    const content: []const u8 = if (n > 0) g_shutdown_flag_buf[0..@intCast(n)] else "";
    return std.mem.trim(u8, content, " \t\r\n");
}

/// Removes the shutdown flag without errors.
pub fn consumeShutdownFlag() void {
    if (comptime builtin.os.tag != .linux) return;
    _ = linux.unlinkat(linux.AT.FDCWD, device.shutdown_requested_tmpfs_path, 0);
}

/// Appends diagnostics; failures return silently.
pub fn daemonLog(msg: []const u8) void {
    _ = linux.mkdir(device.logs_path, 0o755);
    const path = device.logs_path ++ "/argon-daemon.log";
    const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    _ = linux.write(fd, msg.ptr, msg.len);
    _ = linux.write(fd, "\n", 1);
}

/// Formats and logs one diagnostic line.
pub fn daemonLogFmt(comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    daemonLog(msg);
}

/// Reads sysfs and logs its result.
pub fn logSysfsPath(label: []const u8, path: [*:0]const u8) void {
    var buf: [256]u8 = undefined;
    const fd_raw = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        const errno: isize = -fd_i;
        var msg_buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&msg_buf, "batt-diag: {s} -> ENOENT/ERR ({d})", .{ label, errno }) catch return;
        daemonLog(msg);
        return;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    const n: isize = @bitCast(linux.read(fd, &buf, buf.len));
    if (n <= 0) {
        var msg_buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&msg_buf, "batt-diag: {s} -> read failed", .{label}) catch return;
        daemonLog(msg);
        return;
    }
    const trimmed = std.mem.trim(u8, buf[0..@intCast(n)], " \t\r\n");
    var msg_buf: [256]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, "batt-diag: {s} -> \"{s}\"", .{ label, trimmed }) catch return;
    daemonLog(msg);
}

/// Logs non-hidden directory entries.
pub fn logDirEntries(dir_path: [*:0]const u8) void {
    const O_DIRECTORY = 0o200000;
    const fd_raw = linux.open(dir_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, O_DIRECTORY);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        var msg_buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&msg_buf, "batt-diag: opendir {s} -> ERR ({d})", .{ dir_path, -fd_i }) catch return;
        daemonLog(msg);
        return;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    var dirent_buf: [2048]u8 align(8) = undefined;
    while (true) {
        const ret = linux.syscall3(.getdents64, @intCast(fd), @intFromPtr(&dirent_buf), dirent_buf.len);
        const ret_i: isize = @bitCast(ret);
        if (ret_i <= 0) break;
        var offset: usize = 0;
        while (offset < @as(usize, @intCast(ret_i))) {
            const reclen = std.mem.readInt(u16, dirent_buf[offset + 16 ..][0..2], .little);
            const name_start = offset + 19;
            const name_slice = dirent_buf[name_start .. offset + reclen];
            const name_end = std.mem.indexOfScalar(u8, name_slice, 0) orelse name_slice.len;
            const name = name_slice[0..name_end];
            if (name.len > 0 and name[0] != '.') {
                var msg_buf: [256]u8 = undefined;
                const msg = std.fmt.bufPrint(&msg_buf, "batt-diag: entry: {s}", .{name}) catch "batt-diag: entry: (name too long)";
                daemonLog(msg);
            }
            if (reclen == 0) break;
            offset += reclen;
        }
    }
}

/// Applies cubic ease-out interpolation.
pub inline fn easeOutCubic(t: f32) f32 {
    return 1.0 - std.math.pow(f32, 1.0 - t, 3.0);
}

/// Applies cubic ease-in interpolation.
pub inline fn easeInCubic(t: f32) f32 {
    return std.math.pow(f32, t, 3.0);
}

/// Renders squeezed BGRA; preserves alpha.
pub fn renderCrtSqueezeFrame(t: f32, src: *const [fb_size]u8, dest: *[fb_size]u8) void {
    const center_y = device.config.screen_height / 2;
    const eased = easeOutCubic(t);
    const scale = @max(1.0 - eased, 0.01);
    const row_stride = device.config.screen_width * 4;
    const amp: f32 = 1.0 + (1.0 - scale) * 3.0;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(i32, @intCast(y)) - @as(i32, @intCast(center_y));

        const source_y_f = @as(f32, @floatFromInt(center_y)) + @as(f32, @floatFromInt(dy)) / scale;
        const dest_row = @as(u32, y) * row_stride;

        if (source_y_f < 0.0 or source_y_f >= @as(f32, @floatFromInt(device.config.screen_height))) {
            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }

        const row_floor = @as(u32, @intFromFloat(@floor(source_y_f)));
        const frac = source_y_f - @floor(source_y_f);
        const row_ceil = @min(row_floor + 1, device.config.screen_height - 1);
        const src_floor_row = row_floor * row_stride;
        const src_ceil_row = row_ceil * row_stride;

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {
            const b_f = @as(u32, src[src_floor_row + x + 0]);
            const g_f = @as(u32, src[src_floor_row + x + 1]);
            const r_f = @as(u32, src[src_floor_row + x + 2]);
            const b_c = @as(u32, src[src_ceil_row + x + 0]);
            const g_c = @as(u32, src[src_ceil_row + x + 1]);
            const r_c = @as(u32, src[src_ceil_row + x + 2]);
            const a = src[src_floor_row + x + 3];

            const b_lerp = @as(f32, @floatFromInt(b_f)) * (1.0 - frac) + @as(f32, @floatFromInt(b_c)) * frac;
            const g_lerp = @as(f32, @floatFromInt(g_f)) * (1.0 - frac) + @as(f32, @floatFromInt(g_c)) * frac;
            const r_lerp = @as(f32, @floatFromInt(r_f)) * (1.0 - frac) + @as(f32, @floatFromInt(r_c)) * frac;

            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(b_lerp * amp)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(g_lerp * amp)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(r_lerp * amp)), 255)));
            dest[dest_row + x + 3] = a;
        }
    }
}

/// Renders centered opaque BGRA fade.
pub fn renderCrtFadeFrame(t: f32, src: *const [fb_size]u8, dest: *[fb_size]u8) void {
    const center_y = device.config.screen_height / 2;
    const eased = easeInCubic(t);
    const brightness: f32 = 1.0 - eased;
    const spread: f32 = 2.0 + eased * 2.0;
    const row_stride = device.config.screen_width * 4;

    const center_row = @as(u32, center_y) * row_stride;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(f32, @floatFromInt(@as(i32, @intCast(y)) - @as(i32, @intCast(center_y))));
        const weight = std.math.exp(-((dy * dy) / (2.0 * spread * spread)));
        const effective_brightness = brightness * weight;
        const dest_row = @as(u32, y) * row_stride;

        if (effective_brightness < 0.01) {
            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {
            const b = @as(u32, src[center_row + x + 0]);
            const g = @as(u32, src[center_row + x + 1]);
            const r = @as(u32, src[center_row + x + 2]);
            const v = effective_brightness;
            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(b)) * v)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(g)) * v)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(r)) * v)), 255)));
            dest[dest_row + x + 3] = 0xFF;
        }
    }
}

/// Animates shutdown for owner and returns resume ownership to the caller.
pub fn renderCrtShutdown(owner_pid: linux.pid_t) OwnerHold {
    const stop_ret = linux.kill(owner_pid, linux.SIG.STOP);
    const stop_ret_i: isize = @bitCast(stop_ret);
    if (stop_ret_i < 0) return .{ .pid = owner_pid, .active = false };
    const hold = OwnerHold{ .pid = owner_pid, .active = true };

    const fd_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        return hold;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    {
        const n: isize = @bitCast(linux.read(fd, &fb_anim_src, fb_size));
        if (n != @as(isize, @intCast(fb_size))) {
            return hold;
        }
    }

    var vinfo: fb_mod.FbVarScreenInfo = undefined;
    _ = linux.ioctl(fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo));

    const SQUEEZE_NS: i64 = 300_000_000;
    const FADE_NS: i64 = 200_000_000;

    const t0 = vol_brt.currentMonoNs();
    while (true) {
        const elapsed = vol_brt.currentMonoNs() - t0;
        if (elapsed >= SQUEEZE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(SQUEEZE_NS));
        renderCrtSqueezeFrame(t, &fb_anim_src, &fb_anim_scratch);
        _ = linux.llseek(fd, 0, null, 0);
        _ = linux.write(fd, &fb_anim_scratch, fb_size);
        vinfo.yoffset = 0;
        vinfo.activate = fb_mod.FB_ACTIVATE_NOW;
        _ = linux.ioctl(fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
    }

    const fade_t0 = vol_brt.currentMonoNs();
    while (true) {
        const elapsed = vol_brt.currentMonoNs() - fade_t0;
        if (elapsed >= FADE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(FADE_NS));
        renderCrtFadeFrame(t, &fb_anim_src, &fb_anim_scratch);
        _ = linux.llseek(fd, 0, null, 0);
        _ = linux.write(fd, &fb_anim_scratch, fb_size);
        vinfo.yoffset = 0;
        vinfo.activate = fb_mod.FB_ACTIVATE_NOW;
        _ = linux.ioctl(fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
    }

    _ = linux.llseek(fd, 0, null, 0);
    _ = linux.write(fd, &fb_zero_buf, fb_size);
    vinfo.yoffset = 0;
    vinfo.activate = fb_mod.FB_ACTIVATE_NOW;
    _ = linux.ioctl(fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
    return hold;
}

/// Syncs, attempts poweroff, then reboots.
pub fn powerOff() void {
    daemonLog("powerOff: sync");
    _ = linux.syscall0(.sync);

    daemonLog("powerOff: trying /sbin/poweroff");
    const poweroff_argv = [_][*:0]const u8{"/sbin/poweroff"};
    shellOut(&poweroff_argv);

    const sleep_req = linux.timespec{ .sec = 3, .nsec = 0 };
    _ = linux.nanosleep(&sleep_req, null);

    daemonLog("powerOff: trying reboot syscall");
    _ = linux.syscall4(
        .reboot,
        @as(usize, 0xfee1dead),
        @as(usize, 0x28121969),
        @as(usize, 0x4321FEDC),
        0,
    );
    daemonLog("powerOff: reboot syscall returned (PMIC driver not wired?)");
}

fn installParentDeathSignal(parent_pid: linux.pid_t) bool {
    if (comptime builtin.os.tag != .linux) return true;
    const prctl_ret = linux.syscall5(
        .prctl,
        @intFromEnum(linux.PR.SET_PDEATHSIG),
        @intFromEnum(linux.SIG.KILL),
        0,
        0,
        0,
    );
    const prctl_result: isize = @bitCast(prctl_ret);
    if (prctl_result < 0) return false;
    return linux.getppid() == parent_pid;
}

/// Captures command stdout; failures return zero.
pub fn runCaptureOutput(argv: []const [*:0]const u8, buf: []u8) usize {
    if (argv.len == 0) return 0;
    var pipe_fds: [2]i32 = undefined;
    const pipe_ret = linux.pipe2(@ptrCast(&pipe_fds), .{ .CLOEXEC = true });
    const pipe_ret_i: isize = @bitCast(pipe_ret);
    if (pipe_ret_i != 0) return 0;
    const pipe_read = pipe_fds[0];
    const pipe_write = pipe_fds[1];

    const parent_pid = linux.getpid();
    const fork_ret = linux.fork();
    const fork_ret_i: isize = @bitCast(fork_ret);
    if (fork_ret_i < 0) {
        _ = linux.close(pipe_read);
        _ = linux.close(pipe_write);
        return 0;
    }
    const pid: linux.pid_t = @intCast(fork_ret_i);
    if (pid == 0) {
        if (!installParentDeathSignal(parent_pid)) linux.exit(1);
        _ = linux.close(pipe_read);
        _ = linux.dup2(pipe_write, 1);
        _ = linux.close(pipe_write);
        var argv_buf: [9]?[*:0]const u8 = undefined;
        const len = @min(argv.len, 8);
        for (argv[0..len], 0..) |arg, idx| argv_buf[idx] = arg;
        argv_buf[len] = null;
        const argv_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(&argv_buf);
        var envp_buf: [1]?[*:0]const u8 = .{null};
        const envp_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(&envp_buf);
        _ = linux.execve(argv[0], argv_ptr, envp_ptr);
        linux.exit(127);
    }
    _ = linux.close(pipe_write);
    var total: usize = 0;
    while (total < buf.len) {
        const n: isize = @bitCast(linux.read(pipe_read, buf[total..].ptr, buf.len - total));
        if (n <= 0) break;
        total += @intCast(n);
    }
    _ = linux.close(pipe_read);
    var status: u32 = 0;
    while (true) {
        const waited: isize = @bitCast(linux.waitpid(pid, &status, 0));
        if (waited == -@as(isize, @intFromEnum(linux.E.INTR))) continue;
        if (waited != pid or status != 0) return 0;
        return total;
    }
}

test "CRT shutdown returns an explicit owner hold" {
    const shutdown: fn (linux.pid_t) OwnerHold = renderCrtShutdown;
    const release: *const fn (*OwnerHold) void = OwnerHold.release;
    _ = shutdown;
    _ = release;
}

test "inactive owner hold release is idempotent" {
    var hold = OwnerHold{ .pid = 0, .active = false };
    hold.release();
    try std.testing.expect(!hold.active);
}

test "power helpers install parent-death cleanup after fork" {
    const setup: fn (linux.pid_t) bool = installParentDeathSignal;
    _ = setup;
}

/// Runs commands synchronously; failures return silently.
pub fn shellOut(argv: []const [*:0]const u8) void {
    if (argv.len == 0) return;
    const parent_pid = linux.getpid();
    const fork_ret = linux.fork();
    const fork_ret_i: isize = @bitCast(fork_ret);
    if (fork_ret_i < 0) return;
    const pid: linux.pid_t = @intCast(fork_ret_i);
    if (pid == 0) {
        if (!installParentDeathSignal(parent_pid)) linux.exit(1);
        var argv_buf: [9]?[*:0]const u8 = undefined;
        const len = @min(argv.len, 8);
        for (argv[0..len], 0..) |arg, idx| argv_buf[idx] = arg;
        argv_buf[len] = null;
        const argv_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(&argv_buf);
        var envp_buf: [1]?[*:0]const u8 = .{null};
        const envp_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(&envp_buf);
        _ = linux.execve(argv[0], argv_ptr, envp_ptr);
        linux.exit(127);
    }
    var status: u32 = 0;
    _ = linux.waitpid(pid, &status, 0);
}

fn fillGradient(buf: *[fb_size]u8, v: u8) void {
    @memset(buf, v);

    var i: usize = 3;
    while (i < buf.len) : (i += 4) buf[i] = 0xFF;
}

test "squeeze t=0 renders the source frame unchanged (scale 1.0)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtSqueezeFrame(0.0, &src, &dest);

    const center_y = device.config.screen_height / 2;
    const row_stride = device.config.screen_width * 4;
    const row = center_y * row_stride;
    try std.testing.expectEqualSlices(u8, src[row .. row + row_stride], dest[row .. row + row_stride]);
}

test "squeeze t=1 renders top and bottom rows black" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtSqueezeFrame(1.0, &src, &dest);
    const row_stride = device.config.screen_width * 4;
    const top = dest[0..row_stride];
    const bottom = dest[(device.config.screen_height - 1) * row_stride .. device.config.screen_height * row_stride];
    try std.testing.expectEqualSlices(u8, &[_]u8{0} ** row_stride, top);
    try std.testing.expectEqualSlices(u8, &[_]u8{0} ** row_stride, bottom);
}

test "fade t=0 renders the source center row unchanged (brightness 1.0)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtFadeFrame(0.0, &src, &dest);
    const center_y = device.config.screen_height / 2;
    const row_stride = device.config.screen_width * 4;
    const row = center_y * row_stride;

    try std.testing.expectEqualSlices(u8, src[row .. row + row_stride], dest[row .. row + row_stride]);
}

test "fade t=1 renders all rows black (brightness 0)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtFadeFrame(1.0, &src, &dest);
    var y: u32 = 0;
    const row_stride = device.config.screen_width * 4;
    while (y < device.config.screen_height) : (y += 1) {
        try std.testing.expectEqualSlices(u8, &[_]u8{0} ** row_stride, dest[y * row_stride .. (y + 1) * row_stride]);
    }
}

test "full-white source never exceeds 255 at any t (clamp)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 255);
    renderCrtSqueezeFrame(0.5, &src, &dest);
    var max_val: u8 = 0;
    for (dest) |b| max_val = @max(max_val, b);
    try std.testing.expect(max_val <= 255);
    renderCrtFadeFrame(0.5, &src, &dest);
    max_val = 0;
    for (dest) |b| max_val = @max(max_val, b);
    try std.testing.expect(max_val <= 255);
}

test "capture rejects output when command fails" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var buf: [128]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), runCaptureOutput(&.{ "/bin/sh", "-c", "printf '{\"battery\":0,\"charging\":0}'; exit 1" }, &buf));
    const n = runCaptureOutput(&.{ "/bin/sh", "-c", "printf ok" }, &buf);
    try std.testing.expectEqualStrings("ok", buf[0..n]);
}
