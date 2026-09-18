//! Resolves themes from settings files.

const std = @import("std");
const platform = @import("platform");
const device = @import("device");

/// Names the platform theme result.
pub const Theme = platform.ThemeResult;

/// Pairs a theme with its index.
pub const ThemeMatch = struct {
    theme: Theme,
    index: usize,
};

/// Selects named, default, then first theme.
pub fn resolveByName(theme_name: ?[]const u8, themes: []const platform.Theme) ThemeMatch {
    if (theme_name) |name| {
        for (themes, 0..) |t, i| {
            if (std.mem.eql(u8, t.name, name))
                return .{ .theme = .{ .background = t.background, .foreground = t.foreground, .accent = t.accent }, .index = i };
        }
    }
    for (themes, 0..) |t, i| {
        if (std.mem.eql(u8, t.name, "Argon Dark"))
            return .{ .theme = .{ .background = t.background, .foreground = t.foreground, .accent = t.accent }, .index = i };
    }
    if (themes.len > 0)
        return .{ .theme = .{ .background = themes[0].background, .foreground = themes[0].foreground, .accent = themes[0].accent }, .index = 0 };
    return .{ .theme = .{}, .index = 0 };
}

fn readFileAlloc(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ?[]u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);

    var buf = allocator.alloc(u8, 4096) catch return null;
    var n: usize = 0;
    while (true) {
        const remaining = buf.len - n;
        const amt = file.readPositionalAll(io, buf[n..], n) catch {
            allocator.free(buf);
            return null;
        };
        n += amt;
        if (amt < remaining) break;
        const grown = allocator.realloc(buf, buf.len * 2) catch {
            allocator.free(buf);
            return null;
        };
        buf = grown;
    }
    return allocator.realloc(buf, n) catch {
        allocator.free(buf);
        return null;
    };
}

/// Loads theme values from explicit settings and theme files, falling back to defaults.
pub fn resolveThemeAt(io: std.Io, allocator: std.mem.Allocator, settings_path: []const u8, themes_path: []const u8) Theme {
    const settings_content = readFileAlloc(io, allocator, settings_path) orelse return Theme{};
    defer allocator.free(settings_content);
    const theme_name = platform.parseSettings(settings_content);

    const themes_content = readFileAlloc(io, allocator, themes_path) orelse return Theme{};
    defer allocator.free(themes_content);
    const themes = platform.parseThemesArray(allocator, themes_content) catch return Theme{};
    defer platform.freeThemes(allocator, themes);

    return resolveByName(theme_name, themes).theme;
}

/// Loads themes from the active device settings and theme files, falling back to defaults.
pub fn resolveTheme(io: std.Io, allocator: std.mem.Allocator) Theme {
    return resolveThemeAt(
        io,
        allocator,
        device.data_path ++ "/settings.toml",
        device.system_path ++ "/themes.toml",
    );
}

test "parseTheme defaults on empty content" {
    const result = platform.parseTheme("");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.foreground);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.accent);
}

test "parseSettings returns null on empty content" {
    const result = platform.parseSettings("");
    try std.testing.expect(result == null);
}

test "parseSettings returns theme name" {
    const result = platform.parseSettings("theme = \"Argon Dark\"");
    try std.testing.expect(result != null);
    try std.testing.expectEqualStrings("Argon Dark", result.?);
}

test "parseThemesArray empty content returns empty" {
    const allocator = std.testing.allocator;
    const themes = try platform.parseThemesArray(allocator, "");
    defer platform.freeThemes(allocator, themes);
    try std.testing.expectEqual(@as(usize, 0), themes.len);
}

test "parseThemesArray single entry" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "Argon Dark"
        \\background = "#12101A"
        \\foreground = "#9D7FE8"
        \\accent = "#9D7FE8"
    ;
    const themes = try platform.parseThemesArray(allocator, content);
    defer platform.freeThemes(allocator, themes);
    try std.testing.expectEqual(@as(usize, 1), themes.len);
    try std.testing.expectEqualStrings("Argon Dark", themes[0].name);
    try std.testing.expectEqual(@as(u32, 0xff12101a), themes[0].background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), themes[0].foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), themes[0].accent);
}

test "parseThemesArray multiple entries" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "Argon Dark"
        \\background = "#12101A"
        \\foreground = "#9D7FE8"
        \\accent = "#9D7FE8"
        \\
        \\[[theme]]
        \\name = "Argon Light"
        \\background = "#F5F2FA"
        \\foreground = "#5A3FA0"
        \\accent = "#5A3FA0"
    ;
    const themes = try platform.parseThemesArray(allocator, content);
    defer platform.freeThemes(allocator, themes);
    try std.testing.expectEqual(@as(usize, 2), themes.len);
    try std.testing.expectEqualStrings("Argon Dark", themes[0].name);
    try std.testing.expectEqual(@as(u32, 0xff12101a), themes[0].background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), themes[0].foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), themes[0].accent);
    try std.testing.expectEqualStrings("Argon Light", themes[1].name);
    try std.testing.expectEqual(@as(u32, 0xfff5f2fa), themes[1].background);
    try std.testing.expectEqual(@as(u32, 0xff5a3fa0), themes[1].foreground);
    try std.testing.expectEqual(@as(u32, 0xff5a3fa0), themes[1].accent);
}

test "bundled Argon themes use spectrum-separated palette roles" {
    const content = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "src/shared/assets/themes.toml",
        std.testing.allocator,
        std.Io.Limit.limited(4096),
    );
    defer std.testing.allocator.free(content);
    const themes = try platform.parseThemesArray(std.testing.allocator, content);
    defer platform.freeThemes(std.testing.allocator, themes);

    var argon_theme_count: usize = 0;
    for (themes) |theme| {
        if (std.mem.eql(u8, theme.name, "Argon Dark")) {
            argon_theme_count += 1;
            try std.testing.expectEqual(@as(u32, 0xff12101a), theme.background);
            try std.testing.expectEqual(@as(u32, 0xffc5a8ff), theme.foreground);
            try std.testing.expectEqual(@as(u32, 0xffe14b58), theme.accent);
        } else if (std.mem.eql(u8, theme.name, "Argon Light")) {
            argon_theme_count += 1;
            try std.testing.expectEqual(@as(u32, 0xfff5f2fa), theme.background);
            try std.testing.expectEqual(@as(u32, 0xff1b2a4a), theme.foreground);
            try std.testing.expectEqual(@as(u32, 0xffff6347), theme.accent);
        }
    }
    try std.testing.expectEqual(@as(usize, 2), argon_theme_count);
}

test "bundled Nord themes use official dark and light palette roles" {
    const content = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "src/shared/assets/themes.toml",
        std.testing.allocator,
        std.Io.Limit.limited(4096),
    );
    defer std.testing.allocator.free(content);
    const themes = try platform.parseThemesArray(std.testing.allocator, content);
    defer platform.freeThemes(std.testing.allocator, themes);

    var nord_dark_found = false;
    var nord_light_found = false;
    for (themes) |theme| {
        if (std.mem.eql(u8, theme.name, "Nord Dark")) {
            nord_dark_found = true;
            try std.testing.expectEqual(@as(u32, 0xff2e3440), theme.background);
            try std.testing.expectEqual(@as(u32, 0xffeceff4), theme.foreground);
            try std.testing.expectEqual(@as(u32, 0xff88c0d0), theme.accent);
        } else if (std.mem.eql(u8, theme.name, "Nord Light")) {
            nord_light_found = true;
            try std.testing.expectEqual(@as(u32, 0xffeceff4), theme.background);
            try std.testing.expectEqual(@as(u32, 0xff2e3440), theme.foreground);
            try std.testing.expectEqual(@as(u32, 0xff5e81ac), theme.accent);
        }
    }

    try std.testing.expect(nord_dark_found);
    try std.testing.expect(nord_light_found);
}

test "bundled MinUI themes use inverted monochrome palette roles" {
    const content = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "src/shared/assets/themes.toml",
        std.testing.allocator,
        std.Io.Limit.limited(4096),
    );
    defer std.testing.allocator.free(content);
    const themes = try platform.parseThemesArray(std.testing.allocator, content);
    defer platform.freeThemes(std.testing.allocator, themes);

    var min_dark_found = false;
    var min_light_found = false;
    for (themes) |theme| {
        if (std.mem.eql(u8, theme.name, "Min Dark")) {
            min_dark_found = true;
            try std.testing.expectEqual(@as(u32, 0xff000000), theme.background);
            try std.testing.expectEqual(@as(u32, 0xffffffff), theme.foreground);
            try std.testing.expectEqual(@as(u32, 0xffffffff), theme.accent);
        } else if (std.mem.eql(u8, theme.name, "Min Light")) {
            min_light_found = true;
            try std.testing.expectEqual(@as(u32, 0xffffffff), theme.background);
            try std.testing.expectEqual(@as(u32, 0xff000000), theme.foreground);
            try std.testing.expectEqual(@as(u32, 0xff000000), theme.accent);
        }
    }

    try std.testing.expect(min_dark_found);
    try std.testing.expect(min_light_found);
}

test "parseThemesArray entry missing background" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "NoBg"
        \\foreground = "#ffffff"
    ;
    const themes = try platform.parseThemesArray(allocator, content);
    defer platform.freeThemes(allocator, themes);
    try std.testing.expectEqual(@as(usize, 1), themes.len);
    try std.testing.expectEqualStrings("NoBg", themes[0].name);
    try std.testing.expectEqual(@as(u32, 0), themes[0].background);
    try std.testing.expectEqual(@as(u32, 0xffffffff), themes[0].foreground);
    try std.testing.expectEqual(@as(u32, 0xffffffff), themes[0].accent);
}

test "parseTheme defaults via platform module" {
    const result = platform.parseTheme("");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.foreground);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.accent);
}

test "parseTheme parses background via platform module" {
    const result = platform.parseTheme("background = \"#e94560\"");
    try std.testing.expectEqual(@as(u32, 0xffe94560), result.background);
}

test "resolveTheme chain: exact name match returns entry palette" {
    const theme_name = platform.parseSettings("theme = \"Argon Dark\"");
    try std.testing.expect(theme_name != null);
    try std.testing.expectEqualStrings("Argon Dark", theme_name.?);

    const themes_content =
        \\[[theme]]
        \\name = "Amber"
        \\background = "#1a1000"
        \\foreground = "#ffb000"
        \\accent = "#ffb000"
        \\
        \\[[theme]]
        \\name = "Argon Dark"
        \\background = "#12101A"
        \\foreground = "#9D7FE8"
        \\accent = "#9D7FE8"
    ;
    const themes = try platform.parseThemesArray(std.testing.allocator, themes_content);
    defer platform.freeThemes(std.testing.allocator, themes);
    try std.testing.expectEqual(@as(usize, 2), themes.len);

    const m = resolveByName(theme_name, themes);
    try std.testing.expectEqual(@as(u32, 0xff12101a), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 1), m.index);
}

test "resolveTheme chain: stale name falls back to Argon Dark entry" {
    const theme_name = platform.parseSettings("theme = \"Dark\"");
    try std.testing.expect(theme_name != null);
    try std.testing.expectEqualStrings("Dark", theme_name.?);

    const themes_content =
        \\[[theme]]
        \\name = "Amber"
        \\background = "#1a1000"
        \\foreground = "#ffb000"
        \\accent = "#ffb000"
        \\
        \\[[theme]]
        \\name = "Argon Dark"
        \\background = "#12101A"
        \\foreground = "#9D7FE8"
        \\accent = "#9D7FE8"
    ;
    const themes = try platform.parseThemesArray(std.testing.allocator, themes_content);
    defer platform.freeThemes(std.testing.allocator, themes);
    try std.testing.expectEqual(@as(usize, 2), themes.len);

    const m = resolveByName(theme_name, themes);
    try std.testing.expectEqual(@as(u32, 0xff12101a), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 1), m.index);
}

test "resolveTheme chain: no Argon Dark entry falls back to themes[0]" {
    const themes_content =
        \\[[theme]]
        \\name = "Amber"
        \\background = "#1a1000"
        \\foreground = "#ffb000"
        \\accent = "#ffb000"
        \\
        \\[[theme]]
        \\name = "Fallout"
        \\background = "#002200"
        \\foreground = "#00ff00"
        \\accent = "#00ff00"
    ;
    const themes = try platform.parseThemesArray(std.testing.allocator, themes_content);
    defer platform.freeThemes(std.testing.allocator, themes);
    try std.testing.expectEqual(@as(usize, 2), themes.len);

    const m = resolveByName("Dark", themes);
    try std.testing.expectEqual(@as(u32, 0xff1a1000), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xffffb000), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xffffb000), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m.index);
}

test "resolveTheme chain: empty array returns struct defaults" {
    const theme_name = platform.parseSettings("");
    try std.testing.expect(theme_name == null);

    const m = resolveByName(theme_name, &.{});
    try std.testing.expectEqual(@as(u32, 0xff12101a), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xffe14b58), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m.index);
}

const chain_fixture = [_]platform.Theme{
    .{ .name = @constCast("Amber"), .background = 0xff1a1000, .foreground = 0xffffb000, .accent = 0xffffb000 },
    .{ .name = @constCast("Argon Dark"), .background = 0xff12101a, .foreground = 0xff9d7fe8, .accent = 0xff9d7fe8 },
};

test "resolveByName: exact name match returns entry colors and index (link 1)" {
    const m = resolveByName("Amber", &chain_fixture);
    try std.testing.expectEqual(@as(u32, 0xff1a1000), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xffffb000), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xffffb000), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m.index);
}

test "resolveByName: exact match at non-zero index returns real position (link 1)" {
    const m = resolveByName("Argon Dark", &chain_fixture);
    try std.testing.expectEqual(@as(u32, 0xff12101a), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 1), m.index);
}

test "resolveByName: stale name falls back to literal Argon Dark entry (link 2, D-02)" {
    const m = resolveByName("Dark", &chain_fixture);
    try std.testing.expectEqual(@as(u32, 0xff12101a), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 1), m.index);
}

test "resolveByName: no Argon Dark entry falls back to themes[0] (link 3)" {
    const no_argon = [_]platform.Theme{
        .{ .name = @constCast("Amber"), .background = 0xff1a1000, .foreground = 0xffffb000, .accent = 0xffffb000 },
    };
    const m = resolveByName("Dark", &no_argon);
    try std.testing.expectEqual(@as(u32, 0xff1a1000), m.theme.background);
    try std.testing.expectEqual(@as(u32, 0xffffb000), m.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xffffb000), m.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m.index);
}

test "resolveByName: empty array returns struct defaults and index 0 (link 4)" {
    const m_null = resolveByName(null, &.{});
    try std.testing.expectEqual(@as(u32, 0xff12101a), m_null.theme.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), m_null.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xffe14b58), m_null.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m_null.index);

    const m_unknown = resolveByName("anything", &.{});
    try std.testing.expectEqual(@as(u32, 0xff12101a), m_unknown.theme.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), m_unknown.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xffe14b58), m_unknown.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m_unknown.index);
}

test "D-05: stale Dark/Light names resolve to Argon Dark via shared chain" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const themes_fixture =
        \\[[theme]]
        \\name = "Argon Dark"
        \\background = "#12101A"
        \\foreground = "#9D7FE8"
        \\accent = "#9D7FE8"
        \\
        \\[[theme]]
        \\name = "Amber"
        \\background = "#1a1000"
        \\foreground = "#ffb000"
        \\accent = "#ffb000"
    ;
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "themes.toml", .data = themes_fixture });

    const themes_content = try std.Io.Dir.readFileAlloc(tmp.dir, std.testing.io, "themes.toml", std.testing.allocator, std.Io.Limit.limited(4096));
    defer std.testing.allocator.free(themes_content);
    const themes = try platform.parseThemesArray(std.testing.allocator, themes_content);
    defer platform.freeThemes(std.testing.allocator, themes);

    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = "theme = \"Dark\"\n" });
    const settings_dark = try std.Io.Dir.readFileAlloc(tmp.dir, std.testing.io, "settings.toml", std.testing.allocator, std.Io.Limit.limited(512));
    defer std.testing.allocator.free(settings_dark);
    const m_dark = resolveByName(platform.parseSettings(settings_dark), themes);
    try std.testing.expectEqual(@as(u32, 0xff12101a), m_dark.theme.background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m_dark.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m_dark.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m_dark.index);

    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = "theme = \"Light\"\n" });
    const settings_light = try std.Io.Dir.readFileAlloc(tmp.dir, std.testing.io, "settings.toml", std.testing.allocator, std.Io.Limit.limited(512));
    defer std.testing.allocator.free(settings_light);
    const m_light = resolveByName(platform.parseSettings(settings_light), themes);
    try std.testing.expectEqual(@as(u32, 0xff12101a), m_light.theme.background);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m_light.theme.foreground);
    try std.testing.expectEqual(@as(u32, 0xff9d7fe8), m_light.theme.accent);
    try std.testing.expectEqual(@as(usize, 0), m_light.index);
}
