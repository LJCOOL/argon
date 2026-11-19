//! Exercises daemon behavior and regression cases.

const subject = @import("daemon.zig");
const observeBattery = subject.TestAccess.observeBattery;
const pollBatteryDue = subject.TestAccess.pollBatteryDue;
const AxpReading = subject.AxpReading;
const BatteryMonitor = subject.TestAccess.BatteryMonitor;
const DaemonState = subject.TestAccess.DaemonState;
const PoweroffSequence = subject.TestAccess.PoweroffSequence;
const PoweroffWaitError = subject.PoweroffWaitError;
const WaitResult = subject.TestAccess.WaitResult;
const advancePoweroffSequence = subject.TestAccess.advancePoweroffSequence;
const builtin = subject.TestAccess.builtin;
const classifyLockFailure = subject.TestAccess.classifyLockFailure;
const classifyPoweroffPoll = subject.TestAccess.classifyPoweroffPoll;
const classifyPoweroffPollWait = subject.TestAccess.classifyPoweroffPollWait;
const classifyPoweroffResult = subject.TestAccess.classifyPoweroffResult;
const classifyShutdownRequestContent = subject.TestAccess.classifyShutdownRequestContent;
const classifyShutdownWrite = subject.TestAccess.classifyShutdownWrite;
const classifyTransientCleanup = subject.TestAccess.classifyTransientCleanup;
const classifyWaitResult = subject.TestAccess.classifyWaitResult;
const classifyWaitStatus = subject.TestAccess.classifyWaitStatus;
const classifyWorkerWrite = subject.TestAccess.classifyWorkerWrite;
const clearTransientWorkerState = subject.TestAccess.clearTransientWorkerState;
const commandStopStatus = subject.TestAccess.commandStopStatus;
const completeWorkerPowerOffWithOps = subject.TestAccess.completeWorkerPowerOffWithOps;
const decodeWorkerEvent = subject.TestAccess.decodeWorkerEvent;
const device = subject.TestAccess.device;
const encodeWorkerEvent = subject.TestAccess.encodeWorkerEvent;
const isAtomicShutdownPublicationPath = subject.TestAccess.isAtomicShutdownPublicationPath;
const lifecycle = subject.TestAccess.lifecycle;
const linux = subject.TestAccess.linux;
const parseAxpReading = subject.TestAccess.parseAxpReading;
const power = subject.TestAccess.power;
const publishPendingMute = subject.TestAccess.publishPendingMute;
const requestPowerOff = subject.requestPowerOff;
const shutdownRequestContent = subject.TestAccess.shutdownRequestContent;
const std = @import("std");

fn shouldEscalateWait(result: WaitResult) bool {
    return result == .failed;
}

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
    try std.testing.expectEqual(.signaled, classifyPoweroffResult(.signaled, .waiting_started));
}

test "a worker killed after poweroff started counts as a completed poweroff" {
    try std.testing.expectEqual(.complete, classifyPoweroffResult(.signaled, .waiting_complete));
    try std.testing.expectEqual(.complete, classifyPoweroffResult(.signaled, .complete));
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
    try std.testing.expect(!observeBattery(&monitor, .{ .pct = 84, .charging = false }));
    try std.testing.expect(!observeBattery(&monitor, .{ .pct = 0, .charging = false }));
    try std.testing.expect(!observeBattery(&monitor, .{ .pct = 84, .charging = false }));
}

test "sustained critical battery requests shutdown" {
    var monitor = BatteryMonitor{};
    try std.testing.expect(!observeBattery(&monitor, .{ .pct = 5, .charging = false }));
    try std.testing.expect(!observeBattery(&monitor, .{ .pct = 4, .charging = false }));
    try std.testing.expect(observeBattery(&monitor, .{ .pct = 0, .charging = false }));
}

test "charging and unavailable readings reset low battery confirmation" {
    const interruptions = [_]?AxpReading{ null, .{ .pct = 0, .charging = true }, .{ .pct = 6, .charging = false } };
    for (interruptions) |interruption| {
        var monitor = BatteryMonitor{};
        try std.testing.expect(!observeBattery(&monitor, .{ .pct = 1, .charging = false }));
        try std.testing.expect(!observeBattery(&monitor, .{ .pct = 1, .charging = false }));
        try std.testing.expect(!observeBattery(&monitor, interruption));
        try std.testing.expect(!observeBattery(&monitor, .{ .pct = 1, .charging = false }));
        try std.testing.expect(!observeBattery(&monitor, .{ .pct = 1, .charging = false }));
        try std.testing.expect(observeBattery(&monitor, .{ .pct = 1, .charging = false }));
    }
}

test "battery polling waits between attempts" {
    var monitor = BatteryMonitor{};
    try std.testing.expect(pollBatteryDue(&monitor, 0));
    try std.testing.expect(!pollBatteryDue(&monitor, 100_000_000));
    try std.testing.expect(!pollBatteryDue(&monitor, 1_999_999_999));
    try std.testing.expect(pollBatteryDue(&monitor, 2_000_000_000));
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

test "absent lid sensor and headphone jack are skipped" {
    var state = DaemonState{ .owner_pid = 0 };
    try std.testing.expect(!subject.TestAccess.readHallValue());
    subject.TestAccess.checkHeadphone(&state);
    try std.testing.expectEqual(@as(i8, -1), state.headphone_prev);
}

var fake_open_calls: u32 = 0;
fn fakeOpenAfterFirst() isize {
    fake_open_calls += 1;
    return if (fake_open_calls == 1) -2 else 7;
}

test "daemon input source opens once the device appears" {
    var source: subject.TestAccess.InputSource = .{};
    source.ensure(&fakeOpenAfterFirst);
    try std.testing.expectEqual(@as(i32, -1), source.fd);
    source.ensure(&fakeOpenAfterFirst);
    try std.testing.expectEqual(@as(i32, 7), source.fd);
    source.ensure(&fakeOpenAfterFirst);
    try std.testing.expectEqual(@as(u32, 2), fake_open_calls);
}

test "power supply files parse into a battery reading" {
    const parse = subject.TestAccess.parsePowerSupply;
    const discharging = parse("26\n", "Discharging\n").?;
    try std.testing.expectEqual(@as(u8, 26), discharging.pct);
    try std.testing.expect(!discharging.charging);
    const charging = parse("100\n", "Charging\n").?;
    try std.testing.expectEqual(@as(u8, 100), charging.pct);
    try std.testing.expect(charging.charging);
    const full = parse("100\n", "Full\n").?;
    try std.testing.expectEqual(@as(u8, 100), full.pct);
    try std.testing.expect(!full.charging);
    try std.testing.expect(parse("abc", "Charging") == null);
    try std.testing.expect(parse("101", "Charging") == null);
}

const classifyPowerRelease = subject.TestAccess.classifyPowerRelease;
const powerEventGuarded = subject.TestAccess.powerEventGuarded;
const armWakeGuard = subject.TestAccess.armWakeGuard;

test "short power release sleeps only on a suspend-capable idle device" {
    try std.testing.expectEqual(.sleep, classifyPowerRelease(1_999_999_999, true, false, false));
    try std.testing.expectEqual(.ignore, classifyPowerRelease(2_000_000_000, true, false, false));
    try std.testing.expectEqual(.ignore, classifyPowerRelease(100_000_000, false, false, false));
    try std.testing.expectEqual(.ignore, classifyPowerRelease(100_000_000, true, true, false));
    try std.testing.expectEqual(.ignore, classifyPowerRelease(100_000_000, true, false, true));
}

test "wake guard drops the PMIC's repeat presses up to 4.3 s after a wake" {
    var s = DaemonState{ .owner_pid = 1 };
    const t: i64 = 10_000_000_000;
    armWakeGuard(&s, t);
    try std.testing.expect(powerEventGuarded(&s, 1, t + 12_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 64_000_000));
    try std.testing.expect(powerEventGuarded(&s, 1, t + 2_061_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 2_246_000_000));
    try std.testing.expect(powerEventGuarded(&s, 1, t + 4_288_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 4_327_000_000));
    try std.testing.expect(!powerEventGuarded(&s, 1, t + 5_400_000_000));
}

test "wake guard drops the swallowed wake press the PMIC reports late" {
    var s = DaemonState{ .owner_pid = 1 };
    const t: i64 = 10_000_000_000;
    armWakeGuard(&s, t);
    // Nothing at resume, then the wake press arrives as a full pair 2.8 s later.
    try std.testing.expect(powerEventGuarded(&s, 1, t + 2_847_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 3_050_000_000));
    try std.testing.expect(!powerEventGuarded(&s, 1, t + 5_000_000_000));
}

test "wake guard drops a second wake tap while the screen is still coming back" {
    var s = DaemonState{ .owner_pid = 1 };
    const t: i64 = 10_000_000_000;
    armWakeGuard(&s, t);
    // The PMIC's own press/release pair at resume.
    try std.testing.expect(powerEventGuarded(&s, 1, t + 8_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 52_000_000));
    // The user taps again 1.9 s later because the screen is still dark.
    try std.testing.expect(powerEventGuarded(&s, 1, t + 1_861_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 2_098_000_000));
    // A deliberate press once the game is back sleeps again.
    try std.testing.expect(!powerEventGuarded(&s, 1, t + 5_000_000_000));
}

test "wake guard keeps dropping a burst of PMIC presses until 1s of quiet" {
    var s = DaemonState{ .owner_pid = 1 };
    const t: i64 = 10_000_000_000;
    armWakeGuard(&s, t);
    try std.testing.expect(powerEventGuarded(&s, 1, t));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 10));
    // A second pair 800 ms later restarts the quiet window.
    try std.testing.expect(powerEventGuarded(&s, 1, t + 800_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 900_000_000));
    try std.testing.expect(powerEventGuarded(&s, 1, t + 1_800_000_000));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 1_850_000_000));
    try std.testing.expect(!powerEventGuarded(&s, 1, t + 5_000_000_000));
}

test "wake guard drops the wake press until release plus the quiet window" {
    var s = DaemonState{ .owner_pid = 1, .power_down_mono_ns = 5 };
    const t: i64 = 10_000_000_000;
    armWakeGuard(&s, t);
    try std.testing.expectEqual(@as(i64, 0), s.power_down_mono_ns);
    try std.testing.expect(powerEventGuarded(&s, 1, t));
    try std.testing.expect(powerEventGuarded(&s, 0, t + 10));
    try std.testing.expect(powerEventGuarded(&s, 1, t + 10 + 999_000_000));
    try std.testing.expect(!powerEventGuarded(&s, 1, t + 5_000_000_000));
    try std.testing.expectEqual(@as(i64, 0), s.power_down_mono_ns);
}

test "wake guard expires when the wake press never reaches the daemon" {
    var s = DaemonState{ .owner_pid = 1 };
    const t: i64 = 10_000_000_000;
    armWakeGuard(&s, t);
    try std.testing.expect(powerEventGuarded(&s, 1, t + 4_999_000_000));
    try std.testing.expect(!powerEventGuarded(&s, 1, t + 5_000_000_000));
}

const SleepOps = subject.TestAccess.SleepOps;
const runSleepWithOps = subject.TestAccess.runSleepWithOps;

var sleep_trace: struct {
    buf: [256]u8 = undefined,
    len: usize = 0,
    pid: linux.pid_t = 0,
    ready: bool = true,
    suspended: bool = true,
} = .{};

fn sleepRec(comptime fmt: []const u8, args: anytype) void {
    if (sleep_trace.len != 0) {
        sleep_trace.buf[sleep_trace.len] = ',';
        sleep_trace.len += 1;
    }
    const out = std.fmt.bufPrint(sleep_trace.buf[sleep_trace.len..], fmt, args) catch unreachable;
    sleep_trace.len += out.len;
}

fn fakeRunnerPid() linux.pid_t {
    return sleep_trace.pid;
}
fn fakeSignalRunner(pid: linux.pid_t) void {
    sleepRec("signal({d})", .{pid});
}
fn fakeClearReady() void {
    sleepRec("clear_ready", .{});
}
fn fakeWaitReady(timeout_ms: u32) bool {
    sleepRec("wait_ready({d})", .{timeout_ms});
    return sleep_trace.ready;
}
fn fakeRenderSleep(owner: linux.pid_t) power.OwnerHold {
    sleepRec("render_sleep({d})", .{owner});
    return .{ .pid = owner, .active = false };
}
fn fakeRenderWake(_: *power.OwnerHold) void {
    sleepRec("render_wake", .{});
}
fn fakeNotifyOwner(_: linux.pid_t) bool {
    sleepRec("notify_owner", .{});
    return true;
}
fn fakeSuspend() bool {
    sleepRec("suspend", .{});
    return sleep_trace.suspended;
}

fn fakeNow() i64 {
    sleepRec("now", .{});
    return 1_000_000_000;
}
fn fakeLog(_: []const u8) void {}

const fake_sleep_ops = SleepOps{
    .runner_pid = fakeRunnerPid,
    .signal_runner = fakeSignalRunner,
    .clear_ready = fakeClearReady,
    .wait_ready = fakeWaitReady,
    .render_sleep = fakeRenderSleep,
    .render_wake = fakeRenderWake,
    .notify_owner = fakeNotifyOwner,
    .suspend_mem = fakeSuspend,
    .now_ns = fakeNow,
    .log = fakeLog,
};

fn runSleepCase(pid: linux.pid_t, ready: bool, suspended: bool) !DaemonState {
    sleep_trace = .{ .pid = pid, .ready = ready, .suspended = suspended };
    var s = DaemonState{ .owner_pid = 7, .sleep_pending = true };
    runSleepWithOps(&s, fake_sleep_ops);
    try std.testing.expect(!s.sleep_pending);
    try std.testing.expect(s.wake_guard_awaiting_release);
    return s;
}

test "game sleep hands off to the runner and wakes it" {
    _ = try runSleepCase(42, true, true);
    try std.testing.expectEqualStrings("clear_ready,signal(42),wait_ready(10000),suspend,signal(42),now", sleep_trace.buf[0..sleep_trace.len]);
}

test "game sleep suspends and wakes even when the runner never acknowledges" {
    _ = try runSleepCase(42, false, true);
    try std.testing.expectEqualStrings("clear_ready,signal(42),wait_ready(10000),suspend,signal(42),now", sleep_trace.buf[0..sleep_trace.len]);
}

test "launcher sleep animates, suspends, and animates back" {
    _ = try runSleepCase(0, true, true);
    try std.testing.expectEqualStrings("render_sleep(7),suspend,render_wake,notify_owner,now", sleep_trace.buf[0..sleep_trace.len]);
}

test "failed suspend still runs the wake half" {
    _ = try runSleepCase(42, true, false);
    try std.testing.expectEqualStrings("clear_ready,signal(42),wait_ready(10000),suspend,signal(42),now", sleep_trace.buf[0..sleep_trace.len]);
    _ = try runSleepCase(0, true, false);
    try std.testing.expectEqualStrings("render_sleep(7),suspend,render_wake,notify_owner,now", sleep_trace.buf[0..sleep_trace.len]);
}

const SuspendRetryOps = subject.TestAccess.SuspendRetryOps;
const retrySuspend = subject.TestAccess.retrySuspend;

var retry_trace: struct {
    results: []const linux.E = &.{},
    tries: usize = 0,
    press_after: usize = std.math.maxInt(usize),
    pauses: usize = 0,
} = .{};

fn fakeTryOnce() linux.E {
    const r = retry_trace.results[@min(retry_trace.tries, retry_trace.results.len - 1)];
    retry_trace.tries += 1;
    return r;
}
fn fakePressed() bool {
    return retry_trace.tries >= retry_trace.press_after;
}
fn fakePause() void {
    retry_trace.pauses += 1;
}
const fake_retry_ops = SuspendRetryOps{ .try_once = fakeTryOnce, .wake_pressed = fakePressed, .pause = fakePause, .log_failure = fakeRetryLog };
fn fakeRetryLog(_: u16, _: linux.E) void {}

test "suspend keeps retrying EBUSY past three attempts until the kernel accepts" {
    retry_trace = .{ .results = &.{ .BUSY, .BUSY, .BUSY, .BUSY, .BUSY, .SUCCESS } };
    try std.testing.expect(retrySuspend(fake_retry_ops));
    try std.testing.expectEqual(@as(usize, 6), retry_trace.tries);
}

test "a power press during suspend retries gives up and wakes" {
    retry_trace = .{ .results = &.{.BUSY}, .press_after = 2 };
    try std.testing.expect(!retrySuspend(fake_retry_ops));
    try std.testing.expectEqual(@as(usize, 2), retry_trace.tries);
}

test "a non-EBUSY suspend failure gives up at once" {
    retry_trace = .{ .results = &.{.IO} };
    try std.testing.expect(!retrySuspend(fake_retry_ops));
    try std.testing.expectEqual(@as(usize, 1), retry_trace.tries);
}

test "endless EBUSY eventually gives up" {
    retry_trace = .{ .results = &.{.BUSY} };
    try std.testing.expect(!retrySuspend(fake_retry_ops));
    try std.testing.expect(retry_trace.tries > 3 and retry_trace.tries < 200);
}
