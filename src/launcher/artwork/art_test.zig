//! Exercises art behavior and regression cases.

const subject = @import("art");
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

test "scaled artwork is stored in panel order" {
    // Logical 2x1 image: left red, right blue.
    var pixels = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255 };
    inline for ([_]subject.TestAccess.PanelOrientation{ .rotated_180, .upright }) |panel| {
        const output = try subject.TestAccess.scaleImageFor(panel, std.testing.allocator, &pixels, 2, 1, 2, 1);
        defer std.testing.allocator.free(output);
        const red_at: usize = if (panel == .rotated_180) 4 else 0;
        try std.testing.expectEqual(@as(u8, 255), output[red_at]);
        try std.testing.expectEqual(@as(u8, 0), output[red_at + 2]);
        try std.testing.expectEqual(@as(u8, 255), output[4 - red_at + 2]);
    }
}
