//! Resolves themes from settings files.

const std = @import("std");
const platform = @import("toml");
const device = @import("device");

/// Names the platform theme result.
pub const Theme = platform.ThemeResult;

/// Pairs a theme with its index.
pub const ThemeMatch = struct {
    theme: Theme,
    index: usize,
};

/// Sorts themes alphabetically in place, ignoring ASCII case and preserving equal-name order.
pub fn sortByName(themes: []platform.Theme) void {
    std.mem.sort(platform.Theme, themes, {}, struct {
        fn lessThan(_: void, lhs: platform.Theme, rhs: platform.Theme) bool {
            return std.ascii.orderIgnoreCase(lhs.name, rhs.name) == .lt;
        }
    }.lessThan);
}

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
    const roots = device.release_paths.Roots.fromEnvironment() catch return Theme{};
    var themes_path_buf: [512]u8 = undefined;
    const themes_path = roots.themeFile(&themes_path_buf) catch return Theme{};
    return resolveThemeAt(
        io,
        allocator,
        device.data_path ++ "/settings.toml",
        themes_path,
    );
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const platform = ModuleTestOwner.platform;
} else struct {};
