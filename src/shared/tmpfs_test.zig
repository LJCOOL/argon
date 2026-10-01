//! Exercises tmpfs behavior and regression cases.

const subject = @import("tmpfs.zig");
const parseMuteValue = subject.TestAccess.parseMuteValue;
const std = @import("std");

test "strict mute parsing accepts only zero and one" {
    try std.testing.expectEqual(false, try parseMuteValue("0"));
    try std.testing.expectEqual(true, try parseMuteValue("1"));
    try std.testing.expectError(error.InvalidValue, parseMuteValue("2"));
    try std.testing.expectError(error.InvalidValue, parseMuteValue(""));
}
