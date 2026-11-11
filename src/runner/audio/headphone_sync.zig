//! Synchronizes headphone hardware state with runner audio and volume overlays.
const audio = @import("audio.zig");
const video = @import("../video/root.zig");
const argonrun_log = @import("runner_log");
const vol_brt = @import("vol_brt");
const osd = @import("osd");
const tmpfs = @import("tmpfs");
const device_notify = @import("device_notify");
const audio_ctl = @import("audio_ctl.zig");
const monotonicNs = @import("clock").monotonicNs;
var mute_sync_state = audio_ctl.MuteSyncState{};

fn reportMuteReadFailure() void {
    argonrun_log.warn("runner: headphone state read failed; retrying");
}

fn restoreMuteNotification() void {
    device_notify.rearm();
    device_notify.restore();
}

fn applyHeadphoneState(muted: bool, show_volume_osd: bool) bool {
    if (!audio.trySetInternalMute(muted)) return false;
    audio.setHeadphoneBoost(muted);
    vol_brt.setHeadphone(muted);
    osd.setHeadphoneVolume(muted);

    const level = vol_brt.currentVolumePercent();
    audio.setVolumeLevel(level);
    if (show_volume_osd) video.notifyVolumeChange(level);
    return true;
}

/// Synchronizes headphone hardware and gain after a notification or lifecycle boundary.
pub fn synchronizeHeadphone(force: bool) void {
    _ = audio_ctl.consumeAndApply(
        &mute_sync_state,
        force,
        device_notify.consume,
        restoreMuteNotification,
        tmpfs.readMuteState,
        @as(i64, @intCast(monotonicNs())),
        reportMuteReadFailure,
        applyHeadphoneState,
    );
}

/// Adapts pending-notification polling to the control-iteration seam.
pub const PendingHeadphoneOps = struct {
    /// Reports whether the signal handler has queued a hardware change.
    pub fn pending() bool {
        return device_notify.pending();
    }

    /// Applies one queued hardware change.
    pub fn synchronize() void {
        synchronizeHeadphone(false);
    }
};

/// Returns the last successfully synchronized headphone state for launcher rendering.
pub fn headphoneState() ?bool {
    return mute_sync_state.last;
}
