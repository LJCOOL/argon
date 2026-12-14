const std = @import("std");
const contract = @import("contract.zig");

test "a misspelt member is reported" {
    const Device = struct {
        pub fn read() void {}
        pub fn clsoe() void {}
    };
    try std.testing.expectEqualStrings(" close", comptime contract.missingMembers(Device, &contract.sticks));
}

test "no-op parts satisfy the contract" {
    try std.testing.expectEqualStrings("", comptime contract.missingMembers(@import("common/no_sticks.zig"), &contract.sticks));
    try std.testing.expectEqualStrings("", comptime contract.missingMembers(@import("common/no_shared_screen.zig"), &contract.shared_screen));
}

test "no overclock never maps registers" {
    try std.testing.expectError(error.OpenFailed, @import("common/no_overclock.zig").mapRegisters());
}
