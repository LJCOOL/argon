//! Exercises control iteration behavior and regression cases.

const subject = @import("control_iteration.zig");
const runSteadyStateControls = subject.runSteadyStateControls;
const synchronizePendingHeadphone = subject.synchronizePendingHeadphone;

const std = @import("std");

const backend = @import("backend");

const tmpfs = @import("tmpfs");

const vol_brt = @import("vol_brt");

test "quiet iterations leave discovery counters at zero while checking persistence" {
    backend.reset();
    tmpfs.control_discovery_reads = 0;
    vol_brt.vol_pending_write = false;
    vol_brt.br_pending_write = false;
    const TestOps = struct {
        /// Supplies the control operation required by the fixture.
        pub fn consumePendingVolume() void {}
        /// Supplies the control operation required by the fixture.
        pub fn consumePendingBrightness() void {}
        /// Supplies the control operation required by the fixture.
        pub fn checkVolumePersist() void {
            vol_brt.checkVolumePersist();
        }
        /// Supplies the control operation required by the fixture.
        pub fn checkBrightnessPersist() void {
            vol_brt.checkBrightnessPersist();
        }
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
        /// Supplies the control operation required by the fixture.
        pub fn pending() bool {
            return pending_now;
        }
        /// Supplies the control operation required by the fixture.
        pub fn synchronize() void {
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
        /// Supplies the control operation required by the fixture.
        pub fn consumePendingVolume() void {}
        /// Supplies the control operation required by the fixture.
        pub fn consumePendingBrightness() void {}
        /// Supplies the control operation required by the fixture.
        pub fn checkVolumePersist() void {
            vol_brt.checkVolumePersist();
        }
        /// Supplies the control operation required by the fixture.
        pub fn checkBrightnessPersist() void {
            vol_brt.checkBrightnessPersist();
        }
    };
    runSteadyStateControls(TestOps, true);
    try std.testing.expectEqual(@as(u32, 1), backend.brightness.persistence_writes);
}

test "assertControlOps accepts complete ops" {
    const Stub = struct {
        var calls: u32 = 0;
        /// Counts the call made by the fixture.
        pub fn consumePendingVolume() void {
            calls += 1;
        }
        /// Counts the call made by the fixture.
        pub fn consumePendingBrightness() void {
            calls += 1;
        }
        /// Counts the call made by the fixture.
        pub fn checkVolumePersist() void {
            calls += 1;
        }
        /// Counts the call made by the fixture.
        pub fn checkBrightnessPersist() void {
            calls += 1;
        }
    };
    comptime subject.assertControlOps(Stub);
    runSteadyStateControls(Stub, true);
    try std.testing.expectEqual(@as(u32, 4), Stub.calls);
}

test "assertControlOps accepts instance methods taking self" {
    const Inst = struct {
        n: u8 = 0,
        /// Supplies the control operation required by the fixture.
        pub fn consumePendingVolume(_: @This()) void {}
        /// Supplies the control operation required by the fixture.
        pub fn consumePendingBrightness(_: @This()) void {}
        /// Supplies the control operation required by the fixture.
        pub fn checkVolumePersist(_: @This()) void {}
        /// Supplies the control operation required by the fixture.
        pub fn checkBrightnessPersist(_: @This()) void {}
    };
    comptime subject.assertControlOps(Inst);
    runSteadyStateControls(Inst{}, true);
}
