//! Coordinates exclusive bootstrap ownership and normal startup waiting.
const std = @import("std");
const ownership = @import("ownership.zig");
const c = @cImport({
    @cUndef("_FORTIFY_SOURCE");
    @cDefine("_FORTIFY_SOURCE", "0");
    @cInclude("sys/file.h");
    @cInclude("sys/socket.h");
    @cInclude("sys/un.h");
    @cInclude("sys/wait.h");
    @cInclude("sys/stat.h");
    @cInclude("fcntl.h");
    @cInclude("stdio.h");
    @cInclude("stdlib.h");
    @cInclude("unistd.h");
    @cInclude("signal.h");
    @cInclude("time.h");
});

var pending_signal = std.atomic.Value(c_int).init(0);
fn receiveSignal(number: c_int) callconv(.c) void {
    pending_signal.store(number, .monotonic);
}

const Config = struct {
    early: bool,
    root: [:0]const u8,
    updater: [:0]const u8,
    state: [:0]const u8,
};

fn path(allocator: std.mem.Allocator, directory: []const u8, name: []const u8) ![:0]const u8 {
    return std.fmt.allocPrintSentinel(allocator, "{s}/{s}", .{ directory, name }, 0);
}

fn readCompletion(filename: [:0]const u8) !?ownership.Completion {
    const fd = c.open(filename.ptr, c.O_RDONLY);
    if (fd < 0) return null;
    defer _ = c.close(fd);
    var buffer: [64]u8 = undefined;
    const n = c.read(fd, &buffer, buffer.len);
    if (n <= 0 or n == buffer.len) return error.InvalidCompletion;
    return try ownership.decode(buffer[0..@intCast(n)]);
}

fn publish(filename: [:0]const u8, temporary: [:0]const u8, value: ownership.Completion) !void {
    var buffer: [64]u8 = undefined;
    const text = try ownership.encode(value, &buffer);
    const fd = c.open(temporary.ptr, c.O_WRONLY | c.O_CREAT | c.O_TRUNC, @as(c_uint, 0o600));
    if (fd < 0) return error.WriteFailed;
    defer _ = c.close(fd);
    if (c.write(fd, text.ptr, text.len) != text.len) return error.WriteFailed;
    if (c.rename(temporary.ptr, filename.ptr) != 0) return error.WriteFailed;
}

fn socketAddress(filename: [:0]const u8) !c.struct_sockaddr_un {
    var address: c.struct_sockaddr_un = std.mem.zeroes(c.struct_sockaddr_un);
    if (filename.len >= address.sun_path.len) return error.SocketPathTooLong;
    address.sun_family = c.AF_UNIX;
    if (@hasField(c.struct_sockaddr_un, "sun_len")) address.sun_len = @sizeOf(c.struct_sockaddr_un);
    @memcpy(@as([*]u8, @ptrCast(&address.sun_path))[0..filename.len], filename);
    return address;
}

fn notify(fd: c_int, address: *const c.struct_sockaddr_un, number: c_int) void {
    const byte: u8 = @intCast(number);
    _ = c.sendto(fd, &byte, 1, 0, @ptrCast(address), @sizeOf(c.struct_sockaddr_un));
}

fn logEvent(allocator: std.mem.Allocator, root: []const u8, event: []const u8) void {
    var now: std.c.timespec = undefined;
    if (c.clock_gettime(c.CLOCK_MONOTONIC, @ptrCast(&now)) != 0) return;
    var buffer: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{s} uptime={d}.{d:0>3}\n", .{ event, now.sec, @divTrunc(now.nsec, 1000000) }) catch return;
    _ = c.write(c.STDOUT_FILENO, text.ptr, text.len);
    const directory = path(allocator, root, ".logs") catch return;
    _ = c.mkdir(directory.ptr, 0o755);
    const filename = path(allocator, directory, "argon-boot.log") catch return;
    const fd = c.open(filename.ptr, c.O_WRONLY | c.O_CREAT | c.O_APPEND, @as(c_uint, 0o644));
    if (fd < 0) return;
    defer _ = c.close(fd);
    _ = c.write(fd, text.ptr, text.len);
}

fn signalStatus(number: c_int) u8 {
    return @intCast(128 + number);
}

fn hold() u8 {
    while (pending_signal.load(.monotonic) == 0) _ = c.usleep(20000);
    return signalStatus(pending_signal.load(.monotonic));
}

fn run(allocator: std.mem.Allocator, config: Config) !u8 {
    logEvent(allocator, config.root, if (config.early) "early-entry" else "normal-entry");
    if (c.mkdir(config.state.ptr, 0o700) != 0 and c.access(config.state.ptr, c.F_OK) != 0) return error.StateUnavailable;
    const lock_path = try path(allocator, config.state, "owner.lock");
    const completion_path = try path(allocator, config.state, "completion");
    const temporary_path = try path(allocator, config.state, "completion.tmp");
    const started_path = try path(allocator, config.state, "started");
    const control_path = try path(allocator, config.state, "control.sock");
    var address = try socketAddress(control_path);
    const lock = c.open(lock_path.ptr, c.O_RDWR | c.O_CREAT, @as(c_uint, 0o600));
    if (lock < 0) return error.LockUnavailable;
    defer _ = c.close(lock);
    const control = c.socket(c.AF_UNIX, c.SOCK_DGRAM, 0);
    if (control < 0) return error.SocketUnavailable;
    defer _ = c.close(control);

    _ = c.fcntl(control, c.F_SETFL, @as(c_int, c.O_NONBLOCK));
    var notified: c_int = 0;
    while (c.flock(lock, c.LOCK_EX | c.LOCK_NB) != 0) {
        if (config.early) return 0;
        const number = pending_signal.load(.monotonic);
        if (number != 0) {
            notify(control, &address, number);
            notified = number;
        }
        _ = c.usleep(20000);
    }

    logEvent(allocator, config.root, "ownership-acquired");
    const completed = readCompletion(completion_path) catch return hold();
    if (completed) |value| {
        if (value.began or config.early) return value.status;
        _ = c.unlink(completion_path.ptr);
    } else if (c.access(started_path.ptr, c.F_OK) == 0) {
        _ = c.write(c.STDERR_FILENO, "argon-boot: abandoned ownership; boot held\n", 41);
        return hold();
    }
    if (notified != 0 or pending_signal.load(.monotonic) != 0) return signalStatus(pending_signal.load(.monotonic));
    if (config.early) {
        for ([_][]const u8{ "argon.zip", ".updates/profile-journal", ".updates/rollback", ".updates/rollback-journal" }) |relative| {
            const filename = try path(allocator, config.root, relative);
            if (c.access(filename.ptr, c.F_OK) == 0) {
                logEvent(allocator, config.root, "maintenance-deferred");
                return 0;
            }
        }
    }
    if (c.access(config.updater.ptr, c.R_OK) != 0) {
        try publish(completion_path, temporary_path, .{ .began = false, .status = 1 });
        return 1;
    }
    _ = c.unlink(control_path.ptr);
    if (c.bind(control, @ptrCast(&address), @sizeOf(c.struct_sockaddr_un)) != 0) return error.SocketUnavailable;
    defer _ = c.unlink(control_path.ptr);
    if (c.setenv("ARGON_ROOT", config.root.ptr, 1) != 0) return error.EnvironmentFailed;
    if (c.setenv("ARGON_BOOT_ENTRY", if (config.early) "early" else "normal", 1) != 0) return error.EnvironmentFailed;
    const started = c.open(started_path.ptr, c.O_WRONLY | c.O_CREAT | c.O_EXCL, @as(c_uint, 0o600));
    if (started < 0) return hold();
    _ = c.close(started);
    logEvent(allocator, config.root, "supervisor-start");
    // Hold signals across fork so none lands in the child before its handlers reset.
    var held: c.sigset_t = undefined;
    var previous: c.sigset_t = undefined;
    _ = c.sigemptyset(&held);
    _ = c.sigaddset(&held, c.SIGTERM);
    _ = c.sigaddset(&held, c.SIGINT);
    _ = c.sigaddset(&held, c.SIGHUP);
    _ = c.sigprocmask(c.SIG_BLOCK, &held, &previous);
    const child = c.fork();
    if (child < 0) {
        _ = c.sigprocmask(c.SIG_SETMASK, &previous, null);
        _ = c.unlink(started_path.ptr);
        try publish(completion_path, temporary_path, .{ .began = false, .status = 1 });
        return 1;
    }
    if (child == 0) {
        _ = c.close(control);
        _ = c.setpgid(0, 0);
        _ = c.signal(c.SIGTERM, null);
        _ = c.signal(c.SIGINT, null);
        _ = c.signal(c.SIGHUP, null);
        _ = c.sigprocmask(c.SIG_SETMASK, &previous, null);
        const argv = [_:null]?[*:0]const u8{ "/bin/sh", config.updater.ptr, "--argon-supervisor" };
        _ = c.execv("/bin/sh", @ptrCast(&argv));
        c._exit(1);
    }
    _ = c.sigprocmask(c.SIG_SETMASK, &previous, null);
    _ = c.setpgid(child, child);
    var status: c_int = 0;
    var forwarded: c_int = 0;
    while (true) {
        const waited = c.waitpid(child, &status, c.WNOHANG);
        if (waited == child) break;
        var number = pending_signal.load(.monotonic);
        var byte: u8 = 0;
        if (c.recv(control, &byte, 1, c.MSG_DONTWAIT) == 1) {
            if (byte == c.SIGTERM or byte == c.SIGINT or byte == c.SIGHUP) number = byte;
        }
        if (number != 0 and number != forwarded) {
            _ = c.kill(-child, number);
            forwarded = number;
        }
        _ = c.usleep(20000);
    }
    const code: u8 = if ((status & 0x7f) == 0) @intCast((status >> 8) & 0xff) else @intCast(128 + (status & 0x7f));
    const began = !(config.early and code == 125);
    if (!began) _ = c.unlink(started_path.ptr);
    try publish(completion_path, temporary_path, .{ .began = began, .status = code });
    return code;
}

/// Runs the early owner or waits synchronously on normal startup.
pub fn main(init: std.process.Init) void {
    const allocator = init.arena.allocator();
    const args = init.minimal.args.toSlice(allocator) catch std.process.exit(1);
    if (args.len != 9) std.process.exit(2);
    var entry: ?bool = null;
    var root: ?[:0]const u8 = null;
    var updater: ?[:0]const u8 = null;
    var state: ?[:0]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const key = args[i];
        const value = args[i + 1];
        if (std.mem.eql(u8, key, "--entry") and entry == null) {
            if (std.mem.eql(u8, value, "early")) entry = true else if (std.mem.eql(u8, value, "normal")) entry = false else std.process.exit(2);
        } else if (std.mem.eql(u8, key, "--root") and root == null) {
            root = allocator.dupeZ(u8, value) catch std.process.exit(1);
        } else if (std.mem.eql(u8, key, "--updater") and updater == null) {
            updater = allocator.dupeZ(u8, value) catch std.process.exit(1);
        } else if (std.mem.eql(u8, key, "--state-dir") and state == null) {
            state = allocator.dupeZ(u8, value) catch std.process.exit(1);
        } else std.process.exit(2);
    }
    const config = Config{ .early = entry orelse std.process.exit(2), .root = root orelse std.process.exit(2), .updater = updater orelse std.process.exit(2), .state = state orelse std.process.exit(2) };
    if (config.root.len == 0 or config.root[0] != '/' or config.updater.len == 0 or config.updater[0] != '/' or config.state.len == 0 or config.state[0] != '/') std.process.exit(2);
    _ = c.signal(c.SIGTERM, receiveSignal);
    _ = c.signal(c.SIGINT, receiveSignal);
    _ = c.signal(c.SIGHUP, receiveSignal);
    const code = run(allocator, config) catch {
        if (config.early) std.process.exit(1);
        std.process.exit(hold());
    };
    std.process.exit(code);
}
