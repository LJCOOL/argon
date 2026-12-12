//! Real Linux syscalls behind the `init.run` ops interface.
const std = @import("std");
const linux = std.os.linux;
const init = @import("init.zig");

/// Common errnos keep their name so the log says why a step failed.
pub const Error = error{ PathTooLong, Syscall, NoEntry, NoDevice, NoDeviceOrAddress, Invalid, Access, Permission, Busy, Io, NotDir, ReadOnlyFs, NoMemory };

const ms_move: u32 = linux.MS.MOVE;

pub const LinuxOps = struct {
    /// Lines held until the Argon card is writable.
    pending: [4096]u8 = undefined,
    pending_len: usize = 0,
    /// Absolute log file path once the Argon card is writable.
    log_file: [96]u8 = undefined,
    log_file_len: usize = 0,

    pub fn mountFs(_: *LinuxOps, src: []const u8, dst: []const u8, fstype: []const u8, flags: u32, data: ?[]const u8) Error!void {
        var s: Z = undefined;
        var d: Z = undefined;
        var t: Z = undefined;
        var o: Z = undefined;
        const data_ptr: usize = if (data) |v| @intFromPtr((try o.set(v)).ptr) else 0;
        try check(linux.mount(try s.set(src), try d.set(dst), try t.set(fstype), flags, data_ptr));
    }

    pub fn moveMount(self: *LinuxOps, src: []const u8, dst: []const u8) Error!void {
        var s: Z = undefined;
        var d: Z = undefined;
        try check(linux.mount(try s.set(src), try d.set(dst), null, ms_move, 0));
        // Keep logging when the Argon card moves under the new root.
        const current = self.log_file[0..self.log_file_len];
        if (current.len > src.len and std.mem.startsWith(u8, current, src) and current[src.len] == '/') {
            var tmp: [96]u8 = undefined;
            const moved = std.fmt.bufPrint(&tmp, "{s}{s}", .{ dst, current[src.len..] }) catch return;
            self.setLogFile(moved);
        }
    }

    pub fn exists(_: *LinuxOps, path: []const u8) bool {
        var z: Z = undefined;
        const p = z.set(path) catch return false;
        return linux.errno(linux.access(p, linux.F_OK)) == .SUCCESS;
    }

    pub fn mkdirP(_: *LinuxOps, path: []const u8) Error!void {
        var z: Z = undefined;
        const full = try z.set(path);
        var i: usize = 1;
        while (i <= path.len) : (i += 1) {
            if (i != path.len and path[i] != '/') continue;
            z.buf[i] = 0;
            const rc = linux.mkdir(full, 0o755);
            if (i != path.len) z.buf[i] = '/';
            if (linux.errno(rc) != .EXIST) try check(rc);
        }
    }

    /// Keeps boot text off the panel: kernel console messages drop to alerts only, the
    /// fbcon cursor stops blinking, and the visible console is cleared of stock boot text.
    /// Each write is best effort; a missing file leaves that part as it was.
    pub fn quietConsole(_: *LinuxOps) void {
        writeFile("/proc/sys/kernel/printk", "1 4 1 7\n");
        writeFile("/sys/class/graphics/fbcon/cursor_blink", "0\n");
        writeFile("/dev/tty0", "\x1b[?25l\x1b[2J\x1b[H");
    }

    /// Writes to the Argon card log once it is writable; only failure lines also reach the
    /// console, so a boot that powers off still says why on screen.
    pub fn log(self: *LinuxOps, line: []const u8) void {
        if (init.consoleWorthy(line)) {
            writeAll(2, line);
            writeAll(2, "\n");
        }
        if (self.log_file_len == 0) {
            const room = self.pending.len - self.pending_len;
            if (line.len + 1 > room) return; // drop rather than truncate a line
            @memcpy(self.pending[self.pending_len..][0..line.len], line);
            self.pending[self.pending_len + line.len] = '\n';
            self.pending_len += line.len + 1;
            return;
        }
        self.appendLog(line, "\n");
    }

    /// chdir, move the new root over `/`, chroot, chdir `/`.
    pub fn switchRoot(self: *LinuxOps, new_root: []const u8) Error!void {
        var z: Z = undefined;
        try check(linux.chdir(try z.set(new_root)));
        try check(linux.mount(".", "/", null, ms_move, 0));
        try check(linux.chroot("."));
        try check(linux.chdir("/"));
        self.setLogFile(init.log_path);
    }

    /// Sends the log to `path` from now on, flushing lines held so far.
    pub fn setLogFile(self: *LinuxOps, path: []const u8) void {
        if (path.len > self.log_file.len) return;
        std.mem.copyForwards(u8, self.log_file[0..path.len], path);
        self.log_file_len = path.len;
        if (self.pending_len > 0) {
            self.appendLog(self.pending[0..self.pending_len], "");
            self.pending_len = 0;
        }
    }

    fn appendLog(self: *LinuxOps, a: []const u8, b: []const u8) void {
        var z: Z = undefined;
        const p = z.set(self.log_file[0..self.log_file_len]) catch return;
        const rc = linux.open(p, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: linux.fd_t = @intCast(rc);
        writeAll(fd, a);
        writeAll(fd, b);
        _ = linux.fsync(fd);
        _ = linux.close(fd);
    }
};

fn writeFile(path: [:0]const u8, bytes: []const u8) void {
    const rc = linux.open(path, .{ .ACCMODE = .WRONLY, .NOCTTY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return;
    const fd: linux.fd_t = @intCast(rc);
    writeAll(fd, bytes);
    _ = linux.close(fd);
}

fn writeAll(fd: linux.fd_t, bytes: []const u8) void {
    var rest = bytes;
    while (rest.len > 0) {
        const rc = linux.write(fd, rest.ptr, rest.len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) return;
        rest = rest[rc..];
    }
}

fn check(rc: usize) Error!void {
    return switch (linux.errno(rc)) {
        .SUCCESS => {},
        .NOENT => error.NoEntry,
        .NODEV => error.NoDevice,
        .NXIO => error.NoDeviceOrAddress,
        .INVAL => error.Invalid,
        .ACCES => error.Access,
        .PERM => error.Permission,
        .BUSY => error.Busy,
        .IO => error.Io,
        .NOTDIR => error.NotDir,
        .ROFS => error.ReadOnlyFs,
        .NOMEM => error.NoMemory,
        else => error.Syscall,
    };
}

/// A NUL-terminated copy of a path.
const Z = struct {
    buf: [256]u8,

    fn set(self: *Z, s: []const u8) Error![:0]const u8 {
        if (s.len >= self.buf.len) return error.PathTooLong;
        @memcpy(self.buf[0..s.len], s);
        self.buf[s.len] = 0;
        return self.buf[0..s.len :0];
    }
};
