//! Exercises charging screen behavior and regression cases.

const subject = @import("charging_screen.zig");
const RunResult = subject.RunResult;
const chargingPoweroffResult = subject.TestAccess.chargingPoweroffResult;
const std = @import("std");

test "charging worker completion becomes a waitable result" {
    try std.testing.expectEqual(RunResult.poweroff_requested, chargingPoweroffResult(.poweroff_started).?);
    try std.testing.expect(chargingPoweroffResult(.running) == null);
}
