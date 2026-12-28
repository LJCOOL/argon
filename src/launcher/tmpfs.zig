//! Exposes persistence values and halting.

const builtin = @import("builtin");
const linux = @import("std").os.linux;
const shared = @import("shared_tmpfs");

/// Reads volume or the shared fallback.
pub const readVolume = shared.readVolume;
/// Reads brightness or the shared fallback.
pub const readBrightness = shared.readBrightness;
/// Reads the persisted battery level.
pub const readBattery = shared.readBattery;
/// Reads the persisted charging state.
pub const readCharging = shared.readCharging;
/// Reads the persisted mute state.
pub const readMute = shared.readMute;
/// Reads the daemon-published headphone state strictly.
pub const readMuteState = shared.readMuteState;

/// Resets host-only control discovery instrumentation.
pub fn resetControlDiscoveryReads() void {
    shared.control_discovery_reads = 0;
}

/// Returns host-only control discovery read count.
pub fn controlDiscoveryReads() u32 {
    return shared.control_discovery_reads;
}
/// Publishes the shutdown request flag and reports whether publication succeeded.
pub const writeShutdownRequested = shared.writeShutdownRequested;

/// Sleeps forever on Linux; returns elsewhere.
pub fn haltInPlace() void {
    if (comptime builtin.os.tag != .linux) return;
    while (true) {
        var ts = linux.timespec{ .sec = 1, .nsec = 0 };
        _ = linux.nanosleep(&ts, null);
    }
}
