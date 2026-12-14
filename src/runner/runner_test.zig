//! Exercises runner behavior and regression cases.

const subject = @import("runner.zig");
const control_iteration = subject.TestAccess.control_iteration;
const std = @import("std");

test "quiet runner iterations do not discover controls" {
    const Spy = struct {
        var volume_discovery_reads: u32 = 0;
        var brightness_discovery_reads: u32 = 0;
        var mute_discovery_reads: u32 = 0;
        var volume_persistence_checks: u32 = 0;
        var brightness_persistence_checks: u32 = 0;

        /// Supplies the control operation required by the fixture.
        pub fn consumePendingVolume() void {}
        /// Supplies the control operation required by the fixture.
        pub fn consumePendingBrightness() void {}

        /// Supplies the control operation required by the fixture.
        pub fn checkVolumePersist() void {
            volume_persistence_checks += 1;
        }

        /// Supplies the control operation required by the fixture.
        pub fn checkBrightnessPersist() void {
            brightness_persistence_checks += 1;
        }
    };

    for (0..120) |_| control_iteration.runSteadyStateControls(Spy, true);
    try std.testing.expectEqual(@as(u32, 0), Spy.volume_discovery_reads);
    try std.testing.expectEqual(@as(u32, 0), Spy.brightness_discovery_reads);
    try std.testing.expectEqual(@as(u32, 0), Spy.mute_discovery_reads);
    try std.testing.expectEqual(@as(u32, 120), Spy.volume_persistence_checks);
    try std.testing.expectEqual(@as(u32, 120), Spy.brightness_persistence_checks);
}

test "pending runner notification synchronizes before the next iteration" {
    const Spy = struct {
        var pending_now = true;
        var synchronize_calls: u32 = 0;

        /// Supplies the control operation required by the fixture.
        pub fn pending() bool {
            return pending_now;
        }

        /// Supplies the control operation required by the fixture.
        pub fn synchronize() void {
            synchronize_calls += 1;
            pending_now = false;
        }
    };

    control_iteration.synchronizePendingHeadphone(Spy);
    try std.testing.expectEqual(@as(u32, 1), Spy.synchronize_calls);
    control_iteration.synchronizePendingHeadphone(Spy);
    try std.testing.expectEqual(@as(u32, 1), Spy.synchronize_calls);
}

test "input init failure refuses launch with a launcher message" {
    const Failing = struct {
        /// Fails like an unopenable input device.
        pub fn init(_: *subject.TestAccess.InputState, _: subject.TestAccess.InputMode) !void {
            return error.InputOpenFailed;
        }
    };
    const Working = struct {
        /// Succeeds without touching hardware.
        pub fn init(_: *subject.TestAccess.InputState, _: subject.TestAccess.InputMode) !void {}
    };
    var state: subject.TestAccess.InputState = .{};
    const message = subject.TestAccess.startInput(Failing, &state, .{});
    try std.testing.expect(message != null);
    try std.testing.expect(subject.TestAccess.startInput(Working, &state, .{}) == null);
}

test "dsperate frame skipping keeps video on while recording" {
    const intent = subject.TestAccess.steadyCoreAvIntent;
    try std.testing.expectEqual(subject.TestAccess.AvIntent.suppress_video, intent(true, true, false));
    try std.testing.expectEqual(subject.TestAccess.AvIntent.normal, intent(true, true, true));
    try std.testing.expectEqual(subject.TestAccess.AvIntent.normal, intent(false, true, false));
    try std.testing.expectEqual(subject.TestAccess.AvIntent.normal, intent(true, false, false));
}

test "frame skipping never starts while recording" {
    const startsSkip = subject.TestAccess.startsSkip;
    try std.testing.expect(startsSkip(20, 16, false, false));
    try std.testing.expect(!startsSkip(20, 16, false, true));
    try std.testing.expect(!startsSkip(20, 16, true, false));
    try std.testing.expect(!startsSkip(10, 16, false, false));
}

const FakeCheats = struct {
    startup: u32 = 0,
    adopted: ?[]const u8 = null,

    pub fn applyStartup(self: *FakeCheats) void {
        self.startup += 1;
    }

    pub fn adoptFromSidecar(self: *FakeCheats, state_path: [:0]const u8) void {
        self.adopted = state_path;
    }
};

test "cheats adopt the autoloaded state's sidecar" {
    var fake: FakeCheats = .{};
    subject.TestAccess.startCheats(FakeCheats, &fake, true, "/saves/auto.state");
    try std.testing.expectEqualStrings("/saves/auto.state", fake.adopted.?);
    try std.testing.expectEqual(@as(u32, 0), fake.startup);
}

test "cheats apply the persisted set without an autoload" {
    var fake: FakeCheats = .{};
    subject.TestAccess.startCheats(FakeCheats, &fake, false, "/saves/auto.state");
    try std.testing.expectEqual(@as(?[]const u8, null), fake.adopted);
    try std.testing.expectEqual(@as(u32, 1), fake.startup);
}
