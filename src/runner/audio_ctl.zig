//! Converts volume controls into backend state.
const std = @import("std");
const log = @import("log");

/// Stores fixed-point gain with 4096 unity.
pub var pcm_volume_q: u32 = 512;

/// Stores optional headphone gain in decibels.
pub var pcm_headphone_boost_db: f64 = 0.0;

/// Identifies the active audio transport.
pub const Output = enum { none, mi_ao };
/// Selects the active audio transport.
pub var output: Output = .none;

/// Tracks the last headphone state applied by an active runtime.
pub const MuteSyncState = struct {
    /// Stores the last successfully read state, or null before first sync.
    last: ?bool = null,
    /// Stores the last monotonic timestamp at which a read failure was logged.
    last_failure_log_ns: ?i64 = null,
};

/// Describes the result of consuming a headphone notification.
pub const MuteSyncResult = enum {
    /// No notification was consumed.
    idle,
    /// A new state was applied.
    applied,
    /// The notification contained the cached state.
    unchanged,
    /// The state read failed and the notification was rearmed.
    failed,
};

/// Consumes one notification, reads the state once, and applies transitions only.
pub fn consumeAndApply(
    state: *MuteSyncState,
    force: bool,
    consume: anytype,
    rearm: anytype,
    read: anytype,
    now_ns: i64,
    report_failure: anytype,
    apply: anytype,
) MuteSyncResult {
    const notified = consume();
    if (!force and !notified) return .idle;

    const muted = read() catch {
        rearm();
        const should_report = if (state.last_failure_log_ns) |last| now_ns -| last >= 1_000_000_000 else true;
        if (should_report) {
            report_failure();
            state.last_failure_log_ns = now_ns;
        }
        return .failed;
    };

    if (state.last) |last| {
        if (last == muted) return .unchanged;
    }
    if (!apply(muted)) {
        rearm();
        return .failed;
    }
    state.last = muted;
    return .applied;
}

/// Builds controls against an audio backend.
pub fn module(comptime Backend: type) type {
    return struct {
        /// Converts percentage input into fixed-point gain.
        pub fn setVolumeLevel(level: u8) void {
            const l: u32 = if (level > 100) 100 else level;
            if (l == 0) {
                pcm_volume_q = 0;
                return;
            }
            const RANGE_DB: f64 = 55.56;
            const db: f64 = (@as(f64, @floatFromInt(l)) - 100.0) / 100.0 * RANGE_DB + pcm_headphone_boost_db;
            const gain: f64 = std.math.pow(f64, 10.0, db / 20.0);
            pcm_volume_q = @intFromFloat(@round(gain * 4096.0));
        }

        /// Propagates mute state to backend storage.
        pub fn setInternalMute(muted: bool) !void {
            try Backend.audio.writeMuteGpio(muted);
        }

        /// Enables nine-decibel headphone compensation.
        pub fn setHeadphoneBoost(enabled: bool) void {
            pcm_headphone_boost_db = if (enabled) 9.0 else 0.0;
        }
    };
}

const AudioCtl = module(@import("backend"));

const testing = std.testing;

const TestBackend = @import("backend");
const SeamCtl = module(TestBackend);

var test_mutex: std.atomic.Mutex = .unlocked;

fn lockSharedState() void {
    while (!test_mutex.tryLock()) {}
}

const FailingBackend = struct {
    /// Provides the backend audio seam.
    pub const audio = struct {
        /// Returns the scripted backend I/O error.
        pub fn writeMuteGpio(_: bool) error{IO}!void {
            return error.IO;
        }
    };
};

test "setVolumeLevel(150) clamps to 100 — exactly 4096 (unity at boost 0.0)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    pcm_volume_q = 0;
    pcm_headphone_boost_db = 0.0;
    SeamCtl.setVolumeLevel(150);
    try testing.expectEqual(@as(u32, 4096), pcm_volume_q);
}

test "setVolumeLevel(0) mutes — pcm_volume_q == 0" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    pcm_volume_q = 512;
    SeamCtl.setVolumeLevel(0);
    try testing.expectEqual(@as(u32, 0), pcm_volume_q);
}

test "setVolumeLevel(100) — exactly 4096 (unity)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    pcm_volume_q = 0;
    pcm_headphone_boost_db = 0.0;
    SeamCtl.setVolumeLevel(100);
    try testing.expectEqual(@as(u32, 4096), pcm_volume_q);
}

test "setVolumeLevel(50) — mid-taper: 0 < pcm_volume_q < 4096 (not a rail)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    pcm_volume_q = 0;
    pcm_headphone_boost_db = 0.0;
    SeamCtl.setVolumeLevel(50);
    try testing.expect(pcm_volume_q > 0);
    try testing.expect(pcm_volume_q < 4096);
}

test "setVolumeLevel(100) after setHeadphoneBoost(true) — pcm_volume_q > 4096 (boost headroom feeds the taper)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    pcm_volume_q = 0;
    pcm_headphone_boost_db = 0.0;
    SeamCtl.setHeadphoneBoost(true);
    SeamCtl.setVolumeLevel(100);
    try testing.expect(pcm_volume_q > 4096);
}

test "setInternalMute(true) propagates to backend and arms the flag" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    pcm_headphone_boost_db = 0.0;
    try SeamCtl.setInternalMute(true);
    try testing.expectEqual(@as(bool, true), TestBackend.audio.mute_flag);
    try testing.expectEqual(@as(u32, 1), TestBackend.audio.calls);
}

test "setInternalMute(false) flips the register" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    try SeamCtl.setInternalMute(false);
    try testing.expectEqual(@as(bool, false), TestBackend.audio.mute_flag);
    try testing.expectEqual(@as(u32, 1), TestBackend.audio.calls);
}

test "setInternalMute propagates scripted error.IO (SEAM-03)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    TestBackend.audio.scripted_err = error.IO;
    try testing.expectError(error.IO, SeamCtl.setInternalMute(false));
}

test "module(FailingBackend) propagates error.IO (SEAM-03 contract)" {
    const FCtl = module(FailingBackend);
    try testing.expectError(error.IO, FCtl.setInternalMute(true));
}

test "setHeadphoneBoost(true) sets 9.0, false sets 0.0" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    pcm_headphone_boost_db = 0.0;
    SeamCtl.setHeadphoneBoost(true);
    try testing.expectEqual(@as(f64, 9.0), pcm_headphone_boost_db);
    SeamCtl.setHeadphoneBoost(false);
    try testing.expectEqual(@as(f64, 0.0), pcm_headphone_boost_db);
}

fn syncReadTrue() !bool {
    return true;
}

fn syncReadFailure() !bool {
    return error.ReadFailed;
}

var sync_consumed: u32 = 0;
var sync_rearmed: u32 = 0;
var sync_failures: u32 = 0;
var sync_gpio_calls: u32 = 0;
var sync_gain_calls: u32 = 0;
var sync_volume_calls: u32 = 0;
var sync_ui_calls: u32 = 0;
var sync_applied_value: bool = false;

fn syncConsume() bool {
    sync_consumed += 1;
    return true;
}

fn syncRearm() void {
    sync_rearmed += 1;
}

fn syncReportFailure() void {
    sync_failures += 1;
}

fn syncApply(muted: bool) bool {
    sync_gpio_calls += 1;
    sync_gain_calls += 1;
    sync_volume_calls += 1;
    sync_ui_calls += 1;
    sync_applied_value = muted;
    return true;
}

fn syncApplyFailure(_: bool) bool {
    sync_gpio_calls += 1;
    return false;
}

test "consumeAndApply reads and applies one changed notification" {
    var state = MuteSyncState{};
    sync_consumed = 0;
    sync_rearmed = 0;
    sync_failures = 0;
    sync_gpio_calls = 0;
    sync_gain_calls = 0;
    sync_volume_calls = 0;
    sync_ui_calls = 0;

    try testing.expectEqual(.applied, consumeAndApply(&state, false, syncConsume, syncRearm, syncReadTrue, 0, syncReportFailure, syncApply));
    try testing.expectEqual(@as(u32, 1), sync_consumed);
    try testing.expectEqual(@as(u32, 1), sync_gpio_calls);
    try testing.expectEqual(@as(u32, 1), sync_gain_calls);
    try testing.expectEqual(@as(u32, 1), sync_volume_calls);
    try testing.expectEqual(@as(u32, 1), sync_ui_calls);
    try testing.expect(sync_applied_value);
    try testing.expectEqual(@as(u32, 0), sync_rearmed);
}

test "consumeAndApply rearms failed reads and throttles diagnostics" {
    var state = MuteSyncState{};
    sync_consumed = 0;
    sync_rearmed = 0;
    sync_failures = 0;
    sync_gpio_calls = 0;
    sync_gain_calls = 0;
    sync_volume_calls = 0;
    sync_ui_calls = 0;

    try testing.expectEqual(.failed, consumeAndApply(&state, false, syncConsume, syncRearm, syncReadFailure, 10, syncReportFailure, syncApply));
    try testing.expectEqual(.failed, consumeAndApply(&state, false, syncConsume, syncRearm, syncReadFailure, 20, syncReportFailure, syncApply));
    try testing.expectEqual(.failed, consumeAndApply(&state, false, syncConsume, syncRearm, syncReadFailure, 1_000_000_010, syncReportFailure, syncApply));
    try testing.expectEqual(@as(u32, 3), sync_rearmed);
    try testing.expectEqual(@as(u32, 2), sync_failures);
    try testing.expectEqual(@as(u32, 0), sync_gpio_calls);
}

test "consumeAndApply force synchronizes without a notification" {
    var state = MuteSyncState{};
    sync_consumed = 0;
    sync_gpio_calls = 0;

    try testing.expectEqual(.applied, consumeAndApply(&state, true, syncConsume, syncRearm, syncReadTrue, 0, syncReportFailure, syncApply));
    try testing.expectEqual(@as(u32, 1), sync_consumed);
    try testing.expectEqual(@as(u32, 1), sync_gpio_calls);
}

test "consumeAndApply does not repeat unchanged hardware state" {
    var state = MuteSyncState{};
    sync_consumed = 0;
    sync_gpio_calls = 0;

    try testing.expectEqual(.applied, consumeAndApply(&state, true, syncConsume, syncRearm, syncReadTrue, 0, syncReportFailure, syncApply));
    try testing.expectEqual(.unchanged, consumeAndApply(&state, true, syncConsume, syncRearm, syncReadTrue, 1, syncReportFailure, syncApply));
    try testing.expectEqual(@as(u32, 1), sync_gpio_calls);
}

test "consumeAndApply retains notification when GPIO application fails" {
    var state = MuteSyncState{};
    sync_consumed = 0;
    sync_rearmed = 0;
    sync_gpio_calls = 0;

    try testing.expectEqual(.failed, consumeAndApply(&state, false, syncConsume, syncRearm, syncReadTrue, 0, syncReportFailure, syncApplyFailure));
    try testing.expectEqual(@as(?bool, null), state.last);
    try testing.expectEqual(@as(u32, 1), sync_gpio_calls);
    try testing.expectEqual(@as(u32, 1), sync_rearmed);
}
