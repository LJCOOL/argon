//! Real Linux syscalls behind the `init.run` ops interface.
const std = @import("std");
const linux = std.os.linux;
const init = @import("init.zig");

/// Common errnos keep their name so the log says why a step failed.
pub const Error = error{ PathTooLong, Syscall, NoEntry, NoDevice, NoDeviceOrAddress, Invalid, Access, Permission, Busy, Io, NotDir, ReadOnlyFs, NoMemory };

const ms_move: u32 = linux.MS.MOVE;
const loop_ctl_get_free: u32 = 0x4C82;
const loop_set_fd: u32 = 0x4C00;
const loop_set_status64: u32 = 0x4C04;
const lo_flags_read_only: u32 = 1;

const LoopInfo64 = extern struct {
    device: u64 = 0,
    inode: u64 = 0,
    rdevice: u64 = 0,
    offset: u64 = 0,
    sizelimit: u64 = 0,
    number: u32 = 0,
    encrypt_type: u32 = 0,
    encrypt_key_size: u32 = 0,
    flags: u32 = 0,
    file_name: [64]u8 = @splat(0),
    crypt_name: [64]u8 = @splat(0),
    encrypt_key: [32]u8 = @splat(0),
    init: [2]u64 = .{ 0, 0 },
};

comptime {
    std.debug.assert(@sizeOf(LoopInfo64) == 232);
}

pub const LinuxOps = struct {
    /// Lines held until the Argon card is writable.
    pending: [4096]u8 = undefined,
    pending_len: usize = 0,
    /// Absolute log file path once the Argon card is writable.
    log_file: [96]u8 = undefined,
    log_file_len: usize = 0,

    pub fn mountFs(self: *LinuxOps, src: []const u8, dst: []const u8, fstype: []const u8, flags: u32, data: ?[]const u8) Error!void {
        var s: Z = undefined;
        var d: Z = undefined;
        var t: Z = undefined;
        var o: Z = undefined;
        const data_ptr: usize = if (data) |v| @intFromPtr((try o.set(v)).ptr) else 0;
        try check(linux.mount(try s.set(src), try d.set(dst), try t.set(fstype), flags, data_ptr));
        // A read-write remount under /cards is the Argon card: start its log.
        if (flags & init.ms_remount != 0 and flags & init.ms_rdonly == 0 and std.mem.startsWith(u8, dst, "/cards/")) {
            const dir = std.fmt.bufPrint(&self.log_file, "{s}/.logs", .{dst}) catch return;
            self.mkdirP(dir) catch {};
            const path = std.fmt.bufPrint(&self.log_file, "{s}/" ++ init.log_rel, .{dst}) catch return;
            self.setLogFile(path);
        }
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

    pub fn exists(_: *LinuxOps, path: []const u8) bool {
        var z: Z = undefined;
        const p = z.set(path) catch return false;
        return linux.errno(linux.access(p, linux.F_OK)) == .SUCCESS;
    }

    /// Names under /sys/class/block shaped `mmcblk<N>p<M>`.
    pub fn listPartitions(_: *LinuxOps, buf: *[16][32]u8) []const []const u8 {
        const S = struct {
            var names: [16][]const u8 = undefined;
        };
        const rc = linux.open("/sys/class/block", .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return &.{};
        const fd: linux.fd_t = @intCast(rc);
        defer _ = linux.close(fd);
        var count: usize = 0;
        var dents: [2048]u8 align(8) = undefined;
        while (count < buf.len) {
            const n = linux.getdents64(fd, &dents, dents.len);
            if (linux.errno(n) != .SUCCESS or n == 0) break;
            var off: usize = 0;
            while (off < n and count < buf.len) {
                const ent: *align(1) const linux.dirent64 = @ptrCast(&dents[off]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&dents[off + @offsetOf(linux.dirent64, "name")])), 0);
                off += ent.reclen;
                if (!isMmcPartition(name) or name.len > 32) continue;
                @memcpy(buf[count][0..name.len], name);
                S.names[count] = buf[count][0..name.len];
                count += 1;
            }
        }
        return S.names[0..count];
    }

    pub fn loopAttachReadOnly(_: *LinuxOps, file: []const u8, out: *[32]u8) Error![]const u8 {
        var z: Z = undefined;
        const ctl_rc = linux.open("/dev/loop-control", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        try check(ctl_rc);
        const ctl: linux.fd_t = @intCast(ctl_rc);
        const num_rc = linux.ioctl(ctl, loop_ctl_get_free, 0);
        _ = linux.close(ctl);
        try check(num_rc);
        const dev = std.fmt.bufPrint(out, "/dev/loop{d}", .{num_rc}) catch return error.PathTooLong;

        const file_rc = linux.open(try z.set(file), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        try check(file_rc);
        const file_fd: linux.fd_t = @intCast(file_rc);
        defer _ = linux.close(file_fd);
        var dz: Z = undefined;
        const loop_rc = linux.open(try dz.set(dev), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        try check(loop_rc);
        const loop_fd: linux.fd_t = @intCast(loop_rc);
        defer _ = linux.close(loop_fd);
        try check(linux.ioctl(loop_fd, loop_set_fd, @intCast(file_fd)));
        var info: LoopInfo64 = .{ .flags = lo_flags_read_only };
        const name_len = @min(file.len, info.file_name.len - 1);
        @memcpy(info.file_name[0..name_len], file[0..name_len]);
        try check(linux.ioctl(loop_fd, loop_set_status64, @intFromPtr(&info)));
        return dev;
    }

    /// mkdir -p `dst`, then mount; false on any failure (logged).
    pub fn tryMount(self: *LinuxOps, src: []const u8, dst: []const u8, fstype: []const u8, flags: u32, data: ?[]const u8) bool {
        var buf: [128]u8 = undefined;
        self.mkdirP(dst) catch |err| {
            self.log(std.fmt.bufPrint(&buf, "mkdir {s} failed: {t}", .{ dst, err }) catch "mkdir failed");
            return false;
        };
        self.mountFs(src, dst, fstype, flags, data) catch |err| {
            self.log(std.fmt.bufPrint(&buf, "mount {s} failed: {t}", .{ dst, err }) catch "mount failed");
            return false;
        };
        return true;
    }

    /// Copies `src` to a new `dst`. Reads until EOF, so /proc and /sys files work.
    pub fn copyFile(_: *LinuxOps, src: []const u8, dst: []const u8) Error!void {
        var z: Z = undefined;
        const in_rc = linux.open(try z.set(src), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        try check(in_rc);
        const in_fd: linux.fd_t = @intCast(in_rc);
        defer _ = linux.close(in_fd);
        const out_fd = try createFile(dst);
        defer _ = linux.close(out_fd);
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = linux.read(in_fd, &buf, buf.len);
            try check(n);
            if (n == 0) break;
            try writeAllChecked(out_fd, buf[0..n]);
        }
        _ = linux.fsync(out_fd);
    }

    /// Writes `bytes` to a new `path`.
    pub fn writeFile(_: *LinuxOps, path: []const u8, bytes: []const u8) Error!void {
        const fd = try createFile(path);
        defer _ = linux.close(fd);
        try writeAllChecked(fd, bytes);
        _ = linux.fsync(fd);
    }

    /// Writes the paths under `path`, one per line, `depth` levels deep.
    pub fn listDir(_: *LinuxOps, path: []const u8, out_file: []const u8, depth: u8) Error!void {
        const fd = try createFile(out_file);
        defer _ = linux.close(fd);
        var buf: [256]u8 = undefined;
        if (path.len > buf.len) return error.PathTooLong;
        @memcpy(buf[0..path.len], path);
        try listInto(fd, &buf, path.len, depth);
        _ = linux.fsync(fd);
    }

    pub fn sleepMs(_: *LinuxOps, ms: u32) void {
        const req: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast(@as(u64, ms % 1000) * std.time.ns_per_ms) };
        _ = linux.nanosleep(&req, null);
    }

    /// Writes to the console, and to the Argon card log once it is writable.
    pub fn log(self: *LinuxOps, line: []const u8) void {
        writeAll(2, line);
        writeAll(2, "\n");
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

    fn setLogFile(self: *LinuxOps, path: []const u8) void {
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

/// `mmcblk<digits>p<digits>`.
pub fn isMmcPartition(name: []const u8) bool {
    const prefix = "mmcblk";
    if (!std.mem.startsWith(u8, name, prefix)) return false;
    var i: usize = prefix.len;
    const disk_start = i;
    while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
    if (i == disk_start or i >= name.len or name[i] != 'p') return false;
    i += 1;
    const part_start = i;
    while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
    return i > part_start and i == name.len;
}

fn createFile(path: []const u8) Error!linux.fd_t {
    var z: Z = undefined;
    const rc = linux.open(try z.set(path), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    try check(rc);
    return @intCast(rc);
}

fn writeAllChecked(fd: linux.fd_t, bytes: []const u8) Error!void {
    var rest = bytes;
    while (rest.len > 0) {
        const rc = linux.write(fd, rest.ptr, rest.len);
        try check(rc);
        if (rc == 0) return error.Io;
        rest = rest[rc..];
    }
}

/// `buf[0..len]` is the directory; children are appended in place.
fn listInto(out: linux.fd_t, buf: *[256]u8, len: usize, depth: u8) Error!void {
    if (depth == 0) return;
    var z: Z = undefined;
    const rc = linux.open(try z.set(buf[0..len]), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    try check(rc);
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    var dents: [2048]u8 align(8) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &dents, dents.len);
        try check(n);
        if (n == 0) return;
        var off: usize = 0;
        while (off < n) {
            const ent: *align(1) const linux.dirent64 = @ptrCast(&dents[off]);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&dents[off + @offsetOf(linux.dirent64, "name")])), 0);
            off += ent.reclen;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            const child_len = len + 1 + name.len;
            if (child_len >= buf.len) continue;
            buf[len] = '/';
            @memcpy(buf[len + 1 .. child_len], name);
            buf[child_len] = '\n';
            try writeAllChecked(out, buf[0 .. child_len + 1]);
            // Symlinks are listed but not followed (/dev and /sys are full of them).
            if (ent.type == linux.DT.DIR) listInto(out, buf, child_len, depth - 1) catch {};
        }
    }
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
