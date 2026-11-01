//! Runs event-driven runner control boundaries.

const contract = @import("control_ops_contract");

/// Fails compilation unless the type provides every control operation returning void.
pub const assertControlOps = contract.assertControlOps;

/// Runs one runner control iteration through injected control operations, given as a type or an instance.
pub fn runSteadyStateControls(ops: anytype, persist: bool) void {
    comptime assertControlOps(if (@TypeOf(ops) == type) ops else @TypeOf(ops));
    ops.consumePendingVolume();
    ops.consumePendingBrightness();
    if (persist) {
        ops.checkVolumePersist();
        ops.checkBrightnessPersist();
    }
}

/// Synchronizes a pending headphone notification exactly once.
pub fn synchronizePendingHeadphone(comptime Ops: type) void {
    if (Ops.pending()) Ops.synchronize();
}
