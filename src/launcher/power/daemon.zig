//! Runs background power, lid, headphone monitoring.

const std = @import("std");
const linux = std.os.linux;
const builtin = @import("builtin");
const device = @import("device");
const buttons = @import("input").buttons;
const vol_brt = @import("vol_brt");
const power = @import("power");
const lifecycle = @import("lifecycle");

const LOCK_EX: usize = 2;
const LOCK_UN: usize = 8;
const LOCK_NB: usize = 4;
const STOP_WAIT_LOOPS: u8 = 5;
const READY_WAIT_LOOPS: u8 = 50;

const WaitResult = enum { pending, reaped, failed };
const WorkerWriteResult = enum { written, retry, closed, failed };
const ShutdownWriteResult = enum { progress, retry, failed };
const PoweroffSequence = enum { waiting_started, waiting_complete, complete };
const PoweroffResult = enum { complete, incomplete, signaled };
const StatusDrainResult = enum { empty, closed, protocol_failed, read_failed };
const ShutdownRequestKind = enum { rendered, unrendered, invalid };
const TransientCleanupResult = enum { cleared, absent, failed };
const PoweroffOps = struct {
    power_off: *const fn () void,
    release_owner: *const fn (*power.OwnerHold) void,
    publish_complete: *const fn (i32) void,
};

fn syscallError(raw: usize) ?linux.E {
    const result: isize = @bitCast(raw);
    if (result >= 0) return null;
    return @enumFromInt(-result);
}

fn encodeWorkerEvent(event: lifecycle.WorkerEvent) u8 {
    return lifecycle.encodeWorkerEvent(event);
}

fn decodeWorkerEvent(byte: u8) ?lifecycle.WorkerEvent {
    return lifecycle.decodeWorkerEvent(byte);
}

fn classifyWaitStatus(status: u32) lifecycle.WaitKind {
    return lifecycle.classifyWaitStatus(status);
}

fn advancePoweroffSequence(sequence: *PoweroffSequence, event: lifecycle.WorkerEvent) bool {
    switch (sequence.*) {
        .waiting_started => {
            if (event != .poweroff_started) return false;
            sequence.* = .waiting_complete;
        },
        .waiting_complete => {
            if (event != .poweroff_complete) return false;
            sequence.* = .complete;
        },
        .complete => return false,
    }
    return true;
}

fn classifyPoweroffResult(status: lifecycle.WaitKind, sequence: PoweroffSequence) PoweroffResult {
    // Once poweroff has started, init killing the worker is the shutdown itself.
    if (status == .signaled) return if (sequence == .waiting_started) .signaled else .complete;
    return if (sequence == .complete) .complete else .incomplete;
}

fn classifyPoweroffPoll(sequence: PoweroffSequence) PowerWorkerPollResult {
    return if (sequence == .waiting_started) .running else .poweroff_started;
}

fn classifyShutdownRequestContent(content: []const u8) ShutdownRequestKind {
    return if (std.mem.eql(u8, std.mem.trim(u8, content, " \t\r\n"), "1"))
        .rendered
    else if (std.mem.eql(u8, std.mem.trim(u8, content, " \t\r\n"), "0"))
        .unrendered
    else
        .invalid;
}

fn isAtomicShutdownPublicationPath(consumed_path: []const u8, staging_path: []const u8) bool {
    return !std.mem.eql(u8, consumed_path, staging_path) and
        std.mem.startsWith(u8, staging_path, consumed_path) and
        std.mem.endsWith(u8, staging_path, ".tmp");
}

fn classifyWaitResult(result: isize, pid: linux.pid_t) WaitResult {
    if (result == 0) return .pending;
    if (result == @as(isize, @intCast(pid))) return .reaped;
    return .failed;
}

fn classifyWorkerWrite(raw: usize) WorkerWriteResult {
    const result: isize = @bitCast(raw);
    if (result > 0) return .written;
    if (result < 0) {
        return switch (@as(linux.E, @enumFromInt(-result))) {
            .INTR => .retry,
            .PIPE => .closed,
            else => .failed,
        };
    }
    return .failed;
}

fn classifyShutdownWrite(raw: usize) ShutdownWriteResult {
    const result: isize = @bitCast(raw);
    if (result > 0) return .progress;
    if (result < 0 and @as(linux.E, @enumFromInt(-result)) == .INTR) return .retry;
    return .failed;
}

fn classifyTransientCleanup(raw: usize) TransientCleanupResult {
    return if (syscallError(raw)) |err| if (err == .NOENT) .absent else .failed else .cleared;
}

fn commandStopStatus(read_result: isize, event: ?lifecycle.WorkerEvent) ?lifecycle.WorkerEvent {
    if (read_result == 0) return .stop;
    if (read_result != 1) return null;
    return if (event == .stop) .stop else null;
}

fn classifyLockFailure(err: linux.E) lifecycle.ExitKind {
    return switch (err) {
        .AGAIN, .ACCES => .already_running,
        else => .restartable,
    };
}

fn sleepWorkerInterval() void {
    const request = linux.timespec{ .sec = 0, .nsec = 100_000_000 };
    _ = linux.nanosleep(&request, null);
}

fn closeFd(fd: *i32) void {
    if (fd.* < 0) return;
    _ = linux.close(fd.*);
    fd.* = -1;
}

fn writeWorkerByte(fd: i32, byte: u8) bool {
    while (true) {
        switch (classifyWorkerWrite(linux.write(fd, @ptrCast(&byte), 1))) {
            .written => return true,
            .retry => continue,
            .closed, .failed => return false,
        }
    }
}

fn drainWorkerStatus(fd: i32, sequence: *PoweroffSequence) StatusDrainResult {
    var byte: u8 = undefined;
    while (true) {
        const raw = linux.read(fd, @ptrCast(&byte), 1);
        const result: isize = @bitCast(raw);
        if (result > 0) {
            const event = decodeWorkerEvent(byte) orelse return .protocol_failed;
            if (!advancePoweroffSequence(sequence, event)) return .protocol_failed;
            continue;
        }
        if (result == 0) return .closed;
        const err = @as(linux.E, @enumFromInt(-result));
        if (err == .INTR) continue;
        if (err == .AGAIN) return .empty;
        return .read_failed;
    }
}

fn clearTransientWorkerState() !void {
    if (comptime builtin.os.tag != .linux) return;
    var request_lock_fd = try openShutdownRequestLock();
    defer closeShutdownRequestLock(&request_lock_fd);
    if (classifyTransientCleanup(linux.unlinkat(linux.AT.FDCWD, device.shutdown_requested_tmpfs_path, 0)) == .failed) {
        return error.ShutdownStateCleanupFailed;
    }
    if (classifyTransientCleanup(linux.unlinkat(linux.AT.FDCWD, device.shutdown_requested_staging_tmpfs_path, 0)) == .failed) {
        return error.ShutdownStagingCleanupFailed;
    }
    if (classifyTransientCleanup(linux.unlinkat(linux.AT.FDCWD, device.emulator_pid_file, 0)) == .failed) {
        return error.EmulatorPidCleanupFailed;
    }
}

fn shutdownRequestContent() []const u8 {
    return "0\n";
}

fn writeShutdownRequest(fd: i32, content: []const u8) bool {
    var offset: usize = 0;
    while (offset < content.len) {
        const raw = linux.write(fd, content.ptr + offset, content.len - offset);
        const result: isize = @bitCast(raw);
        switch (classifyShutdownWrite(raw)) {
            .progress => offset += @intCast(result),
            .retry => continue,
            .failed => return false,
        }
    }
    return true;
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
    if (syscallError(prctl_ret) != null) return false;
    return linux.getppid() == parent_pid;
}

fn ignoreSigpipe() void {
    if (comptime builtin.os.tag != .linux) return;
    var action: linux.Sigaction = .{
        .handler = .{ .handler = @ptrFromInt(1) },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(linux.SIG.PIPE, &action, null);
}

fn waitChildNoHang(pid: linux.pid_t, status: *u32) WaitResult {
    while (true) {
        const raw = linux.waitpid(pid, status, linux.W.NOHANG);
        const result: isize = @bitCast(raw);
        if (result < 0 and @as(linux.E, @enumFromInt(-result)) == .INTR) continue;
        return classifyWaitResult(result, pid);
    }
}

fn waitChild(pid: linux.pid_t, status: *u32) bool {
    while (true) {
        const raw = linux.waitpid(pid, status, 0);
        const result: isize = @bitCast(raw);
        if (result == @as(isize, @intCast(pid))) return true;
        if (@as(linux.E, @enumFromInt(-result)) == .INTR) continue;
        return false;
    }
}

fn openWorkerLock() !i32 {
    const raw = linux.open(device.launcher_lock_path, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, 0o644);
    const result: isize = @bitCast(raw);
    if (result < 0) return error.LockOpenFailed;
    const fd: i32 = @intCast(result);

    if (syscallError(linux.syscall2(.flock, @intCast(fd), LOCK_EX | LOCK_NB))) |err| {
        _ = linux.close(fd);
        return if (classifyLockFailure(err) == .already_running) error.AlreadyRunning else error.LockFailed;
    }
    return fd;
}

fn openShutdownRequestLock() !i32 {
    const raw = linux.open(device.shutdown_request_lock_path, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, 0o644);
    const result: isize = @bitCast(raw);
    if (result < 0) return error.ShutdownRequestLockOpenFailed;
    const fd: i32 = @intCast(result);
    if (syscallError(linux.syscall2(.flock, @intCast(fd), LOCK_EX)) != null) {
        _ = linux.close(fd);
        return error.ShutdownRequestLockFailed;
    }
    return fd;
}

fn closeShutdownRequestLock(fd: *i32) void {
    if (fd.* < 0) return;
    _ = linux.syscall2(.flock, @intCast(fd.*), LOCK_UN);
    _ = linux.close(fd.*);
    fd.* = -1;
}

fn createWorkerPipe(fds: *[2]i32) !void {
    const raw = linux.pipe2(@ptrCast(fds), .{ .CLOEXEC = true, .NONBLOCK = true });
    if (syscallError(raw) != null) return error.PipeFailed;
}

fn waitForReady(status_fd: i32) !void {
    var loop: u8 = 0;
    while (loop < READY_WAIT_LOOPS) : (loop += 1) {
        var poll_fd = linux.pollfd{ .fd = status_fd, .events = linux.POLL.IN | linux.POLL.HUP, .revents = 0 };
        const raw = linux.poll(@ptrCast(&poll_fd), 1, 100);
        const result: isize = @bitCast(raw);
        if (result < 0) {
            if (@as(linux.E, @enumFromInt(-result)) == .INTR) continue;
            return error.ReadinessPollFailed;
        }
        if (result == 0) continue;

        var byte: u8 = undefined;
        const read_raw = linux.read(status_fd, @ptrCast(&byte), 1);
        const read_result: isize = @bitCast(read_raw);
        if (read_result == 1 and decodeWorkerEvent(byte) == .ready) return;
        if (read_result == 0 or poll_fd.revents & linux.POLL.HUP != 0) return error.WorkerExitedBeforeReady;
    }
    return error.ReadinessTimeout;
}

/// Describes why the retained worker did not complete a normal poweroff protocol.
pub const PoweroffWaitError = error{
    PoweroffIncomplete,
    PoweroffProtocolFailed,
    PoweroffStatusReadFailed,
    PoweroffSignaled,
    PoweroffWaitFailed,
};

fn classifyPoweroffPollWait(result: WaitResult) ?PoweroffWaitError {
    return if (result == .failed) error.PoweroffWaitFailed else null;
}

/// Reports a nonblocking observation of the retained worker.
pub const PowerWorkerPollResult = enum {
    /// The child remains active without a poweroff-start event.
    running,
    /// The child emitted poweroff_started; call waitForPoweroff to await completion.
    poweroff_started,
};

/// Owns the power worker process, its protocol descriptors, and singleton lock.
pub const PowerWorker = struct {
    lock_fd: i32,
    command_fd: i32,
    status_fd: i32,
    /// Retains the child process identifier for explicit lifecycle control.
    pid: linux.pid_t,
    reaped: bool = false,
    poweroff_sequence: PoweroffSequence = .waiting_started,
    poweroff_status: u32 = 0,
    poweroff_status_valid: bool = false,
    status_closed: bool = false,

    /// Starts the worker child after acquiring the singleton lock and readiness byte.
    pub fn start() !PowerWorker {
        ignoreSigpipe();
        var lock_fd = try openWorkerLock();
        errdefer {
            if (lock_fd >= 0) {
                _ = linux.syscall2(.flock, @intCast(lock_fd), LOCK_UN);
                closeFd(&lock_fd);
            }
        }
        try clearTransientWorkerState();

        var command_pipe: [2]i32 = undefined;
        createWorkerPipe(&command_pipe) catch return error.PipeFailed;
        errdefer {
            _ = linux.close(command_pipe[0]);
            _ = linux.close(command_pipe[1]);
        }

        var status_pipe: [2]i32 = undefined;
        createWorkerPipe(&status_pipe) catch return error.PipeFailed;
        errdefer {
            _ = linux.close(status_pipe[0]);
            _ = linux.close(status_pipe[1]);
        }

        const parent_pid = linux.getpid();
        const fork_raw = linux.fork();
        const fork_result: isize = @bitCast(fork_raw);
        if (fork_result < 0) return error.ForkFailed;
        const child_pid: linux.pid_t = @intCast(fork_result);
        if (child_pid == 0) {
            if (!installParentDeathSignal(parent_pid)) linux.exit(1);
            _ = linux.close(command_pipe[1]);
            _ = linux.close(status_pipe[0]);
            _ = linux.close(lock_fd);
            runDaemon(parent_pid, command_pipe[0], status_pipe[1]);
        }

        closeFd(&command_pipe[0]);
        closeFd(&status_pipe[1]);
        var worker = PowerWorker{
            .lock_fd = lock_fd,
            .command_fd = command_pipe[1],
            .status_fd = status_pipe[0],
            .pid = child_pid,
        };
        waitForReady(worker.status_fd) catch |err| {
            _ = linux.kill(child_pid, linux.SIG.KILL);
            var status: u32 = 0;
            const reaped = waitChild(child_pid, &status);
            worker.reaped = reaped;
            worker.closeOwned();
            command_pipe[1] = -1;
            status_pipe[0] = -1;
            if (!reaped) power.daemonLog("PowerWorker.start: retaining lock after reap failure");
            lock_fd = -1;
            return err;
        };
        return worker;
    }

    fn markReaped(self: *PowerWorker, status: u32) void {
        self.reaped = true;
        self.poweroff_status = status;
        self.poweroff_status_valid = true;
    }

    fn trackPoweroffStatus(self: *PowerWorker) PoweroffWaitError!void {
        switch (drainWorkerStatus(self.status_fd, &self.poweroff_sequence)) {
            .empty => {},
            .closed => self.status_closed = true,
            .protocol_failed => return error.PoweroffProtocolFailed,
            .read_failed => return error.PoweroffStatusReadFailed,
        }
    }

    fn poweroffResult(self: *PowerWorker) PoweroffResult {
        if (!self.poweroff_status_valid) return .incomplete;
        return classifyPoweroffResult(classifyWaitStatus(self.poweroff_status), self.poweroff_sequence);
    }

    fn finishPoweroff(self: *PowerWorker) PoweroffWaitError!void {
        switch (self.poweroffResult()) {
            .complete => return,
            .incomplete => return error.PoweroffIncomplete,
            .signaled => return error.PoweroffSignaled,
        }
    }

    fn finishPoweroffPoll(self: *PowerWorker) PoweroffWaitError!PowerWorkerPollResult {
        return switch (self.poweroffResult()) {
            .complete => .poweroff_started,
            .incomplete => error.PoweroffIncomplete,
            .signaled => error.PoweroffSignaled,
        };
    }

    /// Polls the worker without blocking; returns its latched poweroff start or an explicit failure.
    pub fn pollPoweroff(self: *PowerWorker) PoweroffWaitError!PowerWorkerPollResult {
        if (self.reaped) return self.finishPoweroffPoll();
        try self.trackPoweroffStatus();

        var status: u32 = 0;
        switch (waitChildNoHang(self.pid, &status)) {
            .pending => {
                if (self.status_closed and self.poweroff_sequence != .complete) return error.PoweroffIncomplete;
            },
            .reaped => {
                self.markReaped(status);
                try self.trackPoweroffStatus();
                return self.finishPoweroffPoll();
            },
            .failed => {
                power.daemonLog("pollPoweroff: waitpid failed");
                return classifyPoweroffPollWait(.failed).?;
            },
        }
        return classifyPoweroffPoll(self.poweroff_sequence);
    }

    /// Sends cooperative stop, escalates if needed, reaps the child, and releases resources.
    pub fn stopAndWait(self: *PowerWorker) void {
        if (!self.reaped) {
            _ = writeWorkerByte(self.command_fd, encodeWorkerEvent(.stop));
            if (self.waitBounded(STOP_WAIT_LOOPS) != .reaped) {
                _ = linux.kill(self.pid, linux.SIG.TERM);
                if (self.waitBounded(STOP_WAIT_LOOPS) != .reaped) {
                    _ = linux.kill(self.pid, linux.SIG.KILL);
                    var status: u32 = 0;
                    if (waitChild(self.pid, &status)) self.markReaped(status);
                }
            }
        }
        self.closeOwned();
    }

    /// Waits for normal poweroff; errors leave unreaped ownership for stopAndWait to finish.
    pub fn waitForPoweroff(self: *PowerWorker) PoweroffWaitError!void {
        defer self.closeOwned();
        while (!self.reaped) {
            _ = try self.pollPoweroff();
            if (self.reaped) break;
            if (self.status_closed) {
                sleepWorkerInterval();
            } else {
                var poll_fd = linux.pollfd{ .fd = self.status_fd, .events = linux.POLL.IN | linux.POLL.HUP, .revents = 0 };
                _ = linux.poll(@ptrCast(&poll_fd), 1, 100);
            }
        }
        try self.finishPoweroff();
    }

    fn escalateAndReap(self: *PowerWorker) void {
        _ = linux.kill(self.pid, linux.SIG.TERM);
        if (self.waitBounded(STOP_WAIT_LOOPS) == .reaped) return;
        _ = linux.kill(self.pid, linux.SIG.KILL);
        var status: u32 = 0;
        if (waitChild(self.pid, &status)) self.markReaped(status);
    }

    fn waitBounded(self: *PowerWorker, loops: u8) WaitResult {
        var index: u8 = 0;
        while (index < loops) : (index += 1) {
            var status: u32 = 0;
            switch (waitChildNoHang(self.pid, &status)) {
                .pending => {},
                .reaped => {
                    self.markReaped(status);
                    return .reaped;
                },
                .failed => return .failed,
            }
            sleepWorkerInterval();
        }
        return .pending;
    }

    fn closeOwned(self: *PowerWorker) void {
        closeFd(&self.command_fd);
        closeFd(&self.status_fd);
        if (!self.reaped) return;
        if (self.lock_fd >= 0) {
            _ = linux.syscall2(.flock, @intCast(self.lock_fd), LOCK_UN);
            closeFd(&self.lock_fd);
        }
    }
};

var compatibility_worker: ?PowerWorker = null;

/// Describes why a worker poweroff request could not be delivered.
pub const PowerOffRequestError = error{
    UnsupportedPlatform,
    ShutdownRequestLockOpenFailed,
    ShutdownRequestLockFailed,
    OpenFailed,
    WriteFailed,
    CloseFailed,
    PublishFailed,
    CleanupFailed,
};

/// Starts the owned worker while preserving the legacy daemon launch result API.
pub fn forkDaemon() linux.E {
    const worker = PowerWorker.start() catch |err| return switch (err) {
        error.AlreadyRunning => .ACCES,
        else => .IO,
    };
    compatibility_worker = worker;
    return .SUCCESS;
}

/// Requests retained worker poweroff; callers must handle errors before waiting for completion.
pub fn requestPowerOff() PowerOffRequestError!void {
    if (comptime builtin.os.tag != .linux) return error.UnsupportedPlatform;

    const consumed_path: [*:0]const u8 = device.shutdown_requested_tmpfs_path;
    const staging_path: [*:0]const u8 = device.shutdown_requested_staging_tmpfs_path;
    if (!isAtomicShutdownPublicationPath(std.mem.span(consumed_path), std.mem.span(staging_path))) return error.PublishFailed;

    var request_lock_fd = try openShutdownRequestLock();
    defer closeShutdownRequestLock(&request_lock_fd);

    const fd_raw = linux.open(staging_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return error.OpenFailed;
    const fd: i32 = @intCast(fd_i);
    const content = shutdownRequestContent();

    const write_ok = writeShutdownRequest(fd, content);
    const close_result = syscallError(linux.close(fd));
    if (!write_ok) {
        if (!cleanupShutdownRequestStaging(staging_path)) return error.CleanupFailed;
        return error.WriteFailed;
    }
    if (close_result != null) {
        if (!cleanupShutdownRequestStaging(staging_path)) return error.CleanupFailed;
        return error.CloseFailed;
    }
    if (syscallError(linux.renameat(linux.AT.FDCWD, staging_path, linux.AT.FDCWD, consumed_path)) != null) {
        if (!cleanupShutdownRequestStaging(staging_path)) return error.CleanupFailed;
        return error.PublishFailed;
    }
}

fn cleanupShutdownRequestStaging(staging_path: [*:0]const u8) bool {
    return classifyTransientCleanup(linux.unlinkat(linux.AT.FDCWD, staging_path, 0)) != .failed;
}

const InputEvent = extern struct {
    time_sec: isize,
    time_usec: isize,
    type: u16,
    code: u16,
    value: i32,
};

const EV_KEY: u16 = 0x01;

const BatteryMonitor = struct {
    next_poll_ns: ?i64 = null,
    low_samples: u8 = 0,

    fn observe(self: *BatteryMonitor, reading: ?AxpReading) bool {
        const value = reading orelse {
            self.low_samples = 0;
            return false;
        };
        if (value.pct > 5 or value.charging) {
            self.low_samples = 0;
            return false;
        }
        self.low_samples = @min(self.low_samples + 1, 3);
        return self.low_samples == 3;
    }

    fn pollDue(self: *BatteryMonitor, now_ns: i64) bool {
        if (self.next_poll_ns) |next| {
            if (now_ns < next) return false;
        }
        self.next_poll_ns = now_ns + 2_000_000_000;
        return true;
    }
};

const DaemonState = struct {
    owner_pid: linux.pid_t,
    lid_closed: bool = false,

    power_down_mono_ns: i64 = 0,

    critical_battery_triggered: bool = false,
    battery_monitor: BatteryMonitor = .{},

    headphone_prev: i8 = -1,
    pending_mute: ?bool = null,
    scan_counter: u8 = 0,

    shutdown_in_progress: bool = false,

    sleep_pending: bool = false,
    wake_guard_until_ns: i64 = 0,
    woke_at_ns: i64 = 0,
};

const short_press_limit_ns: i64 = 2_000_000_000;
// On the Brick, power presses within 1 s of a resume are spurious.
const wake_guard_ns: i64 = 1_000_000_000;

const PowerRelease = enum { ignore, sleep };

fn classifyPowerRelease(elapsed_ns: i64, suspend_capable: bool, shutdown_in_progress: bool, sleep_pending: bool) PowerRelease {
    if (!suspend_capable or shutdown_in_progress or sleep_pending) return .ignore;
    return if (elapsed_ns < short_press_limit_ns) .sleep else .ignore;
}

/// Resets power key state on wake and ignores the key for `wake_guard_ns`.
fn armWakeGuard(state: *DaemonState, now_ns: i64) void {
    state.wake_guard_until_ns = now_ns + wake_guard_ns;
    state.woke_at_ns = now_ns;
    state.power_down_mono_ns = 0;
}

/// Returns true when a power event falls inside the wake guard and must be dropped.
fn powerEventGuarded(state: *DaemonState, value: i32, now_ns: i64) bool {
    _ = value;
    return now_ns < state.wake_guard_until_ns;
}

/// Holds the daemon's input descriptor, opened once the input device exists.
const InputSource = struct {
    fd: i32 = -1,

    /// Opens the device through `open_fn` while the source is closed.
    pub fn ensure(self: *InputSource, open_fn: *const fn () isize) void {
        if (self.fd >= 0) return;
        const rc = open_fn();
        if (rc >= 0) self.fd = @intCast(rc);
    }

    fn close(self: *InputSource) void {
        if (self.fd >= 0) _ = linux.close(self.fd);
        self.fd = -1;
    }
};

// The Brick merged device appears after the daemon forks, so the daemon opens it lazily.
fn openInputDevice() isize {
    return @bitCast(linux.open(device.config.input_device, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
}

fn runDaemon(owner_pid: linux.pid_t, command_fd: i32, status_fd: i32) noreturn {
    power.daemonLog("daemon started");

    var input_source: InputSource = .{};
    daemonLoop(owner_pid, &input_source, command_fd, status_fd);
    input_source.close();
    _ = linux.close(command_fd);
    _ = linux.close(status_fd);
    linux.exit(0);
}

fn daemonLoop(owner_pid: linux.pid_t, input_source: *InputSource, command_fd: i32, status_fd: i32) void {
    var state = DaemonState{ .owner_pid = owner_pid };

    state.lid_closed = readHallValue();

    initBattery();

    checkHeadphone(&state);
    power.daemonLog("headphone: jack detect initialized");

    _ = writeWorkerByte(status_fd, encodeWorkerEvent(.ready));

    while (true) {
        input_source.ensure(&openInputDevice);
        const event0_fd = input_source.fd;
        sleep_input_fd = event0_fd;
        var pfds = [_]linux.pollfd{
            .{ .fd = if (event0_fd >= 0) event0_fd else -1, .events = if (event0_fd >= 0) linux.POLL.IN else 0, .revents = 0 },
            .{ .fd = command_fd, .events = linux.POLL.IN, .revents = 0 },
        };

        const timeout_ms: i32 = 100;

        const poll_ret = linux.poll(@ptrCast(&pfds), pfds.len, timeout_ms);
        const poll_ret_i: isize = @bitCast(poll_ret);

        if (poll_ret_i > 0) {
            if (pfds[1].revents & linux.POLL.IN != 0 or pfds[1].revents & linux.POLL.HUP != 0) {
                var command: u8 = undefined;
                const command_raw = linux.read(command_fd, @ptrCast(&command), 1);
                const command_result: isize = @bitCast(command_raw);
                const command_event = if (command_result == 1) decodeWorkerEvent(command) else null;
                if (commandStopStatus(command_result, command_event)) |status| {
                    _ = writeWorkerByte(status_fd, encodeWorkerEvent(status));
                    return;
                }
            }
            if (event0_fd >= 0 and pfds[0].revents & linux.POLL.IN != 0) {
                var ev: InputEvent = undefined;
                const n = linux.read(event0_fd, @ptrCast(&ev), @sizeOf(InputEvent));
                const n_i: isize = @bitCast(n);
                if (n_i == @as(isize, @intCast(@sizeOf(InputEvent)))) {
                    handleButtonEvent(ev, &state);
                } else if (n_i < 0) {
                    const errno: linux.E = @enumFromInt(-n_i);
                    if (errno != .AGAIN and errno != .INTR) input_source.close();
                }
            }
        }

        if (checkHallSensor(&state, status_fd)) return;
        if (checkPowerTimer(&state, status_fd)) return;
        if (state.sleep_pending) runSleepWithOps(&state, real_sleep_ops);
        if (checkBatteryLevel(&state, status_fd)) return;

        if (power.readShutdownFlagContent()) |content| {
            switch (classifyShutdownRequestContent(content)) {
                .rendered => {
                    beginWorkerPowerOff(status_fd);
                    power.consumeShutdownFlag();
                    completeWorkerPowerOff(status_fd, null);
                    return;
                },
                .unrendered => {
                    if (readPidFile() != 0) {
                        state.shutdown_in_progress = true;
                    } else {
                        beginWorkerPowerOff(status_fd);
                        power.consumeShutdownFlag();
                        power.logThreadStates(state.owner_pid);
                        var owner_hold = power.renderCrtShutdown(state.owner_pid);
                        completeWorkerPowerOff(status_fd, &owner_hold);
                        return;
                    }
                },
                .invalid => {
                    power.daemonLogFmt("daemonLoop: ignoring invalid shutdown request {s}", .{content});
                    power.consumeShutdownFlag();
                },
            }
        }

        state.scan_counter += 1;
        if (state.scan_counter >= 5) {
            state.scan_counter = 0;
            checkHeadphone(&state);
        }
    }
}

fn readHallValue() bool {
    if (comptime !device.config.capabilities.lid_sensor) return false;
    const fd_raw = linux.open(device.hall_sensor_sysfs, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return false;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);
    var buf: [4]u8 = undefined;
    const n = linux.read(fd, &buf, buf.len);
    const n_i: isize = @bitCast(n);
    if (n_i <= 0) return false;
    return buf[0] == '0';
}

fn checkHallSensor(state: *DaemonState, status_fd: i32) bool {
    if (state.shutdown_in_progress) return false;
    const closed = readHallValue();
    if (closed == state.lid_closed) return false;

    if (closed) {
        state.lid_closed = true;

        beginWorkerPowerOff(status_fd);
        const emu_pid = readPidFile();
        if (emu_pid != 0) {
            if (device.openDisplay()) |opened| {
                var display = opened;
                display.presentBlack() catch {};
                display.close();
            } else |_| {}
            _ = linux.kill(emu_pid, linux.SIG.TERM);
            power.waitForRunnerExit(emu_pid);
        } else {
            power.logThreadStates(state.owner_pid);
            var owner_hold = power.renderCrtShutdown(state.owner_pid);
            completeWorkerPowerOff(status_fd, &owner_hold);
            return true;
        }
        completeWorkerPowerOff(status_fd, null);
        return true;
    } else {
        state.lid_closed = false;

        {
            // display-owner-exception: one-shot FBIOBLANK on lid open; the daemon avoids a Display open (mmap, page probe) for it
            const bfd2_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
            const bfd2_i: isize = @bitCast(bfd2_raw);
            if (bfd2_i >= 0) {
                const bfd2: i32 = @intCast(bfd2_i);
                var blank_arg: i32 = 0;
                _ = linux.ioctl(bfd2, 0x40044611, @intFromPtr(&blank_arg));
                _ = linux.close(bfd2);
            }
        }

        const sleep_req = linux.timespec{ .sec = 0, .nsec = 100_000_000 };
        _ = linux.nanosleep(&sleep_req, null);
    }
    return false;
}

fn handleButtonEvent(ev: InputEvent, state: *DaemonState) void {
    if (ev.type != EV_KEY) return;

    if (buttons.fromKeycode(ev.code) == .power) {
        const now = vol_brt.currentMonoNs();
        const since_wake_ms = if (state.woke_at_ns == 0) -1 else @divTrunc(now - state.woke_at_ns, 1_000_000);
        if (powerEventGuarded(state, ev.value, now)) {
            power.daemonLogFmt("KEY_POWER {d} dropped {d}ms after wake (event at {d}.{d:0>3}, boottime {d})", .{ ev.value, since_wake_ms, ev.time_sec, @divTrunc(ev.time_usec, 1000), boottimeMs() });
            return;
        }
        if (ev.value == 1) {
            power.daemonLogFmt("KEY_POWER down {d}ms after wake (event at {d}.{d:0>3}, boottime {d})", .{ since_wake_ms, ev.time_sec, @divTrunc(ev.time_usec, 1000), boottimeMs() });

            state.power_down_mono_ns = vol_brt.currentMonoNs();
        } else if (ev.value == 0) {
            if (state.power_down_mono_ns == 0) return;
            const elapsed = vol_brt.currentMonoNs() - state.power_down_mono_ns;

            var up_buf: [48]u8 = undefined;
            const up_msg = std.fmt.bufPrint(&up_buf, "KEY_POWER up after {d}ms", .{@divTrunc(elapsed, 1_000_000)}) catch "KEY_POWER up";
            power.daemonLog(up_msg);

            if (elapsed >= short_press_limit_ns) return;
            state.power_down_mono_ns = 0;
            if (classifyPowerRelease(elapsed, device.config.capabilities.suspend_to_ram, state.shutdown_in_progress, state.sleep_pending) == .sleep) {
                state.sleep_pending = true;
            }
        }
    }
}

/// Supplies the side effects of one sleep, so the sequence is host-testable.
const SleepOps = struct {
    runner_pid: *const fn () linux.pid_t,
    signal_runner: *const fn (linux.pid_t) void,
    clear_ready: *const fn () void,
    wait_ready: *const fn (timeout_ms: u32) bool,
    render_sleep: *const fn (owner: linux.pid_t) power.OwnerHold,
    render_wake: *const fn (*power.OwnerHold) void,
    notify_owner: *const fn (linux.pid_t) bool,
    suspend_mem: *const fn () bool,
    /// Darkens the screen and lights so an aborted suspend attempt, which resumes devices, stays dark.
    quiet: *const fn () void,
    unquiet: *const fn () void,
    now_ns: *const fn () i64,
    log: *const fn ([]const u8) void,
};

// The runner saves state, flushes the card and animates before it acknowledges; large states take seconds.
const runner_ready_timeout_ms: u32 = 10_000;

/// Suspends to RAM, letting a running game save first, and always runs the wake half.
fn runSleepWithOps(state: *DaemonState, ops: SleepOps) void {
    state.sleep_pending = false;
    const runner = ops.runner_pid();
    if (runner != 0) {
        ops.log("sleep: asking runner to prepare");
        ops.clear_ready();
        ops.signal_runner(runner);
        if (!ops.wait_ready(runner_ready_timeout_ms)) ops.log("sleep: runner not ready, suspending anyway");
        ops.quiet();
        if (!ops.suspend_mem()) ops.log("sleep: suspend failed");
        ops.unquiet();
        ops.log("sleep: waking runner");
        ops.signal_runner(runner);
    } else {
        ops.log("sleep: launcher");
        var hold = ops.render_sleep(state.owner_pid);
        ops.quiet();
        if (!ops.suspend_mem()) ops.log("sleep: suspend failed");
        ops.unquiet();
        ops.render_wake(&hold);
        _ = ops.notify_owner(state.owner_pid);
    }
    // Timed from here: the wake press may sit queued behind the wake animation.
    armWakeGuard(state, ops.now_ns());
    ops.log("sleep: awake");
}

fn signalRunnerSleep(pid: linux.pid_t) void {
    // A runner that exited meanwhile returns ESRCH; there is nothing left to wake.
    _ = linux.kill(pid, linux.SIG.HUP);
}

fn clearSleepReady() void {
    _ = linux.unlinkat(linux.AT.FDCWD, device.sleep_ready_tmpfs_path, 0);
}

fn waitSleepReady(timeout_ms: u32) bool {
    const req: linux.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
    var waited: u32 = 0;
    while (waited < timeout_ms) : (waited += 20) {
        if (@as(isize, @bitCast(linux.faccessat(linux.AT.FDCWD, device.sleep_ready_tmpfs_path, linux.F_OK, 0))) >= 0) return true;
        _ = linux.nanosleep(&req, null);
    }
    return false;
}

/// One write of "mem": its result and how long the device was gone (boot time counts suspend).
pub const SuspendAttempt = struct { err: linux.E, away_ms: i64 };

pub const SuspendRetryOps = struct {
    try_once: *const fn () SuspendAttempt,
    wake_pressed: *const fn () bool,
    pause: *const fn () void,
    log_failure: *const fn (attempt: u16, err: linux.E) void,
};

// tg5040 deep sleep retries 2 s apart and a power press in between cancels. Five
// attempts can all hit the PMIC IRQ (seen 4 in a row); refused attempts stay dark now, so retry
// for about a minute before giving up.
const max_suspend_attempts: u16 = 10;
// The kernel can report failure after a real sleep; retrying then re-sleeps the device
// right after the user woke it, so a failure after this long away counts as slept.
const false_failure_away_ms: i64 = 5_000;

fn retrySuspend(ops: SuspendRetryOps) bool {
    var attempt: u16 = 1;
    while (true) : (attempt += 1) {
        const result = ops.try_once();
        if (result.err == .SUCCESS) return true;
        ops.log_failure(attempt, result.err);
        if (result.away_ms > false_failure_away_ms) return true;
        if (attempt >= max_suspend_attempts) return false;
        if (ops.wake_pressed()) return false;
        ops.pause();
        if (ops.wake_pressed()) return false;
    }
}

fn trySuspendOnce() SuspendAttempt {
    const before = boottimeMs();
    const err = writeSuspendState();
    const away = boottimeMs() - before;
    power.daemonLogFmt("sleep: suspend write {s} after {d}ms", .{ @tagName(err), away });
    if (err == .SUCCESS) logWakeupIrq();
    logKernelSuspendLines();
    return .{ .err = err, .away_ms = away };
}

var kmsg_buf: [128 * 1024]u8 = undefined;

/// Copies the kernel's suspend/resume lines from the last suspend entry onward into the log.
fn logKernelSuspendLines() void {
    const syslog_read_all = 3;
    const rc: isize = @bitCast(linux.syscall3(.syslog, syslog_read_all, @intFromPtr(&kmsg_buf), kmsg_buf.len));
    if (rc <= 0) return;
    const text = kmsg_buf[0..@intCast(rc)];
    const start = std.mem.lastIndexOf(u8, text, "PM: suspend entry") orelse
        std.mem.lastIndexOf(u8, text, "PM: Syncing") orelse return;
    var lines = std.mem.tokenizeScalar(u8, text[start..], '\n');
    var logged: u8 = 0;
    while (lines.next()) |line| {
        if (logged >= 60) break;
        if (std.mem.indexOf(u8, line, "PM:") == null and std.mem.indexOf(u8, line, "wake") == null and
            std.mem.indexOf(u8, line, "suspend") == null and std.mem.indexOf(u8, line, "resume") == null and
            std.mem.indexOf(u8, line, "axp") == null and std.mem.indexOf(u8, line, "standby") == null) continue;
        power.daemonLogFmt("kmsg: {s}", .{line});
        logged += 1;
    }
}

fn boottimeMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.BOOTTIME, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

fn logSuspendFailure(attempt: u16, err: linux.E) void {
    power.daemonLogFmt("sleep: suspend attempt {d} failed: {s}", .{ attempt, @tagName(err) });
    // The full stats only for the first failure; a long EBUSY run would flood the log.
    if (attempt == 1) logSuspendStats();
    logWakeupIrq();
}

fn pauseSuspendRetry() void {
    const settle = linux.timespec{ .sec = 2, .nsec = 0 };
    _ = linux.nanosleep(&settle, null);
}

/// Input fd the daemon polls; suspend retries read it to notice a wake press.
var sleep_input_fd: i32 = -1;

/// Drains pending input and reports a power key press (a release or repeat is ignored).
fn powerPressedDuringRetry() bool {
    if (sleep_input_fd < 0) return false;
    var pressed = false;
    while (true) {
        // The fd blocks; read only what poll says is already queued.
        var pfd = [_]linux.pollfd{.{ .fd = sleep_input_fd, .events = linux.POLL.IN, .revents = 0 }};
        const ready: isize = @bitCast(linux.poll(@ptrCast(&pfd), 1, 0));
        if (ready <= 0 or pfd[0].revents & linux.POLL.IN == 0) break;
        var ev: InputEvent = undefined;
        const n: isize = @bitCast(linux.read(sleep_input_fd, @ptrCast(&ev), @sizeOf(InputEvent)));
        if (n != @as(isize, @intCast(@sizeOf(InputEvent)))) break;
        if (ev.type == EV_KEY and buttons.fromKeycode(ev.code) == .power and ev.value == 1) pressed = true;
    }
    if (pressed) power.daemonLog("sleep: power pressed during suspend retries, staying awake");
    return pressed;
}

/// Names the IRQ that aborted the suspend, when the kernel records it.
fn logWakeupIrq() void {
    var buf: [32]u8 = undefined;
    const fd_raw = linux.open("/sys/power/pm_wakeup_irq", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd_raw) != .SUCCESS) return;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0) return;
    power.daemonLogFmt("sleep: wakeup irq {s}", .{std.mem.trim(u8, buf[0..n], " \n")});
}

const real_retry_ops = SuspendRetryOps{
    .try_once = trySuspendOnce,
    .wake_pressed = powerPressedDuringRetry,
    .pause = pauseSuspendRetry,
    .log_failure = logSuspendFailure,
};

fn suspendToRam() bool {
    if (device.suspend_state_path.len == 0) return false;
    _ = linux.syscall0(.sync);
    return retrySuspend(real_retry_ops);
}

fn writeSuspendState() linux.E {
    const fd_raw = linux.open(device.suspend_state_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd_raw) != .SUCCESS) return linux.errno(fd_raw);
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    // The write returns only after the device has resumed.
    const n = linux.write(fd, "mem", 3);
    if (linux.errno(n) != .SUCCESS) return linux.errno(n);
    return if (n == 3) .SUCCESS else .IO;
}

/// Copies the kernel's record of the failed step and device into the log.
fn logSuspendStats() void {
    var buf: [1024]u8 = undefined;
    const fd_raw = linux.open("/sys/kernel/debug/suspend_stats", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd_raw) != .SUCCESS) return;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    const n = linux.read(fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS) return;
    var lines = std.mem.tokenizeScalar(u8, buf[0..n], '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0 or std.mem.endsWith(u8, trimmed, ": 0") or std.mem.endsWith(u8, trimmed, ":")) continue;
        power.daemonLogFmt("sleep: stats {s}", .{trimmed});
    }
}

// TrimUI Brick display engine: backlight off/on through /dev/disp before suspend.
// FBIOBLANK is not used: unblanking restores only fb0, dropping the runner's display-engine game layer.
const disp_path = "/dev/disp";
const DISP_LCD_SET_BRIGHTNESS: u32 = 0x102;
const DISP_LCD_GET_BRIGHTNESS: u32 = 0x103;
var backlight_saved: ?usize = null;
// TrimUI Brick RGB light brightness; absent elsewhere, so writes just fail.
const led_scale_path = "/sys/class/led_anim/max_scale";
var led_scale_saved: [16]u8 = undefined;
var led_scale_saved_len: usize = 0;

fn dispCall(cmd: u32, value: usize) ?usize {
    const fd_raw = linux.open(disp_path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    if (linux.errno(fd_raw) != .SUCCESS) return null;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    var args = [4]usize{ 0, value, 0, 0 };
    const rc = linux.ioctl(fd, cmd, @intFromPtr(&args));
    if (linux.errno(rc) != .SUCCESS) return null;
    return rc;
}

fn backlightOff() void {
    // A level of 0 can't be restored to a lit screen, so leave such a backlight alone.
    backlight_saved = dispCall(DISP_LCD_GET_BRIGHTNESS, 0);
    if (backlight_saved == 0) backlight_saved = null;
    if (backlight_saved != null) _ = dispCall(DISP_LCD_SET_BRIGHTNESS, 0);
}

fn backlightRestore() void {
    const level = backlight_saved orelse return;
    backlight_saved = null;
    _ = dispCall(DISP_LCD_SET_BRIGHTNESS, level);
}

fn writeLedScale(value: []const u8) void {
    const fd_raw = linux.open(led_scale_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd_raw) != .SUCCESS) return;
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    _ = linux.write(fd, value.ptr, value.len);
}

fn quietForSuspend() void {
    led_scale_saved_len = 0;
    const fd_raw = linux.open(led_scale_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd_raw) == .SUCCESS) {
        const fd: i32 = @intCast(fd_raw);
        const n = linux.read(fd, &led_scale_saved, led_scale_saved.len);
        if (linux.errno(n) == .SUCCESS) led_scale_saved_len = std.mem.trimEnd(u8, led_scale_saved[0..n], " \n").len;
        _ = linux.close(fd);
    }
    writeLedScale("0");
    backlightOff();
}

fn unquietAfterSuspend() void {
    backlightRestore();
    if (led_scale_saved_len > 0) writeLedScale(led_scale_saved[0..led_scale_saved_len]);
}

const real_sleep_ops = SleepOps{
    .runner_pid = readPidFile,
    .signal_runner = signalRunnerSleep,
    .clear_ready = clearSleepReady,
    .wait_ready = waitSleepReady,
    .render_sleep = power.renderCrtShutdown,
    .render_wake = power.renderCrtWake,
    .notify_owner = signalOwner,
    .suspend_mem = suspendToRam,
    .quiet = quietForSuspend,
    .unquiet = unquietAfterSuspend,
    .now_ns = vol_brt.currentMonoNs,
    .log = power.daemonLog,
};

fn checkPowerTimer(state: *DaemonState, status_fd: i32) bool {
    if (state.shutdown_in_progress) return false;
    if (state.power_down_mono_ns == 0) return false;
    if (vol_brt.currentMonoNs() - state.power_down_mono_ns < 2_000_000_000) return false;

    beginWorkerPowerOff(status_fd);
    state.power_down_mono_ns = 0;
    power.daemonLog("checkPowerTimer: 2s elapsed");

    const emu_pid = readPidFile();
    if (emu_pid != 0) {
        power.logThreadStates(emu_pid);
        power.daemonLog("checkPowerTimer: signalling emulator for shutdown");
        _ = linux.kill(emu_pid, linux.SIG.TERM);

        power.waitForRunnerExit(emu_pid);
    } else {
        power.logThreadStates(state.owner_pid);
        var owner_hold = power.renderCrtShutdown(state.owner_pid);
        completeWorkerPowerOff(status_fd, &owner_hold);
        return true;
    }
    completeWorkerPowerOff(status_fd, null);
    return true;
}

fn writeTmpfsAudioMute(muted: bool) bool {
    const content: []const u8 = if (muted) "1\n" else "0\n";
    const path: [*:0]const u8 = device.internal_audio_mute_tmpfs_path;
    const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return false;
    const fd: i32 = @intCast(fd_i);
    const n_raw = linux.write(fd, content.ptr, content.len);
    const n_i: isize = @bitCast(n_raw);
    const close_raw = linux.close(fd);
    const close_i: isize = @bitCast(close_raw);
    return n_i == @as(isize, @intCast(content.len)) and close_i >= 0;
}

fn signalOwner(owner_pid: linux.pid_t) bool {
    const result: isize = @bitCast(linux.kill(owner_pid, linux.SIG.USR1));
    return result >= 0;
}

const MutePublicationOps = struct {
    write: *const fn (bool) bool,
    signal: *const fn (linux.pid_t) bool,
};

fn publishPendingMute(state: *DaemonState, ops: MutePublicationOps) bool {
    const muted = state.pending_mute orelse return true;
    if (!ops.write(muted)) return false;

    state.pending_mute = null;
    if (!ops.signal(state.owner_pid)) {
        power.daemonLog("headphone: published headphone state but SIGUSR1 failed");
    }
    return true;
}

/// Stores battery percentage and charging state.
pub const AxpReading = struct { pct: u8, charging: bool };

/// Reads diagnostics, or null on failure.
pub fn readAxpTest() ?AxpReading {
    var buf: [128]u8 = undefined;
    const n = power.runCaptureOutput(&.{device.axp_test_path}, &buf);
    if (n == 0) return null;
    return parseAxpReading(buf[0..n]);
}

fn parseAxpReading(s: []const u8) ?AxpReading {
    const Fields = struct { battery: i64, charging: i64 };
    const parsed = std.json.parseFromSlice(Fields, std.heap.page_allocator, s, .{ .ignore_unknown_fields = true }) catch return null;
    defer parsed.deinit();
    const value = parsed.value;
    if (value.battery < 0 or value.battery > 100) return null;
    if (value.charging < 0 or value.charging > 3) return null;
    return .{ .pct = @intCast(value.battery), .charging = value.charging == 3 };
}

fn writeTmpfsBattery(pct: u8) void {
    var buf: [8]u8 = undefined;
    const content = std.fmt.bufPrint(&buf, "{d}\n", .{pct}) catch return;
    const path: [*:0]const u8 = device.battery_tmpfs_path;
    const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return;
    const fd: i32 = @intCast(fd_i);
    _ = linux.write(fd, content.ptr, content.len);
    _ = linux.close(fd);
}

fn writeTmpfsCharging(charging: bool) void {
    const content: []const u8 = if (charging) "1\n" else "0\n";
    const path: [*:0]const u8 = device.charging_tmpfs_path;
    const fd_raw = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return;
    const fd: i32 = @intCast(fd_i);
    _ = linux.write(fd, content.ptr, content.len);
    _ = linux.close(fd);
}

/// Reads the battery from the device's power-supply files when it has them, else from `axp_test`.
fn readBattery() ?AxpReading {
    if (comptime device.battery_capacity_path.len != 0) return readPowerSupply();
    return readAxpTest();
}

fn readPowerSupply() ?AxpReading {
    var capacity: [16]u8 = undefined;
    var status: [32]u8 = undefined;
    const capacity_len = readSmallFile(device.battery_capacity_path, &capacity) orelse return null;
    const status_len = readSmallFile(device.battery_status_path, &status) orelse return null;
    return parsePowerSupply(capacity[0..capacity_len], status[0..status_len]);
}

fn readSmallFile(path: [*:0]const u8, buf: []u8) ?usize {
    const rc: isize = @bitCast(linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (rc < 0) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n: isize = @bitCast(linux.read(fd, buf.ptr, buf.len));
    if (n < 0) return null;
    return @intCast(n);
}

/// Parses power-supply `capacity` and `status` contents, or returns null.
fn parsePowerSupply(capacity: []const u8, status: []const u8) ?AxpReading {
    const pct = std.fmt.parseInt(u8, std.mem.trim(u8, capacity, " \t\r\n"), 10) catch return null;
    if (pct > 100) return null;
    return .{ .pct = pct, .charging = std.mem.eql(u8, std.mem.trim(u8, status, " \t\r\n"), "Charging") };
}

fn checkBatteryLevel(state: *DaemonState, status_fd: i32) bool {
    if (state.shutdown_in_progress) return false;
    if (!state.battery_monitor.pollDue(vol_brt.currentMonoNs())) return false;
    const sample = readBattery();
    const confirmed = state.battery_monitor.observe(sample);
    const reading = sample orelse return false;
    const pct = reading.pct;

    writeTmpfsBattery(pct);
    writeTmpfsCharging(reading.charging);

    if (state.critical_battery_triggered) return false;
    if (!confirmed) return false;

    beginWorkerPowerOff(status_fd);
    state.critical_battery_triggered = true;
    power.daemonLogFmt("checkBatteryLevel: critical battery pct={d} charging={} samples={d} - powering off", .{ pct, reading.charging, state.battery_monitor.low_samples });

    const emu_pid = readPidFile();
    if (emu_pid != 0) {
        _ = linux.kill(emu_pid, linux.SIG.TERM);
        power.waitForRunnerExit(emu_pid);
    } else {
        power.logThreadStates(state.owner_pid);
        var owner_hold = power.renderCrtShutdown(state.owner_pid);
        completeWorkerPowerOff(status_fd, &owner_hold);
        return true;
    }
    completeWorkerPowerOff(status_fd, null);
    return true;
}

fn beginWorkerPowerOff(status_fd: i32) void {
    _ = writeWorkerByte(status_fd, encodeWorkerEvent(.poweroff_started));
}

fn releaseOwnerHold(owner_hold: *power.OwnerHold) void {
    owner_hold.release();
}

fn publishWorkerPowerOffComplete(status_fd: i32) void {
    _ = writeWorkerByte(status_fd, encodeWorkerEvent(.poweroff_complete));
}

fn completeWorkerPowerOffWithOps(status_fd: i32, owner_hold: ?*power.OwnerHold, ops: PoweroffOps) void {
    ops.power_off();
    if (owner_hold) |hold| ops.release_owner(hold);
    ops.publish_complete(status_fd);
}

fn completeWorkerPowerOff(status_fd: i32, owner_hold: ?*power.OwnerHold) void {
    completeWorkerPowerOffWithOps(status_fd, owner_hold, .{
        .power_off = power.powerOff,
        .release_owner = releaseOwnerHold,
        .publish_complete = publishWorkerPowerOffComplete,
    });
}

/// Reports whether headphones are in, or null when the jack is unreadable. A device without jack
/// detection always reports them out: the runner routes audio only once a state is published.
fn readHeadphone() ?bool {
    if (comptime !device.config.capabilities.headphone_jack) return false;
    return device.readHeadphonePlugged();
}

fn checkHeadphone(state: *DaemonState) void {
    const plugged = readHeadphone() orelse return;
    updateHeadphone(state, plugged, .{ .write = writeTmpfsAudioMute, .signal = signalOwner });
}

/// Publishes the headphone state when it is new or an earlier publication failed.
fn updateHeadphone(state: *DaemonState, plugged: bool, ops: MutePublicationOps) void {
    const val: i8 = if (plugged) 0 else 1;

    const prev = state.headphone_prev;
    if (prev < 0 or prev != val) {
        if (prev >= 0) {
            power.daemonLogFmt("headphone: {s}", .{if (plugged) "detected" else "removed"});
        }
        state.pending_mute = plugged;
    }
    state.headphone_prev = val;
    _ = publishPendingMute(state, ops);
}

fn readPidFile() linux.pid_t {
    var buf: [32]u8 = undefined;
    const path: [*:0]const u8 = device.emulator_pid_file;
    const fd_raw = linux.open(path, .{ .ACCMODE = .RDONLY }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return 0;
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    const n = linux.read(fd, &buf, buf.len);
    const n_i: isize = @bitCast(n);
    if (n_i <= 0) return 0;
    const trimmed = std.mem.trim(u8, buf[0..@intCast(n_i)], " \t\r\n");
    const pid = std.fmt.parseInt(linux.pid_t, trimmed, 10) catch return 0;
    if (pid <= 0) return 0;

    const kill_ret = linux.kill(pid, @enumFromInt(0));
    const kill_i: isize = @bitCast(kill_ret);
    if (kill_i < 0) {
        const err: linux.E = @enumFromInt(-kill_i);
        if (err == linux.E.SRCH) return 0;
    }
    return pid;
}

fn initBattery() void {
    const reading = readBattery() orelse {
        power.daemonLog("batt-diag: battery unavailable");
        return;
    };
    writeTmpfsBattery(reading.pct);
    writeTmpfsCharging(reading.charging);
    power.daemonLogFmt("batt-diag: pct={d} charging={}", .{ reading.pct, reading.charging });
}

/// Re-exports the platform power-off operation.
pub const powerOff = power.powerOff;

/// Re-exports the launcher's own power-off animation.
pub const playOwnerShutdown = power.playOwnerShutdown;

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const InputSource = ModuleTestOwner.InputSource;
    /// Provides the original declaration for regression tests.
    pub const BatteryMonitor = ModuleTestOwner.BatteryMonitor;
    /// Provides the original declaration for regression tests.
    pub const DaemonState = ModuleTestOwner.DaemonState;
    /// Provides the original declaration for regression tests.
    pub const classifyPowerRelease = ModuleTestOwner.classifyPowerRelease;
    /// Provides the original declaration for regression tests.
    pub const powerEventGuarded = ModuleTestOwner.powerEventGuarded;
    /// Provides the original declaration for regression tests.
    pub const armWakeGuard = ModuleTestOwner.armWakeGuard;
    /// Provides the original declaration for regression tests.
    pub const SleepOps = ModuleTestOwner.SleepOps;
    /// Provides the original declaration for regression tests.
    pub const runSleepWithOps = ModuleTestOwner.runSleepWithOps;
    /// Provides the original declaration for regression tests.
    pub const SuspendRetryOps = ModuleTestOwner.SuspendRetryOps;
    /// Provides the original declaration for regression tests.
    pub const retrySuspend = ModuleTestOwner.retrySuspend;
    /// Provides the original declaration for regression tests.
    pub const SuspendAttempt = ModuleTestOwner.SuspendAttempt;
    /// Provides the original declaration for regression tests.
    pub const readHeadphone = ModuleTestOwner.readHeadphone;
    /// Provides the original declaration for regression tests.
    pub const updateHeadphone = ModuleTestOwner.updateHeadphone;
    /// Provides the original declaration for regression tests.
    pub const readHallValue = ModuleTestOwner.readHallValue;
    /// Provides the original declaration for regression tests.
    pub const PoweroffSequence = ModuleTestOwner.PoweroffSequence;
    /// Provides the original declaration for regression tests.
    pub const WaitResult = ModuleTestOwner.WaitResult;
    /// Provides the original declaration for regression tests.
    pub const advancePoweroffSequence = ModuleTestOwner.advancePoweroffSequence;
    /// Provides the original declaration for regression tests.
    pub const builtin = ModuleTestOwner.builtin;
    /// Provides the original declaration for regression tests.
    pub const classifyLockFailure = ModuleTestOwner.classifyLockFailure;
    /// Provides the original declaration for regression tests.
    pub const classifyPoweroffPoll = ModuleTestOwner.classifyPoweroffPoll;
    /// Provides the original declaration for regression tests.
    pub const classifyPoweroffPollWait = ModuleTestOwner.classifyPoweroffPollWait;
    /// Provides the original declaration for regression tests.
    pub const classifyPoweroffResult = ModuleTestOwner.classifyPoweroffResult;
    /// Provides the original declaration for regression tests.
    pub const classifyShutdownRequestContent = ModuleTestOwner.classifyShutdownRequestContent;
    /// Provides the original declaration for regression tests.
    pub const classifyShutdownWrite = ModuleTestOwner.classifyShutdownWrite;
    /// Provides the original declaration for regression tests.
    pub const classifyTransientCleanup = ModuleTestOwner.classifyTransientCleanup;
    /// Provides the original declaration for regression tests.
    pub const classifyWaitResult = ModuleTestOwner.classifyWaitResult;
    /// Provides the original declaration for regression tests.
    pub const classifyWaitStatus = ModuleTestOwner.classifyWaitStatus;
    /// Provides the original declaration for regression tests.
    pub const classifyWorkerWrite = ModuleTestOwner.classifyWorkerWrite;
    /// Provides the original declaration for regression tests.
    pub const clearTransientWorkerState = ModuleTestOwner.clearTransientWorkerState;
    /// Provides the original declaration for regression tests.
    pub const commandStopStatus = ModuleTestOwner.commandStopStatus;
    /// Provides the original declaration for regression tests.
    pub const completeWorkerPowerOffWithOps = ModuleTestOwner.completeWorkerPowerOffWithOps;
    /// Provides the original declaration for regression tests.
    pub const decodeWorkerEvent = ModuleTestOwner.decodeWorkerEvent;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const encodeWorkerEvent = ModuleTestOwner.encodeWorkerEvent;
    /// Provides the original declaration for regression tests.
    pub const isAtomicShutdownPublicationPath = ModuleTestOwner.isAtomicShutdownPublicationPath;
    /// Provides the original declaration for regression tests.
    pub const lifecycle = ModuleTestOwner.lifecycle;
    /// Provides the original declaration for regression tests.
    pub const linux = ModuleTestOwner.linux;
    /// Provides the original declaration for regression tests.
    pub const parseAxpReading = ModuleTestOwner.parseAxpReading;
    /// Provides the original declaration for regression tests.
    pub const parsePowerSupply = ModuleTestOwner.parsePowerSupply;
    /// Provides the original declaration for regression tests.
    pub const power = ModuleTestOwner.power;
    /// Provides the original declaration for regression tests.
    pub const publishPendingMute = ModuleTestOwner.publishPendingMute;
    /// Provides the original declaration for regression tests.
    pub const shutdownRequestContent = ModuleTestOwner.shutdownRequestContent;
    /// Provides the original battery monitor operation for regression tests.
    pub const observeBattery = ModuleTestOwner.BatteryMonitor.observe;
    /// Provides the original battery monitor operation for regression tests.
    pub const pollBatteryDue = ModuleTestOwner.BatteryMonitor.pollDue;
} else struct {};
