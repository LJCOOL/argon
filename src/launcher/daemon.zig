//! Runs background power, lid, headphone monitoring.

const std = @import("std");
const linux = std.os.linux;
const builtin = @import("builtin");
const device = @import("device");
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
    if (status == .signaled) return .signaled;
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

fn shouldEscalateWait(result: WaitResult) bool {
    return result == .failed;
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

    gpio45_prev: i8 = -1,
    pending_mute: ?bool = null,
    scan_counter: u8 = 0,

    shutdown_in_progress: bool = false,
};

fn runDaemon(owner_pid: linux.pid_t, command_fd: i32, status_fd: i32) noreturn {
    power.daemonLog("daemon started");

    const event0_raw = linux.open(device.config.input_device, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const event0_i: isize = @bitCast(event0_raw);
    const event0_fd: i32 = if (event0_i >= 0) @intCast(event0_i) else -1;

    daemonLoop(owner_pid, event0_fd, command_fd, status_fd);
    if (event0_fd >= 0) _ = linux.close(event0_fd);
    _ = linux.close(command_fd);
    _ = linux.close(status_fd);
    linux.exit(0);
}

fn daemonLoop(owner_pid: linux.pid_t, event0_fd: i32, command_fd: i32, status_fd: i32) void {
    var state = DaemonState{ .owner_pid = owner_pid };

    state.lid_closed = readHallValue();

    initBattery();

    checkGpio45(&state);
    power.daemonLog("gpio45: jack detect initialized");

    _ = writeWorkerByte(status_fd, encodeWorkerEvent(.ready));

    while (true) {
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
                }
            }
        }

        if (checkHallSensor(&state, status_fd)) return;
        if (checkPowerTimer(&state, status_fd)) return;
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
            checkGpio45(&state);
        }
    }
}

fn readHallValue() bool {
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
            const bfd_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
            const bfd_i: isize = @bitCast(bfd_raw);
            if (bfd_i >= 0) {
                const bfd: i32 = @intCast(bfd_i);
                _ = linux.write(bfd, &power.fb_zero_buf, power.fb_size);
                _ = linux.close(bfd);
            }
            _ = linux.kill(emu_pid, linux.SIG.TERM);
            power.waitForRunnerExit(emu_pid);
        } else {
            var owner_hold = power.renderCrtShutdown(state.owner_pid);
            completeWorkerPowerOff(status_fd, &owner_hold);
            return true;
        }
        completeWorkerPowerOff(status_fd, null);
        return true;
    } else {
        state.lid_closed = false;

        {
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

    if (ev.code == device.config.KEY_POWER) {
        if (ev.value == 1) {
            power.daemonLog("KEY_POWER down");

            state.power_down_mono_ns = vol_brt.currentMonoNs();
        } else if (ev.value == 0) {
            if (state.power_down_mono_ns == 0) return;
            const elapsed = vol_brt.currentMonoNs() - state.power_down_mono_ns;

            var up_buf: [48]u8 = undefined;
            const up_msg = std.fmt.bufPrint(&up_buf, "KEY_POWER up after {d}ms", .{@divTrunc(elapsed, 1_000_000)}) catch "KEY_POWER up";
            power.daemonLog(up_msg);

            if (elapsed >= 2_000_000_000) return;
            state.power_down_mono_ns = 0;
        }
    }
}

fn checkPowerTimer(state: *DaemonState, status_fd: i32) bool {
    if (state.shutdown_in_progress) return false;
    if (state.power_down_mono_ns == 0) return false;
    if (vol_brt.currentMonoNs() - state.power_down_mono_ns < 2_000_000_000) return false;

    beginWorkerPowerOff(status_fd);
    state.power_down_mono_ns = 0;
    power.daemonLog("checkPowerTimer: 2s elapsed");

    const emu_pid = readPidFile();
    if (emu_pid != 0) {
        power.daemonLog("checkPowerTimer: signalling emulator for shutdown");
        _ = linux.kill(emu_pid, linux.SIG.TERM);

        power.waitForRunnerExit(emu_pid);
    } else {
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
        power.daemonLog("gpio45: published headphone state but SIGUSR1 failed");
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

fn checkBatteryLevel(state: *DaemonState, status_fd: i32) bool {
    if (state.shutdown_in_progress) return false;
    if (!state.battery_monitor.pollDue(vol_brt.currentMonoNs())) return false;
    const sample = readAxpTest();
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

fn checkGpio45(state: *DaemonState) void {
    const val_path: [*:0]const u8 = "/sys/class/gpio/gpio45/value";
    const fd_raw = linux.open(val_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        const exp_raw = linux.open("/sys/class/gpio/export", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        const exp_i: isize = @bitCast(exp_raw);
        if (exp_i >= 0) {
            const exp_fd: i32 = @intCast(exp_i);
            _ = linux.write(exp_fd, "45", 2);
            _ = linux.close(exp_fd);
        }
        return;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    var buf: [4]u8 = undefined;
    const n_raw = linux.read(fd, &buf, buf.len);
    const n_i: isize = @bitCast(n_raw);
    if (n_i <= 0) return;
    const val: i8 = if (buf[0] == '0') 0 else 1;

    const prev = state.gpio45_prev;
    if (prev < 0 or prev != val) {
        const plugged = (val == 0);
        if (prev >= 0) {
            power.daemonLogFmt("gpio45: headphone {s}", .{if (plugged) "detected" else "removed"});
        }
        state.pending_mute = plugged;
    }
    state.gpio45_prev = val;
    _ = publishPendingMute(state, .{ .write = writeTmpfsAudioMute, .signal = signalOwner });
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
    const reading = readAxpTest() orelse {
        power.daemonLog("batt-diag: axp_test unavailable");
        return;
    };
    writeTmpfsBattery(reading.pct);
    writeTmpfsCharging(reading.charging);
    power.daemonLogFmt("batt-diag: pct={d} charging={}", .{ reading.pct, reading.charging });
}

/// Re-exports the platform power-off operation.
pub const powerOff = power.powerOff;

var completion_trace: struct {
    bytes: [3]u8 = undefined,
    len: usize = 0,
} = .{};

fn tracePowerOff() void {
    completion_trace.bytes[completion_trace.len] = 'P';
    completion_trace.len += 1;
}

fn traceReleaseOwner(owner_hold: *power.OwnerHold) void {
    completion_trace.bytes[completion_trace.len] = 'R';
    completion_trace.len += 1;
    owner_hold.active = false;
}

fn tracePublishComplete(status_fd: i32) void {
    _ = status_fd;
    completion_trace.bytes[completion_trace.len] = 'C';
    completion_trace.len += 1;
}

test "launcher owner releases after poweroff and before completion" {
    completion_trace = .{};
    var hold = power.OwnerHold{ .pid = 123, .active = true };

    completeWorkerPowerOffWithOps(-1, &hold, .{
        .power_off = tracePowerOff,
        .release_owner = traceReleaseOwner,
        .publish_complete = tracePublishComplete,
    });

    try std.testing.expectEqualStrings("PRC", completion_trace.bytes[0..completion_trace.len]);
    try std.testing.expect(!hold.active);
}

test "rendered shutdown completes without an owner hold" {
    completion_trace = .{};
    completeWorkerPowerOffWithOps(-1, null, .{
        .power_off = tracePowerOff,
        .release_owner = traceReleaseOwner,
        .publish_complete = tracePublishComplete,
    });

    try std.testing.expectEqualStrings("PC", completion_trace.bytes[0..completion_trace.len]);
}

test "worker protocol bytes round trip through lifecycle policy" {
    const events = [_]lifecycle.WorkerEvent{ .ready, .poweroff_started, .poweroff_complete, .stop };
    for (events) |event| {
        try std.testing.expectEqual(event, decodeWorkerEvent(encodeWorkerEvent(event)).?);
    }
}

test "unknown worker protocol bytes are rejected" {
    try std.testing.expectEqual(@as(?lifecycle.WorkerEvent, null), decodeWorkerEvent(0xff));
}

test "worker wait status classification uses lifecycle policy" {
    try std.testing.expectEqual(.exited, classifyWaitStatus(0));
    try std.testing.expectEqual(.exited, classifyWaitStatus(7 << 8));
    try std.testing.expectEqual(.signaled, classifyWaitStatus(15));
}

test "duplicate lock failure maps to already-running lifecycle policy" {
    try std.testing.expectEqual(.already_running, classifyLockFailure(.AGAIN));
    try std.testing.expectEqual(.already_running, classifyLockFailure(.ACCES));
}

test "waitpid result distinguishes pending, reaped, and failed" {
    try std.testing.expectEqual(.pending, classifyWaitResult(0, 42));
    try std.testing.expectEqual(.reaped, classifyWaitResult(42, 42));
    try std.testing.expectEqual(.failed, classifyWaitResult(@bitCast(@as(isize, -@as(isize, @intFromEnum(linux.E.CHILD)))), 42));
}

test "closed worker command writes are recoverable" {
    const epipe = @as(usize, @bitCast(-@as(isize, @intFromEnum(linux.E.PIPE))));
    try std.testing.expectEqual(.closed, classifyWorkerWrite(epipe));
}

test "stop status covers cooperative command and command hangup" {
    try std.testing.expectEqual(.stop, commandStopStatus(0, null).?);
    try std.testing.expectEqual(.stop, commandStopStatus(1, .stop).?);
    try std.testing.expectEqual(@as(?lifecycle.WorkerEvent, null), commandStopStatus(1, .ready));
}

test "failed poweroff wait requests escalation before cleanup" {
    try std.testing.expect(shouldEscalateWait(.failed));
    try std.testing.expect(!shouldEscalateWait(.pending));
}

test "worker poweroff request uses the unrendered shutdown flag" {
    try std.testing.expectEqualSlices(u8, "0\n", shutdownRequestContent());
}

test "poweroff request reports unsupported platforms explicitly" {
    if (comptime builtin.os.tag != .linux) {
        try std.testing.expectError(error.UnsupportedPlatform, requestPowerOff());
    }
}

test "poweroff request write classifies progress, interruption, and failure" {
    const interrupted = @as(usize, @bitCast(-@as(isize, @intFromEnum(linux.E.INTR))));
    const failed = @as(usize, @bitCast(-@as(isize, @intFromEnum(linux.E.PIPE))));
    try std.testing.expectEqual(.progress, classifyShutdownWrite(@as(usize, @bitCast(@as(isize, 2)))));
    try std.testing.expectEqual(.retry, classifyShutdownWrite(interrupted));
    try std.testing.expectEqual(.failed, classifyShutdownWrite(failed));
    try std.testing.expectEqual(.failed, classifyShutdownWrite(0));
}

test "poweroff status sequence requires start before completion" {
    var sequence: PoweroffSequence = .waiting_started;
    try std.testing.expect(!advancePoweroffSequence(&sequence, .poweroff_complete));
    try std.testing.expect(advancePoweroffSequence(&sequence, .poweroff_started));
    try std.testing.expect(!advancePoweroffSequence(&sequence, .poweroff_started));
    try std.testing.expect(advancePoweroffSequence(&sequence, .poweroff_complete));
    try std.testing.expectEqual(.complete, sequence);
}

test "poweroff wait classification requires normal exit and complete status" {
    try std.testing.expectEqual(.complete, classifyPoweroffResult(.exited, .complete));
    try std.testing.expectEqual(.incomplete, classifyPoweroffResult(.exited, .waiting_complete));
    try std.testing.expectEqual(.signaled, classifyPoweroffResult(.signaled, .complete));
}

test "startup state cleanup is safe for host tests" {
    if (comptime builtin.os.tag != .linux) try clearTransientWorkerState();
}

test "shutdown request classification accepts only exact values" {
    try std.testing.expectEqual(.rendered, classifyShutdownRequestContent(" 1\n"));
    try std.testing.expectEqual(.unrendered, classifyShutdownRequestContent("0"));
    try std.testing.expectEqual(.invalid, classifyShutdownRequestContent("0x"));
    try std.testing.expectEqual(.invalid, classifyShutdownRequestContent(""));
}

test "startup cleanup permits ENOENT but rejects other unlink errors" {
    const missing = @as(usize, @bitCast(-@as(isize, @intFromEnum(linux.E.NOENT))));
    const failed = @as(usize, @bitCast(-@as(isize, @intFromEnum(linux.E.IO))));
    try std.testing.expectEqual(.cleared, classifyTransientCleanup(0));
    try std.testing.expectEqual(.absent, classifyTransientCleanup(missing));
    try std.testing.expectEqual(.failed, classifyTransientCleanup(failed));
}

test "power worker polling latches the poweroff start state" {
    try std.testing.expectEqual(.running, classifyPoweroffPoll(.waiting_started));
    try std.testing.expectEqual(.poweroff_started, classifyPoweroffPoll(.waiting_complete));
    try std.testing.expectEqual(.poweroff_started, classifyPoweroffPoll(.complete));
}

test "poll wait failure is returned without owner-side escalation" {
    try std.testing.expectEqual(error.PoweroffWaitFailed, classifyPoweroffPollWait(.failed).?);
    try std.testing.expectEqual(@as(?PoweroffWaitError, null), classifyPoweroffPollWait(.pending));
}

test "shutdown publication requires a separate staging path" {
    try std.testing.expect(isAtomicShutdownPublicationPath(
        device.shutdown_requested_tmpfs_path,
        device.shutdown_requested_staging_tmpfs_path,
    ));
    try std.testing.expect(!std.mem.eql(u8, device.shutdown_requested_tmpfs_path, device.shutdown_requested_staging_tmpfs_path));
    try std.testing.expect(!std.mem.eql(u8, device.shutdown_requested_tmpfs_path, device.shutdown_request_lock_path));
    try std.testing.expect(!std.mem.eql(u8, device.shutdown_requested_staging_tmpfs_path, device.shutdown_request_lock_path));
}

test "power worker exposes the nonblocking polling API" {
    var worker = PowerWorker{ .lock_fd = -1, .command_fd = -1, .status_fd = -1, .pid = -1 };
    if (false) _ = worker.pollPoweroff();
}

var mute_publication_trace: [8]u8 = undefined;
var mute_publication_trace_len: usize = 0;
var mute_publication_write_calls: u32 = 0;
var mute_publication_signal_calls: u32 = 0;
var mute_publication_write_ok: bool = true;
var mute_publication_signal_ok: bool = true;

fn traceMutePublicationWrite(_: bool) bool {
    mute_publication_write_calls += 1;
    mute_publication_trace[mute_publication_trace_len] = 'W';
    mute_publication_trace_len += 1;
    return mute_publication_write_ok;
}

fn traceMutePublicationSignal(_: linux.pid_t) bool {
    mute_publication_signal_calls += 1;
    mute_publication_trace[mute_publication_trace_len] = 'S';
    mute_publication_trace_len += 1;
    return mute_publication_signal_ok;
}

fn resetMutePublicationTrace() void {
    mute_publication_trace_len = 0;
    mute_publication_write_calls = 0;
    mute_publication_signal_calls = 0;
    mute_publication_write_ok = true;
    mute_publication_signal_ok = true;
}

test "mute publication writes before signalling the owner" {
    resetMutePublicationTrace();
    var state = DaemonState{ .owner_pid = 123, .pending_mute = true };
    try std.testing.expect(publishPendingMute(&state, .{ .write = traceMutePublicationWrite, .signal = traceMutePublicationSignal }));
    try std.testing.expectEqualStrings("WS", mute_publication_trace[0..mute_publication_trace_len]);
    try std.testing.expectEqual(@as(?bool, null), state.pending_mute);
}

test "mute publication retains a failed write and suppresses signalling" {
    resetMutePublicationTrace();
    mute_publication_write_ok = false;
    var state = DaemonState{ .owner_pid = 123, .pending_mute = true };
    try std.testing.expect(!publishPendingMute(&state, .{ .write = traceMutePublicationWrite, .signal = traceMutePublicationSignal }));
    try std.testing.expectEqual(@as(?bool, true), state.pending_mute);
    try std.testing.expectEqual(@as(u32, 0), mute_publication_signal_calls);
}

test "mute publication retries retained state on the next scan" {
    resetMutePublicationTrace();
    var state = DaemonState{ .owner_pid = 123, .pending_mute = false };
    mute_publication_write_ok = false;
    try std.testing.expect(!publishPendingMute(&state, .{ .write = traceMutePublicationWrite, .signal = traceMutePublicationSignal }));
    mute_publication_write_ok = true;
    try std.testing.expect(publishPendingMute(&state, .{ .write = traceMutePublicationWrite, .signal = traceMutePublicationSignal }));
    try std.testing.expectEqual(@as(u32, 2), mute_publication_write_calls);
    try std.testing.expectEqual(@as(u32, 1), mute_publication_signal_calls);
    try std.testing.expectEqual(@as(?bool, null), state.pending_mute);
}

test "mute publication keeps published state when signalling fails" {
    resetMutePublicationTrace();
    mute_publication_signal_ok = false;
    var state = DaemonState{ .owner_pid = 123, .pending_mute = true };
    try std.testing.expect(publishPendingMute(&state, .{ .write = traceMutePublicationWrite, .signal = traceMutePublicationSignal }));
    try std.testing.expectEqual(@as(?bool, null), state.pending_mute);
    try std.testing.expectEqual(@as(u32, 1), mute_publication_write_calls);
    try std.testing.expectEqual(@as(u32, 1), mute_publication_signal_calls);
}

test "isolated low battery reading does not request shutdown" {
    var monitor = BatteryMonitor{};
    try std.testing.expect(!monitor.observe(.{ .pct = 84, .charging = false }));
    try std.testing.expect(!monitor.observe(.{ .pct = 0, .charging = false }));
    try std.testing.expect(!monitor.observe(.{ .pct = 84, .charging = false }));
}

test "sustained critical battery requests shutdown" {
    var monitor = BatteryMonitor{};
    try std.testing.expect(!monitor.observe(.{ .pct = 5, .charging = false }));
    try std.testing.expect(!monitor.observe(.{ .pct = 4, .charging = false }));
    try std.testing.expect(monitor.observe(.{ .pct = 0, .charging = false }));
}

test "charging and unavailable readings reset low battery confirmation" {
    const interruptions = [_]?AxpReading{ null, .{ .pct = 0, .charging = true }, .{ .pct = 6, .charging = false } };
    for (interruptions) |interruption| {
        var monitor = BatteryMonitor{};
        try std.testing.expect(!monitor.observe(.{ .pct = 1, .charging = false }));
        try std.testing.expect(!monitor.observe(.{ .pct = 1, .charging = false }));
        try std.testing.expect(!monitor.observe(interruption));
        try std.testing.expect(!monitor.observe(.{ .pct = 1, .charging = false }));
        try std.testing.expect(!monitor.observe(.{ .pct = 1, .charging = false }));
        try std.testing.expect(monitor.observe(.{ .pct = 1, .charging = false }));
    }
}

test "battery polling waits between attempts" {
    var monitor = BatteryMonitor{};
    try std.testing.expect(monitor.pollDue(0));
    try std.testing.expect(!monitor.pollDue(100_000_000));
    try std.testing.expect(!monitor.pollDue(1_999_999_999));
    try std.testing.expect(monitor.pollDue(2_000_000_000));
}

test "AXP parsing rejects invalid readings" {
    const invalid = [_][]const u8{
        "{\"battery\":-1,\"charging\":0}",
        "{\"battery\":101,\"charging\":0}",
        "{\"battery\":4,\"charging\":-1}",
        "{\"battery\":4,\"charging\":4}",
        "{\"battery\":4,\"charging\":0",
        "{\"battery\":4.5,\"charging\":0}",
    };
    for (invalid) |output| try std.testing.expect(parseAxpReading(output) == null);
    const reading = parseAxpReading("{\"battery\":84,\"charging\":3}").?;
    try std.testing.expectEqual(@as(u8, 84), reading.pct);
    try std.testing.expect(reading.charging);
}
