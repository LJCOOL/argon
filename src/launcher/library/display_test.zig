//! Exercises display behavior and regression cases.

const subject = @import("display.zig");
const cleanDisplayName = subject.cleanDisplayName;
const std = @import("std");

test "basic region strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Super Mario World (USA).sfc");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Super Mario World", result);
}

test "comma-article reorder: The" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Legend of Zelda, The (USA).z64");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("The Legend of Zelda", result);
}

test "multi-region strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Sonic the Hedgehog (USA, Europe).md");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Sonic the Hedgehog", result);
}

test "revision tag strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Street Fighter II (Rev A).sfc");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Street Fighter II", result);
}

test "goodtools bracket strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Tetris [!].gb");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Tetris", result);
}

test "beta dev status strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Mega Man X (Beta).sfc");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Mega Man X", result);
}

test "japan region strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Fire Emblem (Japan).gba");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Fire Emblem", result);
}

test "version tag strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Castlevania (v1.1).nes");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Castlevania", result);
}

test "translation bracket strip" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Donkey Kong Country (USA) [T-En by KingMike].sfc");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("Donkey Kong Country", result);
}

test "comma-article reorder: A" {
    const allocator = std.testing.allocator;
    const result = try cleanDisplayName(allocator, "Game, A (USA).sfc");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("A Game", result);
}
