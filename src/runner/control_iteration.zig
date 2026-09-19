//! Runs event-driven runner control boundaries.

const std = @import("std");
const backend = @import("backend");
const tmpfs = @import("tmpfs");
const vol_brt = @import("vol_brt");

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

test "quiet iterations leave discovery counters at zero while checking persistence" {
    backend.reset();
    tmpfs.control_discovery_reads = 0;
    vol_brt.vol_pending_write = false;
    vol_brt.br_pending_write = false;
    const TestOps = struct {
        fn consumePendingVolume() void {}
        fn consumePendingBrightness() void {}
        fn checkVolumePersist() void { vol_brt.checkVolumePersist(); }
        fn checkBrightnessPersist() void { vol_brt.checkBrightnessPersist(); }
    };

    for (0..120) |_| runSteadyStateControls(TestOps, true);
    try std.testing.expectEqual(@as(u32, 0), tmpfs.control_discovery_reads);
    try std.testing.expectEqual(@as(u32, 0), backend.volume.discovery_writes);
    try std.testing.expectEqual(@as(u32, 0), backend.brightness.discovery_writes);
    try std.testing.expectEqual(@as(u32, 0), backend.audio.discovery_writes);
    try std.testing.expectEqual(@as(u32, 0), backend.volume.persistence_writes);
    try std.testing.expectEqual(@as(u32, 0), backend.brightness.persistence_writes);
}

test "pending notification is consumed before the next iteration" {
    const Spy = struct {
        var pending_now = true;
        var synchronizations: u32 = 0;
        fn pending() bool { return pending_now; }
        fn synchronize() void {
            synchronizations += 1;
            pending_now = false;
        }
    };

    synchronizePendingHeadphone(Spy);
    try @import("std").testing.expectEqual(@as(u32, 1), Spy.synchronizations);
    synchronizePendingHeadphone(Spy);
    try @import("std").testing.expectEqual(@as(u32, 1), Spy.synchronizations);
}

test "delayed persistence writes through the real test backend" {
    backend.reset();
    vol_brt.br_level = 7;
    vol_brt.br_pending_write = true;
    vol_brt.br_last_change_ns = vol_brt.currentMonoNs() - 500_000_000;
    const TestOps = struct {
        fn consumePendingVolume() void {}
        fn consumePendingBrightness() void {}
        fn checkVolumePersist() void { vol_brt.checkVolumePersist(); }
        fn checkBrightnessPersist() void { vol_brt.checkBrightnessPersist(); }
    };
    runSteadyStateControls(TestOps, true);
    try std.testing.expectEqual(@as(u32, 1), backend.brightness.persistence_writes);
}
