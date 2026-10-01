//! Runs event-driven runner control boundaries.

/// Runs one runner control iteration through injected control operations.
pub fn runSteadyStateControls(comptime Ops: type, persist: bool) void {
    Ops.consumePendingVolume();
    Ops.consumePendingBrightness();
    if (persist) {
        Ops.checkVolumePersist();
        Ops.checkBrightnessPersist();
    }
}

/// Synchronizes a pending headphone notification exactly once.
pub fn synchronizePendingHeadphone(comptime Ops: type) void {
    if (Ops.pending()) Ops.synchronize();
}
