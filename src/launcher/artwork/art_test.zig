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

test "playlist artwork resolves beside its bundle before inside it" {
    var buf: [256]u8 = undefined;
    const path = "/Roms/PS1/Crash Bandicoot/Disc Collection.m3u";
    const expected = [_][]const u8{
        "/Roms/PS1/Imgs/Crash Bandicoot.png",
        "/Roms/PS1/Crash Bandicoot.png",
        "/Roms/PS1/Crash Bandicoot/Imgs/Disc Collection.png",
        "/Roms/PS1/Crash Bandicoot/Disc Collection.png",
    };
    for (expected, 0..) |want, index| {
        try std.testing.expectEqualStrings(want, subject.TestAccess.artCandidate(&buf, path, index).?);
    }
    try std.testing.expectEqual(null, subject.TestAccess.artCandidate(&buf, path, expected.len));
}

test "plain rom artwork resolves inside its directory" {
    var buf: [256]u8 = undefined;
    const path = "/Roms/GB/Tetris.gb";
    try std.testing.expectEqualStrings("/Roms/GB/Imgs/Tetris.png", subject.TestAccess.artCandidate(&buf, path, 0).?);
    try std.testing.expectEqualStrings("/Roms/GB/Tetris.png", subject.TestAccess.artCandidate(&buf, path, 1).?);
    try std.testing.expectEqual(null, subject.TestAccess.artCandidate(&buf, path, 2));
}
