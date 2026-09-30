//! Normalizes ROM filenames for display.

const std = @import("std");

/// Returns owned names without filename metadata.
pub fn cleanDisplayName(allocator: std.mem.Allocator, raw_name: []const u8) ![]u8 {
    const no_ext = blk: {
        if (std.mem.lastIndexOfScalar(u8, raw_name, '.')) |dot| {
            break :blk raw_name[0..dot];
        }
        break :blk raw_name;
    };

    var after_parens: std.ArrayList(u8) = .empty;
    defer after_parens.deinit(allocator);
    try stripParenTags(allocator, no_ext, &after_parens);

    var after_brackets: std.ArrayList(u8) = .empty;
    defer after_brackets.deinit(allocator);
    try stripBracketTags(allocator, after_parens.items, &after_brackets);

    var after_article: std.ArrayList(u8) = .empty;
    defer after_article.deinit(allocator);
    try reorderArticle(allocator, after_brackets.items, &after_article);

    const trimmed = std.mem.trim(u8, after_article.items, " ");
    return allocator.dupe(u8, trimmed);
}

fn stripParenTags(allocator: std.mem.Allocator, input: []const u8, out: *std.ArrayList(u8)) !void {
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '(') {
            const close = std.mem.indexOfScalarPos(u8, input, i + 1, ')') orelse {
                try out.appendSlice(allocator, input[i..]);
                return;
            };
            const inner = input[i + 1 .. close];
            if (isRecognizedParenTag(inner)) {
                i = close + 1;
            } else {
                try out.appendSlice(allocator, input[i .. close + 1]);
                i = close + 1;
            }
        } else {
            try out.append(allocator, input[i]);
            i += 1;
        }
    }
}

fn isRecognizedParenTag(inner: []const u8) bool {
    const trimmed = std.mem.trim(u8, inner, " \t");

    if (isRegionList(trimmed)) return true;

    if (std.ascii.startsWithIgnoreCase(trimmed, "Rev ") and trimmed.len > 4) return true;

    if (trimmed.len >= 2 and (trimmed[0] == 'v' or trimmed[0] == 'V') and std.ascii.isDigit(trimmed[1])) return true;

    if (std.ascii.eqlIgnoreCase(trimmed, "Beta")) return true;
    if (std.ascii.eqlIgnoreCase(trimmed, "Proto")) return true;
    if (std.ascii.eqlIgnoreCase(trimmed, "Prototype")) return true;
    if (std.ascii.eqlIgnoreCase(trimmed, "Demo")) return true;
    if (std.ascii.eqlIgnoreCase(trimmed, "Sample")) return true;

    return false;
}

fn isRegionList(s: []const u8) bool {
    var parts = std.mem.splitSequence(u8, s, ", ");
    var has_part = false;
    while (parts.next()) |part| {
        if (!isRegion(part)) return false;
        has_part = true;
    }
    return has_part;
}

fn isRegion(s: []const u8) bool {
    const regions = [_][]const u8{
        "USA",    "Europe",  "Japan",     "World",  "Korea",  "Australia",
        "Brazil", "Germany", "France",    "Italy",  "Spain",  "Netherlands",
        "China",  "Taiwan",  "Hong Kong", "Sweden", "Canada",
    };
    for (regions) |r| {
        if (std.ascii.eqlIgnoreCase(s, r)) return true;
    }
    return false;
}

fn stripBracketTags(allocator: std.mem.Allocator, input: []const u8, out: *std.ArrayList(u8)) !void {
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '[') {
            const close = std.mem.indexOfScalarPos(u8, input, i + 1, ']') orelse {
                try out.appendSlice(allocator, input[i..]);
                return;
            };

            i = close + 1;
        } else {
            try out.append(allocator, input[i]);
            i += 1;
        }
    }
}

fn reorderArticle(allocator: std.mem.Allocator, input: []const u8, out: *std.ArrayList(u8)) !void {
    const trimmed = std.mem.trimEnd(u8, input, " ");

    if (std.mem.endsWith(u8, trimmed, ", The")) {
        const base = trimmed[0 .. trimmed.len - ", The".len];
        try out.appendSlice(allocator, "The ");
        try out.appendSlice(allocator, std.mem.trimEnd(u8, base, " "));
    } else if (std.mem.endsWith(u8, trimmed, ", An")) {
        const base = trimmed[0 .. trimmed.len - ", An".len];
        try out.appendSlice(allocator, "An ");
        try out.appendSlice(allocator, std.mem.trimEnd(u8, base, " "));
    } else if (std.mem.endsWith(u8, trimmed, ", A")) {
        const base = trimmed[0 .. trimmed.len - ", A".len];
        try out.appendSlice(allocator, "A ");
        try out.appendSlice(allocator, std.mem.trimEnd(u8, base, " "));
    } else {
        try out.appendSlice(allocator, trimmed);
    }
}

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
