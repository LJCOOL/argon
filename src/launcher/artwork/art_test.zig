//! Exercises art behavior and regression cases.

const subject = @import("art.zig");
const scaleImageContained = subject.scaleImageContained;
const std = @import("std");

test "contained artwork keeps square image square inside portrait source" {
    var pixels = [_]u8{255} ** (2 * 2 * 4);
    const output = try scaleImageContained(std.testing.allocator, &pixels, 2, 2, 2, 4);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqual(@as(usize, 32), output.len);
    try std.testing.expectEqual(@as(u8, 0), output[3]);
    try std.testing.expectEqual(@as(u8, 255), output[11]);
    try std.testing.expectEqual(@as(u8, 255), output[19]);
    try std.testing.expectEqual(@as(u8, 0), output[27]);
}
