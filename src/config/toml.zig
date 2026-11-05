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
    /// Stores alternate folder tags.
    tags: [][]u8 = &.{},
    /// Stores the optional aspect-ratio setting.
    aspect_ratio: ?[]u8 = null,
    /// Stores the optional scaling-mode setting.
    scale_mode: ?[]u8 = null,
    /// Names the display effect matching the system's original screen.
    display_effect: ?[]u8 = null,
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
    /// Reports whether L2 switches N64 layouts and R2 shifts C buttons.
    n64_control_layouts: bool = false,
    /// Reports whether Overscale is offered at the parsed resolution.
    overscale: bool = false,
};

/// Identifies the device rendering dimensions used to select overlays.
pub const Resolution = struct {
    /// Supplies the positive rendering width in pixels.
    width: u32,
    /// Supplies the positive rendering height in pixels.
    height: u32,
};

/// Parses owned system metadata without selecting an overlay set.
pub fn parse(allocator: std.mem.Allocator, content: []const u8) !ParseResult {
    return parseSystem(allocator, content, null);
}

/// Parses owned system metadata and the overlay set matching the supplied positive rendering dimensions.
pub fn parseForResolution(allocator: std.mem.Allocator, content: []const u8, resolution: Resolution) !ParseResult {
    std.debug.assert(resolution.width > 0 and resolution.height > 0);
    return parseSystem(allocator, content, resolution);
}

fn parseSystem(allocator: std.mem.Allocator, content: []const u8, resolution: ?Resolution) !ParseResult {
    var result = ParseResult{
        .name = null,
        .core = null,
        .extensions = &.{},
    };
    errdefer freeParseResult(allocator, result);

    var extensions_list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (extensions_list.items) |ext| allocator.free(ext);
        extensions_list.deinit(allocator);
    }

    var tags_list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (tags_list.items) |tag| allocator.free(tag);
        tags_list.deinit(allocator);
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

    const Section = enum { root, overlays, display, core_options, ignored };
    var section: Section = .root;
    var overlay_table_buf: [48]u8 = undefined;
    const overlay_table: ?[]const u8 = if (resolution) |size|
        try std.fmt.bufPrint(&overlay_table_buf, "[overlays.{d}x{d}]", .{ size.width, size.height })
    else
        null;
    var display_table_buf: [48]u8 = undefined;
    const display_table: ?[]const u8 = if (resolution) |size|
        try std.fmt.bufPrint(&display_table_buf, "[display.{d}x{d}]", .{ size.width, size.height })
    else
        null;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");

        if (line.len == 0 or line[0] == '#') continue;

        if (line[0] == '[') {
            section = if (overlay_table != null and std.mem.eql(u8, line, overlay_table.?))
                .overlays
            else if (display_table != null and std.mem.eql(u8, line, display_table.?))
                .display
            else if (std.mem.eql(u8, line, "[core_options]"))
                .core_options
            else
                .ignored;
            continue;
        }

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq_idx], " \t");
        const val_raw = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");

        if (section == .overlays) {
            if (key.len == 0) continue;
            if (std.mem.eql(u8, key, "fit")) {
                try parseStringArray(allocator, val_raw, &overlays_fit_list);
            } else if (std.mem.eql(u8, key, "integer")) {
                try parseStringArray(allocator, val_raw, &overlays_integer_list);
            }
        } else if (section == .display) {
            if (std.mem.eql(u8, key, "overscale")) result.overscale = std.mem.eql(u8, val_raw, "true");
        } else if (section == .core_options) {
            if (key.len == 0) continue;
            const value = try parseString(allocator, val_raw) orelse continue;
            errdefer allocator.free(value);
            const duped_key = try allocator.dupe(u8, key);
            errdefer allocator.free(duped_key);
            try core_options_list.append(allocator, CoreOption{ .key = duped_key, .value = value });
        } else if (section == .root) {
            if (std.mem.eql(u8, key, "name")) {
                if (result.name) |old| allocator.free(old);
                result.name = null;
                result.name = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "core")) {
                if (result.core) |old| allocator.free(old);
                result.core = null;
                result.core = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "extensions")) {
                for (extensions_list.items) |ext| allocator.free(ext);
                extensions_list.items.len = 0;
                try parseStringArray(allocator, val_raw, &extensions_list);
            } else if (std.mem.eql(u8, key, "tags")) {
                for (tags_list.items) |tag| allocator.free(tag);
                tags_list.items.len = 0;
                try parseStringArray(allocator, val_raw, &tags_list);
            } else if (std.mem.eql(u8, key, "aspect_ratio")) {
                if (result.aspect_ratio) |old| allocator.free(old);
                result.aspect_ratio = null;
                result.aspect_ratio = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "display_effect")) {
                if (result.display_effect) |old| allocator.free(old);
                result.display_effect = null;
                result.display_effect = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "scale_mode")) {
                if (result.scale_mode) |old| allocator.free(old);
                result.scale_mode = null;
                result.scale_mode = try parseString(allocator, val_raw) orelse continue;
            } else if (std.mem.eql(u8, key, "requires_bios")) {
                result.requires_bios = std.mem.eql(u8, std.mem.trim(u8, val_raw, " \t"), "true");
            } else if (std.mem.eql(u8, key, "touch_controls")) {
                result.touch_controls = std.mem.eql(u8, std.mem.trim(u8, val_raw, " \t"), "true");
            } else if (std.mem.eql(u8, key, "n64_control_layouts")) {
                result.n64_control_layouts = std.mem.eql(u8, std.mem.trim(u8, val_raw, " \t"), "true");
            }
        }
    }

    result.extensions = try extensions_list.toOwnedSlice(allocator);
    result.tags = try tags_list.toOwnedSlice(allocator);
    result.overlays_fit = try overlays_fit_list.toOwnedSlice(allocator);
    result.overlays_integer = try overlays_integer_list.toOwnedSlice(allocator);
    result.core_options = try core_options_list.toOwnedSlice(allocator);
    return result;
}

/// Frees parsed system fields with the allocator that created them.
pub fn freeParseResult(allocator: std.mem.Allocator, result: ParseResult) void {
    if (result.name) |n| allocator.free(n);
    if (result.core) |c| allocator.free(c);
    for (result.extensions) |ext| allocator.free(ext);
    allocator.free(result.extensions);
    for (result.tags) |tag| allocator.free(tag);
    allocator.free(result.tags);
    if (result.aspect_ratio) |ar| allocator.free(ar);
    if (result.display_effect) |de| allocator.free(de);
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
