//! Public surface of the runner audio subsystem.

const audio = @import("audio.zig");
const headphone_sync = @import("headphone_sync.zig");

/// Buffers C ABI frames; returns acceptance.
pub const audioSampleBatchCallback = audio.audioSampleBatchCallback;

/// Buffers one C ABI sample.
pub const audioSampleCallback = audio.audioSampleCallback;

/// Routes the audio callbacks to the given state until `unbind`.
pub const bind = audio.bind;

/// Joins priming and reports its result.
pub const ensurePrimed = audio.ensurePrimed;

/// Requests removal of queued fast-forward samples.
pub const ffRingFlush = audio.ffRingFlush;

/// Returns the last successfully synchronized headphone state for launcher rendering.
pub const headphoneState = headphone_sync.headphoneState;

/// Adapts pending-notification polling to the control-iteration seam.
pub const PendingHeadphoneOps = headphone_sync.PendingHeadphoneOps;

/// Returns an atomic snapshot of the current game's audio diagnostics.
pub const performanceStats = audio.performanceStats;

/// Starts asynchronous audio priming with fallback.
pub const primeAsync = audio.primeAsync;

/// Silences or restores fast-forward output.
pub const setFastForwardMute = audio.setFastForwardMute;

/// Retargets the resampler to a new core sample rate.
pub const setSourceRate = audio.setSourceRate;

/// Persists mute state and logs failures.
pub const setInternalMute = audio.setInternalMute;

/// Applies the clamped volume level.
pub const setVolumeLevel = audio.setVolumeLevel;

/// Resets audio state for a game.
pub const startGame = audio.startGame;

/// Owns one game's audio state, bound by the runner for libretro callbacks.
pub const State = audio.State;

/// Stops writers and releases audio output.
pub const stopGame = audio.stopGame;

/// Synchronizes headphone hardware and gain after a notification or lifecycle boundary.
pub const synchronizeHeadphone = headphone_sync.synchronizeHeadphone;

/// Stops routing audio callbacks to any state.
pub const unbind = audio.unbind;
