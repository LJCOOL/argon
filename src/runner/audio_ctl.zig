//! Converts volume controls into backend state.
const std = @import("std");
const log = @import("log");

/// Stores fixed-point gain with 4096 unity.
/// The main thread stores it; the audio writer thread loads it once per period.
pub var pcm_volume_q: std.atomic.Value(u32) = std.atomic.Value(u32).init(512);

/// Stores optional headphone gain in hundredths of a decibel.
/// Integer storage avoids tearing a 64-bit float on 32-bit targets; only the main thread uses it today.
pub var pcm_headphone_boost_cdb: std.atomic.Value(i32) = std.atomic.Value(i32).init(0);

/// Identifies the active audio transport.
pub const Output = enum(u8) { none, sink };
/// Selects the active audio transport.
/// The main thread stores it with release ordering; the writer thread loads it with acquire.
pub var output: std.atomic.Value(Output) = std.atomic.Value(Output).init(.none);

/// Returns the headphone gain in decibels.
pub fn headphoneBoostDb() f64 {
    return @as(f64, @floatFromInt(pcm_headphone_boost_cdb.load(.acquire))) / 100.0;
}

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

/// Applies headphone state, passing muted and whether to show the volume OSD; initialization stays silent.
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
    if (!apply(muted, state.last != null)) {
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
                pcm_volume_q.store(0, .release);
                return;
            }
            const RANGE_DB: f64 = 55.56;
            const db: f64 = (@as(f64, @floatFromInt(l)) - 100.0) / 100.0 * RANGE_DB + headphoneBoostDb();
            const gain: f64 = std.math.pow(f64, 10.0, db / 20.0);
            pcm_volume_q.store(@intFromFloat(@round(gain * 4096.0)), .release);
        }

        /// Propagates mute state to backend storage.
        pub fn setInternalMute(muted: bool) !void {
            try Backend.audio.writeMuteGpio(muted);
        }

        /// Enables nine-decibel headphone compensation.
        pub fn setHeadphoneBoost(enabled: bool) void {
            pcm_headphone_boost_cdb.store(if (enabled) 900 else 0, .release);
        }
    };
}

const AudioCtl = module(@import("backend"));
