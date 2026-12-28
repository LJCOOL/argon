//! Exercises audio ctl behavior and regression cases.

const subject = @import("audio_ctl.zig");
const MuteSyncState = subject.MuteSyncState;
const consumeAndApply = subject.consumeAndApply;
const module = subject.module;
const std = @import("std");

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
    subject.pcm_volume_q.store(0, .release);
    subject.pcm_headphone_boost_cdb.store(0, .release);
    SeamCtl.setVolumeLevel(150);
    try testing.expectEqual(@as(u32, 4096), subject.pcm_volume_q.load(.acquire));
}

test "setVolumeLevel(0) mutes — pcm_volume_q == 0" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    subject.pcm_volume_q.store(512, .release);
    SeamCtl.setVolumeLevel(0);
    try testing.expectEqual(@as(u32, 0), subject.pcm_volume_q.load(.acquire));
}

test "setVolumeLevel(100) — exactly 4096 (unity)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    subject.pcm_volume_q.store(0, .release);
    subject.pcm_headphone_boost_cdb.store(0, .release);
    SeamCtl.setVolumeLevel(100);
    try testing.expectEqual(@as(u32, 4096), subject.pcm_volume_q.load(.acquire));
}

test "setVolumeLevel(50) — mid-taper: 0 < pcm_volume_q < 4096 (not a rail)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    subject.pcm_volume_q.store(0, .release);
    subject.pcm_headphone_boost_cdb.store(0, .release);
    SeamCtl.setVolumeLevel(50);
    try testing.expect(subject.pcm_volume_q.load(.acquire) > 0);
    try testing.expect(subject.pcm_volume_q.load(.acquire) < 4096);
}

test "setVolumeLevel(100) after setHeadphoneBoost(true) — pcm_volume_q > 4096 (boost headroom feeds the taper)" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    subject.pcm_volume_q.store(0, .release);
    subject.pcm_headphone_boost_cdb.store(0, .release);
    SeamCtl.setHeadphoneBoost(true);
    SeamCtl.setVolumeLevel(100);
    try testing.expect(subject.pcm_volume_q.load(.acquire) > 4096);
}

test "setInternalMute(true) propagates to backend and arms the flag" {
    lockSharedState();
    defer test_mutex.unlock();
    TestBackend.reset();
    subject.pcm_headphone_boost_cdb.store(0, .release);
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
    subject.pcm_headphone_boost_cdb.store(0, .release);
    SeamCtl.setHeadphoneBoost(true);
    try testing.expectEqual(@as(f64, 9.0), subject.headphoneBoostDb());
    SeamCtl.setHeadphoneBoost(false);
    try testing.expectEqual(@as(f64, 0.0), subject.headphoneBoostDb());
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

fn syncApply(muted: bool, show_volume_osd: bool) bool {
    sync_gpio_calls += 1;
    sync_gain_calls += 1;
    sync_volume_calls += 1;
    if (show_volume_osd) sync_ui_calls += 1;
    sync_applied_value = muted;
    return true;
}

fn syncApplyFailure(_: bool, _: bool) bool {
    sync_gpio_calls += 1;
    return false;
}

test "consumeAndApply initializes audio without a volume OSD" {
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
    try testing.expectEqual(@as(u32, 0), sync_ui_calls);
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
    sync_ui_calls = 0;

    try testing.expectEqual(.applied, consumeAndApply(&state, true, syncConsume, syncRearm, syncReadTrue, 0, syncReportFailure, syncApply));
    try testing.expectEqual(@as(u32, 1), sync_consumed);
    try testing.expectEqual(@as(u32, 1), sync_gpio_calls);
    try testing.expectEqual(@as(u32, 0), sync_ui_calls);
}

test "consumeAndApply shows volume OSD for a later headphone transition" {
    var state = MuteSyncState{ .last = false };
    sync_ui_calls = 0;
    sync_volume_calls = 0;

    try testing.expectEqual(.applied, consumeAndApply(&state, false, syncConsume, syncRearm, syncReadTrue, 0, syncReportFailure, syncApply));
    try testing.expectEqual(@as(?bool, true), state.last);
    try testing.expectEqual(@as(u32, 1), sync_volume_calls);
    try testing.expectEqual(@as(u32, 1), sync_ui_calls);
    try testing.expectEqual(.unchanged, consumeAndApply(&state, true, syncConsume, syncRearm, syncReadTrue, 1, syncReportFailure, syncApply));
    try testing.expectEqual(@as(u32, 1), sync_ui_calls);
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
    sync_ui_calls = 0;
    try testing.expectEqual(.applied, consumeAndApply(&state, true, syncConsume, syncRearm, syncReadTrue, 1, syncReportFailure, syncApply));
    try testing.expectEqual(@as(u32, 0), sync_ui_calls);
}
