//! Coordinates shutdown, diagnostics, and framebuffer effects.

const std = @import("std");
const easing = @import("easing");
const linux = std.os.linux;
const builtin = @import("builtin");
const device = @import("device");
const fb_mod = @import("fb");
const vol_brt = @import("vol_brt");
const settings = @import("settings");

/// Gives configured framebuffer byte count.
pub const fb_size = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
/// Holds the opaque black frame shown after the animation. Alpha must be 0xFF: on a display
/// whose fb0 layer blends per pixel (Brick), zero alpha shows the layers underneath.
pub const fb_black_buf: [fb_size]u8 = blk: {
    @setEvalBranchQuota(fb_size * 2);
    var buf: [fb_size]u8 = @splat(0);
    var i: usize = 3;
    while (i < fb_size) : (i += 4) buf[i] = 0xFF;
    break :blk buf;
};

/// Holds the captured pre-shutdown framebuffer.
pub var fb_anim_src: [fb_size]u8 = undefined;

/// Reports whether `fb_anim_src` holds the frame captured by the last shutdown animation.
var anim_src_valid = false;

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

/// Logs each thread of pid with its state, CPU, kernel wait channel and syscall, to diagnose hangs.
pub fn logThreadStates(pid: linux.pid_t) void {
    var dir_buf: [64]u8 = undefined;
    const dir_path = std.fmt.bufPrintZ(&dir_buf, "/proc/{d}/task", .{pid}) catch return;
    const dir = std.c.opendir(dir_path.ptr) orelse return;
    defer _ = std.c.closedir(dir);
    while (std.c.readdir(dir)) |entry| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
        if (name.len == 0 or name[0] == '.') continue;
        var stat_buf: [512]u8 = undefined;
        var wchan_buf: [64]u8 = undefined;
        var syscall_buf: [128]u8 = undefined;
        const stat = readTaskFile(pid, name, "stat", &stat_buf);
        // stat is "tid (comm) state ..."; field 39 is the CPU it last ran on.
        const close_paren = std.mem.lastIndexOfScalar(u8, stat, ')') orelse continue;
        var fields = std.mem.tokenizeScalar(u8, stat[close_paren + 1 ..], ' ');
        var state: []const u8 = "?";
        var cpu: []const u8 = "?";
        var index: usize = 3;
        while (fields.next()) |field| : (index += 1) {
            if (index == 3) state = field;
            if (index == 39) {
                cpu = field;
                break;
            }
        }
        daemonLogFmt("hang: tid={s} {s} state={s} cpu={s} wchan={s} syscall={s}", .{
            name,
            stat[0 .. close_paren + 1],
            state,
            cpu,
            readTaskFile(pid, name, "wchan", &wchan_buf),
            std.mem.trimEnd(u8, readTaskFile(pid, name, "syscall", &syscall_buf), "\n"),
        });
    }
}

fn readTaskFile(pid: linux.pid_t, tid: []const u8, leaf: []const u8, buf: []u8) []const u8 {
    var path_buf: [96]u8 = undefined;
    const path = std.fmt.bufPrintZ(&path_buf, "/proc/{d}/task/{s}/{s}", .{ pid, tid, leaf }) catch return "";
    const fd_i: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_i < 0) return "";
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    const n: isize = @bitCast(linux.read(fd, buf.ptr, buf.len));
    return if (n > 0) buf[0..@intCast(n)] else "";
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

/// Renders squeezed BGRA; preserves alpha.
pub fn renderCrtSqueezeFrame(t: f32, src: *const [fb_size]u8, dest: *[fb_size]u8) void {
    const center_y = device.config.screen_height / 2;
    const eased = easing.easeOutCubic(t);
    const scale = @max(1.0 - eased, 0.01);
    const row_stride = device.config.screen_width * 4;
    const amp: f32 = 1.0 + (1.0 - scale) * 3.0;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(i32, @intCast(y)) - @as(i32, @intCast(center_y));

        const source_y_f = @as(f32, @floatFromInt(center_y)) + @as(f32, @floatFromInt(dy)) / scale;
        const dest_row = @as(u32, y) * row_stride;

        if (source_y_f < 0.0 or source_y_f >= @as(f32, @floatFromInt(device.config.screen_height))) {
            @memcpy(dest[dest_row .. dest_row + row_stride], fb_black_buf[0..row_stride]);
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

            const b_lerp = @as(f32, @floatFromInt(b_f)) * (1.0 - frac) + @as(f32, @floatFromInt(b_c)) * frac;
            const g_lerp = @as(f32, @floatFromInt(g_f)) * (1.0 - frac) + @as(f32, @floatFromInt(g_c)) * frac;
            const r_lerp = @as(f32, @floatFromInt(r_f)) * (1.0 - frac) + @as(f32, @floatFromInt(r_c)) * frac;

            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(b_lerp * amp)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(g_lerp * amp)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(r_lerp * amp)), 255)));
            dest[dest_row + x + 3] = 0xFF;
        }
    }
}

/// Renders centered opaque BGRA fade.
pub fn renderCrtFadeFrame(t: f32, src: *const [fb_size]u8, dest: *[fb_size]u8) void {
    const center_y = device.config.screen_height / 2;
    const eased = easing.easeInCubic(t);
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
            @memcpy(dest[dest_row .. dest_row + row_stride], fb_black_buf[0..row_stride]);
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

fn shutdownAnimationsEnabled() bool {
    const fd_raw = linux.open(device.data_path ++ "/settings.toml", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return true;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    var buf: [8192]u8 = undefined;
    const count: isize = @bitCast(linux.read(fd, &buf, buf.len));
    if (count <= 0) return true;
    return settings.parseAnimations(buf[0..@intCast(count)]);
}

/// Moves `fd` back to offset 0; 32-bit targets have only the split-offset llseek.
fn rewind(fd: i32) void {
    if (comptime @bitSizeOf(usize) == 32) {
        _ = linux.llseek(fd, 0, null, 0);
    } else {
        _ = linux.lseek(fd, 0, 0);
    }
}

/// Reports whether a presenter declares it puts its frame back into fb0 on a signal.
const presenter_hands_back = @hasDecl(device, "Presenter") and @hasDecl(device.Presenter, "hand_back_signal") and
    device.Presenter.hand_back_signal != null;

/// Reports whether fb0 shows a page past the launcher's two, as a GPU presenter's transparent
/// page does; only a presenter with a hand-back handler is ever signalled.
fn handBackWanted(supported: bool, yoffset: u32, yres: u32) bool {
    return supported and yres != 0 and yoffset >= 2 * yres;
}

/// Returns the byte offset of the page fb0 shows.
fn shownPageOffset(yoffset: u32, line_length: u32) u64 {
    return @as(u64, yoffset) * line_length;
}

/// Logs the kernel's enabled display-engine layers, for shutdown diagnostics.
fn logDisplayLayers(when: []const u8) void {
    const fd_raw = linux.open("/sys/class/disp/disp/attr/sys", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(fd_raw)) < 0) return;
    const fd: i32 = @intCast(fd_raw);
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
        daemonLogFmt("shutdown: layers {s}: {s}", .{ when, text[0..@min(text.len, 160)] });
    }
}

/// Asks a launcher drawing through its own display layer to copy its frame into fb0 and switch
/// the layer off, waiting up to 250 ms for fb0 to leave the transparent page.
fn handBackDisplay(owner_pid: linux.pid_t) void {
    if (comptime !presenter_hands_back) return;
    const fd_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(fd_raw)) < 0) return;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    var vinfo: fb_mod.FbVarScreenInfo = undefined;
    if (@as(isize, @bitCast(linux.ioctl(fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo)))) < 0) {
        daemonLog("shutdown: hand-back skipped, fb0 var unreadable");
        return;
    }
    logDisplayLayers("before");
    const wanted = handBackWanted(true, vinfo.yoffset, vinfo.yres);
    daemonLogFmt("shutdown: fb0 yoffset={d} yres={d} yres_virtual={d} hand_back={}", .{ vinfo.yoffset, vinfo.yres, vinfo.yres_virtual, wanted });
    if (!wanted) return;
    const shown = vinfo.yoffset;
    if (@as(isize, @bitCast(linux.kill(owner_pid, device.Presenter.hand_back_signal.?))) < 0) {
        daemonLog("shutdown: hand-back signal failed");
        return;
    }
    var waited_ms: u32 = 0;
    while (waited_ms < 250) : (waited_ms += 5) {
        const req: linux.timespec = .{ .sec = 0, .nsec = 5 * std.time.ns_per_ms };
        _ = linux.nanosleep(&req, null);
        if (@as(isize, @bitCast(linux.ioctl(fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo)))) < 0) return;
        if (vinfo.yoffset != shown) {
            daemonLogFmt("shutdown: launcher handed back after {d} ms, fb0 yoffset={d}", .{ waited_ms + 5, vinfo.yoffset });
            logDisplayLayers("after");
            return;
        }
    }
    daemonLog("shutdown: launcher did not hand back its display layer");
    logDisplayLayers("after");
}

/// Animates shutdown for owner and returns resume ownership to the caller.
pub fn renderCrtShutdown(owner_pid: linux.pid_t) OwnerHold {
    anim_src_valid = false;
    handBackDisplay(owner_pid);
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

    var vinfo: fb_mod.FbVarScreenInfo = undefined;
    _ = linux.ioctl(fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo));
    var fix: fb_mod.FbFixScreenInfo = undefined;
    const line_length: u32 = if (@as(isize, @bitCast(linux.ioctl(fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&fix)))) >= 0)
        fix.line_length
    else
        device.config.screen_width * device.config.bytes_per_pixel;

    {
        const n: isize = @bitCast(linux.pread(fd, &fb_anim_src, fb_size, @intCast(shownPageOffset(vinfo.yoffset, line_length))));
        if (n != @as(isize, @intCast(fb_size))) {
            return hold;
        }
    }

    anim_src_valid = true;

    if (!shutdownAnimationsEnabled()) {
        presentAnimFrame(fd, &vinfo, &fb_black_buf);
        return hold;
    }

    const SQUEEZE_NS: i64 = 300_000_000;
    const FADE_NS: i64 = 200_000_000;

    const t0 = vol_brt.currentMonoNs();
    while (true) {
        const elapsed = vol_brt.currentMonoNs() - t0;
        if (elapsed >= SQUEEZE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(SQUEEZE_NS));
        renderCrtSqueezeFrame(t, &fb_anim_src, &fb_anim_scratch);
        presentAnimFrame(fd, &vinfo, &fb_anim_scratch);
    }

    const fade_t0 = vol_brt.currentMonoNs();
    while (true) {
        const elapsed = vol_brt.currentMonoNs() - fade_t0;
        if (elapsed >= FADE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(FADE_NS));
        renderCrtFadeFrame(t, &fb_anim_src, &fb_anim_scratch);
        presentAnimFrame(fd, &vinfo, &fb_anim_scratch);
    }

    presentAnimFrame(fd, &vinfo, &fb_black_buf);
    return hold;
}

/// Returns the wake animation's progress, running from 1 to 0 over `duration_ns`.
pub fn wakeFrameT(elapsed_ns: i64, duration_ns: i64) f32 {
    const t = @as(f32, @floatFromInt(elapsed_ns)) / @as(f32, @floatFromInt(duration_ns));
    return 1.0 - std.math.clamp(t, 0.0, 1.0);
}

/// Plays the shutdown animation in reverse back to the frame `renderCrtShutdown` captured,
/// then resumes the launcher.
pub fn renderCrtWake(hold: *OwnerHold) void {
    defer hold.release();
    if (!anim_src_valid) return;

    const fd_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(fd_raw)) < 0) return;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);

    var vinfo: fb_mod.FbVarScreenInfo = undefined;
    _ = linux.ioctl(fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo));

    if (shutdownAnimationsEnabled()) {
        const SQUEEZE_NS: i64 = 300_000_000;
        const FADE_NS: i64 = 200_000_000;

        const fade_t0 = vol_brt.currentMonoNs();
        while (true) {
            const elapsed = vol_brt.currentMonoNs() - fade_t0;
            if (elapsed >= FADE_NS) break;
            renderCrtFadeFrame(wakeFrameT(elapsed, FADE_NS), &fb_anim_src, &fb_anim_scratch);
            presentAnimFrame(fd, &vinfo, &fb_anim_scratch);
        }

        const t0 = vol_brt.currentMonoNs();
        while (true) {
            const elapsed = vol_brt.currentMonoNs() - t0;
            if (elapsed >= SQUEEZE_NS) break;
            renderCrtSqueezeFrame(wakeFrameT(elapsed, SQUEEZE_NS), &fb_anim_src, &fb_anim_scratch);
            presentAnimFrame(fd, &vinfo, &fb_anim_scratch);
        }
    }

    presentAnimFrame(fd, &vinfo, &fb_anim_src);
}

/// Reports whether fb0 must pan to page 0; a pan to the shown page only waits, and on the
/// Brick it blocks for about three refreshes.
pub fn animPanNeeded(yoffset: u32) bool {
    return yoffset != 0;
}

/// Writes one full frame to page 0 and pans to it unless it is already shown.
fn presentAnimFrame(fd: i32, vinfo: *fb_mod.FbVarScreenInfo, buf: *const [fb_size]u8) void {
    rewind(fd);
    _ = linux.write(fd, buf, fb_size);
    if (animPanNeeded(vinfo.yoffset)) {
        vinfo.yoffset = 0;
        vinfo.activate = fb_mod.FB_ACTIVATE_NOW;
        _ = linux.ioctl(fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(vinfo));
    }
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const handBackWanted = ModuleTestOwner.handBackWanted;
    /// Provides the original declaration for regression tests.
    pub const shownPageOffset = ModuleTestOwner.shownPageOffset;
    /// Provides the original declaration for regression tests.
    pub const builtin = ModuleTestOwner.builtin;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const installParentDeathSignal = ModuleTestOwner.installParentDeathSignal;
    /// Provides the original declaration for regression tests.
    pub const linux = ModuleTestOwner.linux;
} else struct {};
