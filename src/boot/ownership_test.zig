//! Tests startup completion validation.
const std = @import("std");
const ownership = @import("ownership.zig");

test "completion_roundtrip" {
    for ([_]u8{ 0, 1, 75, 130, 129, 143 }) |status| {
        var buffer: [64]u8 = undefined;
        const text = try ownership.encode(.{ .began = true, .status = status }, &buffer);
        const result = try ownership.decode(text);
        try std.testing.expect(result.began);
        try std.testing.expectEqual(status, result.status);
    }
    const result = try ownership.decode("1 0 1\n");
    try std.testing.expect(!result.began);
    try std.testing.expectEqual(@as(u8, 1), result.status);
}

test "malformed_completion_rejected" {
    for ([_][]const u8{ "", "1", "2 1 0\n", "1 2 0\n", "1 1 256\n", "1 1 0 junk\n", "1 1 -1\n" }) |text| {
        try std.testing.expectError(error.InvalidCompletion, ownership.decode(text));
    }
}
