//! Coordinates the one-frame settings snapshot transition.

/// Reports the result of one settings-open snapshot attempt.
pub const Outcome = enum {
    /// No settings-open edge requested core work.
    not_requested,
    /// One core frame produced a valid snapshot.
    ready,
    /// One core frame returned without a valid snapshot.
    failed,
};

/// Runs one requested core frame and reports whether its snapshot is ready.
pub fn runOneFrame(requested: bool, ops: anytype) Outcome {
    if (!requested) return .not_requested;
    ops.request();
    ops.runCore();
    if (ops.ready()) return .ready;
    ops.cancel();
    return .failed;
}

/// Returns whether a completed transition may activate the settings card.
pub fn shouldOpen(outcome: Outcome) bool {
    return outcome == .ready;
}
