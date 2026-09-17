//! Parses configuration with allocator pairing.

const std = @import("std");

/// Stores one allocated core option pair.
pub const CoreOption = struct { key: []u8, value: []u8 };

/// Stores theme colors with fallback defaults.
pub const ThemeResult = struct {
    /// Stores the background ARGB color.
    background: u32 = 0xff12101a,
    /// Stores the foreground ARGB color.
    foreground: u32 = 0xffc5a8ff,
    /// Stores the accent ARGB color.
    accent: u32 = 0xffe14b58,
};

/// Stores allocated system values.
pub const ParseResult = struct {
    /// Stores the optional system display name.
    name: ?[]u8,
    /// Stores the optional libretro core name.
    core: ?[]u8,
    /// Stores supported ROM extensions.
    extensions: [][]u8,
    /// Stores the optional aspect-ratio setting.
    aspect_ratio: ?[]u8 = null,
    /// Stores the optional scaling-mode setting.
    scale_mode: ?[]u8 = null,
    /// Stores the base width in pixels.
    base_w: u32 = 0,
    /// Stores the base height in pixels.
    base_h: u32 = 0,
    /// Stores overlays used in fit mode.
    overlays_fit: [][]u8 = &.{},
    /// Stores overlays used in integer mode.
    overlays_integer: [][]u8 = &.{},
    /// Stores allocated core options.
    core_options: []CoreOption = &.{},
    /// Reports whether BIOS files are required.
    requires_bios: bool = false,
    /// Reports whether L2 can control touch input for the system.
    touch_controls: bool = false,
};

/// Parses content and returns allocated fields.
pub fn parse(allocator: std.mem.Allocator, content: []const u8) !ParseResult {
    var result = ParseResult{
        .name = null,
        .core = null,
        .extensions = &.{},
    };

    var extensions_list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (extensions_list.items) |ext| allocator.free(ext);
        extensions_list.deinit(allocator);
    }

    var overlays_fit_list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (overlays_fit_list.items) |path| allocator.free(path);
        overlays_fit_list.deinit(allocator);
    }

    var overlays_integer_list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (overlays_integer_list.items) |path| allocator.free(path);
        overlays_integer_list.deinit(allocator);
    }

    var core_options_list: std.ArrayList(CoreOption) = .empty;
    errdefer {
        for (core_options_list.items) |co| {
            allocator.free(co.key);
            allocator.free(co.value);
        }
        core_options_list.deinit(allocator);
    }

    var inside_overlays: bool = false;
    var inside_core_options: bool = false;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");

        if (line.len == 0 or line[0] == '#') continue;

        if (line[0] == '[') {
            if (std.mem.eql(u8, line, "[overlays]")) {
                inside_overlays = true;
                inside_core_options = false;
            } else if (std.mem.eql(u8, line, "[core_options]")) {
                inside_core_options = true;
                inside_overlays = false;
            } else {
                inside_overlays = false;
                inside_core_options = false;
            }
            continue;
        }

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq_idx], " \t");
        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");

        if (inside_overlays) {
            if (key.len == 0) continue;
            if (std.mem.eql(u8, key, "fit")) {
                try parseStringArray(allocator, val_raw, &overlays_fit_list);
            } else if (std.mem.eql(u8, key, "integer")) {
                try parseStringArray(allocator, val_raw, &overlays_integer_list);
            }
        } else if (inside_core_options) {
            if (key.len == 0) continue;
            const value = try parseString(allocator, val_raw) orelse continue;
            errdefer allocator.free(value);
            const duped_key = try allocator.dupe(u8, key);
            errdefer allocator.free(duped_key);
            try core_options_list.append(allocator, CoreOption{ .key = duped_key, .value = value });
        } else {
            if (std.mem.eql(u8, key, "name")) {
                if (result.name) |old| allocator.free(old);
                result.name = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "core")) {
                if (result.core) |old| allocator.free(old);
                result.core = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "extensions")) {
                for (extensions_list.items) |ext| allocator.free(ext);
                extensions_list.items.len = 0;
                try parseStringArray(allocator, val_raw, &extensions_list);
            } else if (std.mem.eql(u8, key, "aspect_ratio")) {
                if (result.aspect_ratio) |old| allocator.free(old);
                result.aspect_ratio = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "scale_mode")) {
                if (result.scale_mode) |old| allocator.free(old);
                result.scale_mode = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "requires_bios")) {
                result.requires_bios = std.mem.eql(u8, std.mem.trim(u8, val_raw, " \t"), "true");
            } else if (std.mem.eql(u8, key, "touch_controls")) {
                result.touch_controls = std.mem.eql(u8, std.mem.trim(u8, val_raw, " \t"), "true");
            } else if (std.mem.eql(u8, key, "base_w")) {
                const trimmed = stripQuotes(val_raw);
                result.base_w = std.fmt.parseInt(u32, trimmed, 10) catch 0;
            } else if (std.mem.eql(u8, key, "base_h")) {
                const trimmed = stripQuotes(val_raw);
                result.base_h = std.fmt.parseInt(u32, trimmed, 10) catch 0;
            }
        }
    }

    result.extensions = try extensions_list.toOwnedSlice(allocator);
    result.overlays_fit = try overlays_fit_list.toOwnedSlice(allocator);
    result.overlays_integer = try overlays_integer_list.toOwnedSlice(allocator);
    result.core_options = try core_options_list.toOwnedSlice(allocator);
    return result;
}

/// Frees `parse` fields with its allocator.
pub fn freeParseResult(allocator: std.mem.Allocator, result: ParseResult) void {
    if (result.name) |n| allocator.free(n);
    if (result.core) |c| allocator.free(c);
    for (result.extensions) |ext| allocator.free(ext);
    allocator.free(result.extensions);
    if (result.aspect_ratio) |ar| allocator.free(ar);
    if (result.scale_mode) |sm| allocator.free(sm);
    for (result.overlays_fit) |path| allocator.free(path);
    allocator.free(result.overlays_fit);
    for (result.overlays_integer) |path| allocator.free(path);
    allocator.free(result.overlays_integer);
    for (result.core_options) |co| {
        allocator.free(co.key);
        allocator.free(co.value);
    }
    allocator.free(result.core_options);
}

/// Parses colors; retains defaults when invalid.
pub fn parseTheme(content: []const u8) ThemeResult {
    var result = ThemeResult{};
    var got_accent = false;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");

        if (line.len == 0 or line[0] == '#' or line[0] == '[') continue;

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq_idx], " \t");
        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");

        if (std.mem.eql(u8, key, "background")) {
            if (parseHexColour(val_raw)) |c| result.background = c;
        } else if (std.mem.eql(u8, key, "foreground")) {
            if (parseHexColour(val_raw)) |c| result.foreground = c;
        } else if (std.mem.eql(u8, key, "accent")) {
            if (parseHexColour(val_raw)) |c| {
                result.accent = c;
                got_accent = true;
            }
        }
    }

    if (!got_accent) result.accent = result.foreground;
    return result;
}

/// Stores one allocated theme.
pub const Theme = struct {
    /// Stores the allocated theme name.
    name: []u8,
    /// Stores the background ARGB color.
    background: u32,
    /// Stores the foreground ARGB color.
    foreground: u32,
    /// Stores the accent ARGB color.
    accent: u32 = 0,
};

/// Parses theme blocks into a slice.
pub fn parseThemesArray(allocator: std.mem.Allocator, content: []const u8) ![]Theme {
    var themes: std.ArrayList(Theme) = .empty;
    errdefer {
        for (themes.items) |t| allocator.free(t.name);
        themes.deinit(allocator);
    }

    var lines = std.mem.splitScalar(u8, content, '\n');
    var current_name: ?[]u8 = null;
    var current_bg: u32 = 0;
    var current_fg: u32 = 0;
    var current_accent: u32 = 0;
    var in_block = false;
    var got_bg = false;
    var got_fg = false;
    var got_accent = false;

    const flush = struct {
        fn flush(
            p_alloc: std.mem.Allocator,
            p_list: *std.ArrayList(Theme),
            p_name: *?[]u8,
            p_bg: *u32,
            p_fg: *u32,
            p_accent: *u32,
            p_got_accent: *bool,
            p_in_block: *bool,
        ) !void {
            if (!p_in_block.*) return;
            const n = p_name.* orelse "";
            try p_list.append(p_alloc, Theme{
                .name = try p_alloc.dupe(u8, n),
                .background = p_bg.*,
                .foreground = p_fg.*,
                .accent = if (p_got_accent.*) p_accent.* else p_fg.*,
            });

            if (p_name.*) |old| {
                if (old.len > 0) p_alloc.free(old);
            }
            p_name.* = null;
            p_bg.* = 0;
            p_fg.* = 0;
            p_accent.* = 0;
            p_got_accent.* = false;
            p_in_block.* = false;
        }
    }.flush;

    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;

        if (std.mem.eql(u8, line, "[[theme]]")) {
            try flush(allocator, &themes, &current_name, &current_bg, &current_fg, &current_accent, &got_accent, &in_block);
            in_block = true;
            got_bg = false;
            got_fg = false;
            got_accent = false;
            continue;
        }

        if (!in_block) continue;

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq_idx], " \t");
        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");

        if (std.mem.eql(u8, key, "name")) {
            if (current_name) |old| allocator.free(old);
            current_name = try parseString(allocator, val_raw);
        } else if (std.mem.eql(u8, key, "background")) {
            if (parseHexColour(val_raw)) |c| {
                current_bg = c;
                got_bg = true;
            }
        } else if (std.mem.eql(u8, key, "foreground")) {
            if (parseHexColour(val_raw)) |c| {
                current_fg = c;
                got_fg = true;
            }
        } else if (std.mem.eql(u8, key, "accent")) {
            if (parseHexColour(val_raw)) |c| {
                current_accent = c;
                got_accent = true;
            }
        }
    }

    try flush(allocator, &themes, &current_name, &current_bg, &current_fg, &current_accent, &got_accent, &in_block);

    return themes.toOwnedSlice(allocator);
}

/// Frees themes from `parseThemesArray`.
pub fn freeThemes(allocator: std.mem.Allocator, themes: []Theme) void {
    for (themes) |t| allocator.free(t.name);
    allocator.free(themes);
}

/// Returns the first theme setting.
pub fn parseSettings(content: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == '[') continue;

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (!std.mem.eql(u8, key, "theme")) continue;

        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");
        const unquoted = stripQuotes(val_raw);
        if (unquoted.len > 0) return unquoted;
        return null;
    }
    return null;
}

/// Returns a borrowed top-level string setting, or null when absent or empty.
pub fn parseStringSetting(content: []const u8, key: []const u8) ?[]const u8 {
    var inside_section = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            inside_section = true;
            continue;
        }
        if (inside_section) continue;
        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (!std.mem.eql(u8, existing_key, key)) continue;
        const value = stripQuotes(std.mem.trim(u8, line[eq_idx + 1 ..], " \t"));
        return if (value.len == 0) null else value;
    }
    return null;
}

fn stripQuotes(val: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, val, " \t\r");
    if (trimmed.len >= 2 and trimmed[0] == '"' and trimmed[trimmed.len - 1] == '"') {
        return trimmed[1 .. trimmed.len - 1];
    }
    return trimmed;
}

/// Parses a top-level boolean.
pub fn parseBoolSetting(content: []const u8, key: []const u8) ?bool {
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == '[') continue;

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (!std.mem.eql(u8, existing_key, key)) continue;

        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");
        return std.mem.eql(u8, stripQuotes(val_raw), "true");
    }
    return null;
}

/// Returns an unquoted section value.
pub fn parseSectionString(content: []const u8, section: []const u8, key: []const u8) ?[]const u8 {
    var in_section = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;

        if (line[0] == '[' and line[line.len - 1] == ']') {
            const section_name = line[1 .. line.len - 1];
            in_section = std.mem.eql(u8, section_name, section);
            continue;
        }

        if (!in_section) continue;

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (!std.mem.eql(u8, existing_key, key)) continue;

        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");
        const unquoted = stripQuotes(val_raw);
        if (unquoted.len > 0) return unquoted;
        return null;
    }
    return null;
}

/// Parses a section boolean.
pub fn parseSectionBool(content: []const u8, section: []const u8, key: []const u8) ?bool {
    var in_section = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;

        if (line[0] == '[' and line[line.len - 1] == ']') {
            const section_name = line[1 .. line.len - 1];
            in_section = std.mem.eql(u8, section_name, section);
            continue;
        }

        if (!in_section) continue;

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (!std.mem.eql(u8, existing_key, key)) continue;

        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");
        return std.mem.eql(u8, stripQuotes(val_raw), "true");
    }
    return null;
}

fn parseHexColour(val: []const u8) ?u32 {
    const trimmed = std.mem.trim(u8, val, " \t");

    const s = if (trimmed.len >= 2 and trimmed[0] == '"' and trimmed[trimmed.len - 1] == '"')
        trimmed[1 .. trimmed.len - 1]
    else
        trimmed;

    if (s.len != 7 or s[0] != '#') return null;
    const r = std.fmt.parseInt(u8, s[1..3], 16) catch return null;
    const g = std.fmt.parseInt(u8, s[3..5], 16) catch return null;
    const b = std.fmt.parseInt(u8, s[5..7], 16) catch return null;

    return (@as(u32, 0xff) << 24) | (@as(u32, r) << 16) | (@as(u32, g) << 8) | @as(u32, b);
}

fn parseString(allocator: std.mem.Allocator, val: []const u8) !?[]u8 {
    const trimmed = std.mem.trim(u8, val, " \t");
    if (trimmed.len < 2) return null;
    if (trimmed[0] != '"') return null;

    const close = std.mem.indexOfScalar(u8, trimmed[1..], '"') orelse return null;
    const inner = trimmed[1 .. 1 + close];
    return try allocator.dupe(u8, inner);
}

fn parseStringArray(allocator: std.mem.Allocator, val: []const u8, list: *std.ArrayList([]u8)) !void {
    const trimmed = std.mem.trim(u8, val, " \t");
    if (trimmed.len == 0 or trimmed[0] != '[') return;

    const close_bracket = std.mem.indexOfScalar(u8, trimmed, ']') orelse return;
    const inner = trimmed[1..close_bracket];

    var parts = std.mem.splitScalar(u8, inner, ',');
    while (parts.next()) |part| {
        const elem = std.mem.trim(u8, part, " \t");
        if (elem.len < 2) continue;
        if (elem[0] != '"') continue;
        const close_q = std.mem.indexOfScalar(u8, elem[1..], '"') orelse continue;
        const s = elem[1 .. 1 + close_q];
        if (s.len == 0) continue;
        const duped = try allocator.dupe(u8, s);
        errdefer allocator.free(duped);
        try list.append(allocator, duped);
    }
}

test "parse basic system.toml" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Game Boy Advance"
        \\core = "gpSP"
        \\extensions = [".gba"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("Game Boy Advance", result.name.?);
    try std.testing.expect(result.core != null);
    try std.testing.expectEqualStrings("gpSP", result.core.?);
    try std.testing.expectEqual(@as(usize, 1), result.extensions.len);
    try std.testing.expectEqualStrings(".gba", result.extensions[0]);
}

test "parse ignores unknown fields" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Game Boy Advance"
        \\unknown_key = "some_value"
        \\extensions = [".gba"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("Game Boy Advance", result.name.?);
    try std.testing.expectEqual(@as(usize, 1), result.extensions.len);
}

test "parse multi-element array" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Game Boy"
        \\extensions = [".gb", ".gbc"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 2), result.extensions.len);
    try std.testing.expectEqualStrings(".gb", result.extensions[0]);
    try std.testing.expectEqualStrings(".gbc", result.extensions[1]);
}

test "parse empty extensions" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Tools"
        \\extensions = []
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.extensions.len);
}

test "parse aspect_ratio" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\aspect_ratio = "4:3"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.aspect_ratio != null);
    try std.testing.expectEqualStrings("4:3", result.aspect_ratio.?);
}

test "parse overlays section" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays]
        \\fit = ["bezels/fit.png"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse overlays section multiple entries" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\aspect_ratio = "4:3"
        \\[overlays]
        \\fit = ["bezels/fit.png"]
        \\integer = ["bezels/int.png"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqualStrings("4:3", result.aspect_ratio.?);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_integer.len);
    try std.testing.expectEqualStrings("bezels/int.png", result.overlays_integer[0]);
}

test "parse overlays unknown keys silently ignored" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays]
        \\unknown_key = ["ignored.png"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse overlays multiple paths per key" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays]
        \\fit = ["primary.png", "fallback.png"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 2), result.overlays_fit.len);
    try std.testing.expectEqualStrings("primary.png", result.overlays_fit[0]);
    try std.testing.expectEqualStrings("fallback.png", result.overlays_fit[1]);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse overlays empty section" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse core_options section" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "SNES"
        \\[core_options]
        \\snes9x_2005_overclock_cycles = "compatible"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 1), result.core_options.len);
    try std.testing.expectEqualStrings("snes9x_2005_overclock_cycles", result.core_options[0].key);
    try std.testing.expectEqualStrings("compatible", result.core_options[0].value);
}

test "parse core_options and overlays sections independent" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "SNES"
        \\[overlays]
        \\fit = ["bezels/fit.png"]
        \\[core_options]
        \\snes9x_2005_overclock_cycles = "compatible"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 1), result.core_options.len);
    try std.testing.expectEqualStrings("snes9x_2005_overclock_cycles", result.core_options[0].key);
    try std.testing.expectEqualStrings("compatible", result.core_options[0].value);
}

test "parse no core_options section yields empty slice" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\core = "gpSP"
        \\extensions = [".gba"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.core_options.len);
}

test "parseTheme defaults" {
    const result = parseTheme("");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.foreground);
    try expectThemeAccent(result, 0xffc5a8ff);
}

test "parseStringSetting reads a top-level string key" {
    try std.testing.expectEqualStrings("playstation", parseStringSetting("button_layout = \"playstation\"", "button_layout").?);
}

test "parseStringSetting strips quotes and skips comments" {
    const content = "# button_layout = \"nintendo\"\n\nbutton_layout = \"playstation\"";
    try std.testing.expectEqualStrings("playstation", parseStringSetting(content, "button_layout").?);
}

test "parseStringSetting returns null for missing or empty keys" {
    try std.testing.expect(parseStringSetting("theme = \"dark\"", "button_layout") == null);
    try std.testing.expect(parseStringSetting("button_layout = \"\"", "button_layout") == null);
}

test "parseStringSetting ignores values inside sections" {
    const content = "[settings]\nbutton_layout = \"playstation\"";
    try std.testing.expect(parseStringSetting(content, "button_layout") == null);
}

fn expectThemeAccent(result: anytype, expected: u32) !void {
    try std.testing.expect(@hasField(@TypeOf(result), "accent"));
    if (comptime @hasField(@TypeOf(result), "accent")) {
        try std.testing.expectEqual(expected, @field(result, "accent"));
    }
}

test "parseTheme parses accent" {
    const result = parseTheme("accent = \"#ff6600\"");
    try expectThemeAccent(result, 0xffff6600);
}

test "parseTheme missing accent falls back to resulting foreground" {
    const result = parseTheme("foreground = \"#ffffff\"");
    try expectThemeAccent(result, 0xffffffff);
}

test "parseTheme invalid accent falls back to resulting foreground" {
    const result = parseTheme("foreground = \"#ffffff\"\naccent = \"invalid\"");
    try expectThemeAccent(result, 0xffffffff);
}

test "parseTheme falls back to final foreground regardless of field order" {
    const before = parseTheme("accent = \"invalid\"\nforeground = \"#ffffff\"");
    const after = parseTheme("foreground = \"#ffffff\"\naccent = \"invalid\"");
    try expectThemeAccent(before, 0xffffffff);
    try expectThemeAccent(after, 0xffffffff);
}

test "parseTheme invalid foreground leaves accent at default foreground" {
    const result = parseTheme("foreground = \"invalid\"\naccent = \"invalid\"");
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.foreground);
    try expectThemeAccent(result, 0xffc5a8ff);
}

test "parseTheme parses background" {
    const result = parseTheme("background = \"#e94560\"");
    try std.testing.expectEqual(@as(u32, 0xffe94560), result.background);
}

test "parseTheme parses all fields" {
    const content =
        \\background = "#12101A"
        \\foreground = "#eaeaea"
        \\accent = "#ff6600"
    ;
    const result = parseTheme(content);
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
    try std.testing.expectEqual(@as(u32, 0xffeaeaea), result.foreground);
    try expectThemeAccent(result, 0xffff6600);
}

test "parseThemesArray parses accent" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "Accent"
        \\background = "#12101A"
        \\foreground = "#eaeaea"
        \\accent = "#ff6600"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try expectThemeAccent(themes[0], 0xffff6600);
}

test "parseThemesArray legacy entry falls back accent to foreground" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "Legacy"
        \\background = "#12101A"
        \\foreground = "#ffffff"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try expectThemeAccent(themes[0], 0xffffffff);
}

test "parseThemesArray invalid accent falls back to resulting foreground" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "InvalidAccent"
        \\foreground = "#ffffff"
        \\accent = "invalid"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try expectThemeAccent(themes[0], 0xffffffff);
}

test "parseThemesArray invalid foreground leaves accent at default foreground" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "InvalidForeground"
        \\foreground = "invalid"
        \\accent = "invalid"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try std.testing.expectEqual(@as(u32, 0), themes[0].foreground);
    try expectThemeAccent(themes[0], 0);
}

test "parseTheme ignores unknown keys and comments" {
    const content =
        \\# This is a comment
        \\background = "#aabbcc"
        \\unknown = "#ffffff"
    ;
    const result = parseTheme(content);
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), result.background);
}

test "parseTheme invalid colour yields default" {
    const result = parseTheme("background = \"not-a-colour\"");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
}

test "parse empty content returns defaults" {
    const allocator = std.testing.allocator;
    const result = try parse(allocator, "");
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name == null);
    try std.testing.expect(result.core == null);
    try std.testing.expectEqual(@as(usize, 0), result.extensions.len);
    try std.testing.expect(result.aspect_ratio == null);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
    try std.testing.expectEqual(@as(usize, 0), result.core_options.len);
    try std.testing.expectEqual(false, result.requires_bios);
    try std.testing.expectEqual(false, result.touch_controls);
    try std.testing.expectEqual(@as(u32, 0), result.base_w);
    try std.testing.expectEqual(@as(u32, 0), result.base_h);
}

test "parse requires_bios true" {
    const allocator = std.testing.allocator;
    const content =
        \\requires_bios = true
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(true, result.requires_bios);
}

test "parse requires_bios false" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Test"
        \\requires_bios = false
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(false, result.requires_bios);
    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("Test", result.name.?);
}

test "parse touch_controls true" {
    const allocator = std.testing.allocator;
    const content =
        \\touch_controls = true
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(true, result.touch_controls);
}

test "parse base_w and base_h" {
    const allocator = std.testing.allocator;
    const content =
        \\base_w = "640"
        \\base_h = "480"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(u32, 640), result.base_w);
    try std.testing.expectEqual(@as(u32, 480), result.base_h);
}

test "parse malformed line without equals" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\garbage line with no equals
        \\core = "gpSP"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("GBA", result.name.?);
    try std.testing.expect(result.core != null);
    try std.testing.expectEqualStrings("gpSP", result.core.?);
}

test "parse realistic full system.toml" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "SNES"
        \\core = "snes9x_2005_plus"
        \\extensions = [".sfc", ".smc", ".fig"]
        \\aspect_ratio = "4:3"
        \\scale_mode = "fit"
        \\requires_bios = false
        \\base_w = "512"
        \\base_h = "448"
        \\[overlays]
        \\fit = ["bezels/fit_snes.png"]
        \\integer = ["bezels/int_snes.png"]
        \\[core_options]
        \\snes9x_2005_overclock_cycles = "compatible"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("SNES", result.name.?);
    try std.testing.expect(result.core != null);
    try std.testing.expectEqualStrings("snes9x_2005_plus", result.core.?);
    try std.testing.expectEqual(@as(usize, 3), result.extensions.len);
    try std.testing.expectEqualStrings(".sfc", result.extensions[0]);
    try std.testing.expectEqualStrings(".smc", result.extensions[1]);
    try std.testing.expectEqualStrings(".fig", result.extensions[2]);
    try std.testing.expect(result.aspect_ratio != null);
    try std.testing.expectEqualStrings("4:3", result.aspect_ratio.?);
    try std.testing.expect(result.scale_mode != null);
    try std.testing.expectEqualStrings("fit", result.scale_mode.?);
    try std.testing.expectEqual(false, result.requires_bios);
    try std.testing.expectEqual(@as(u32, 512), result.base_w);
    try std.testing.expectEqual(@as(u32, 448), result.base_h);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit_snes.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_integer.len);
    try std.testing.expectEqualStrings("bezels/int_snes.png", result.overlays_integer[0]);
    try std.testing.expectEqual(@as(usize, 1), result.core_options.len);
    try std.testing.expectEqualStrings("snes9x_2005_overclock_cycles", result.core_options[0].key);
    try std.testing.expectEqualStrings("compatible", result.core_options[0].value);
}

test "parseTheme invalid hex colour '#' prefix only returns default" {
    const result = parseTheme("background = \"#\"");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
}

test "parseTheme invalid hex colour non-hex chars returns default" {
    const result = parseTheme("background = \"#GGGGGG\"");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
}

test "parse string array trailing comma" {
    const allocator = std.testing.allocator;
    const content =
        \\extensions = [".gba", ".zip",]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 2), result.extensions.len);
    try std.testing.expectEqualStrings(".gba", result.extensions[0]);
    try std.testing.expectEqualStrings(".zip", result.extensions[1]);
}

test "parse missing name and core" {
    const allocator = std.testing.allocator;
    const content =
        \\extensions = [".gba", ".gbc"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name == null);
    try std.testing.expect(result.core == null);
    try std.testing.expectEqual(@as(usize, 2), result.extensions.len);
    try std.testing.expectEqualStrings(".gba", result.extensions[0]);
    try std.testing.expectEqualStrings(".gbc", result.extensions[1]);
}
