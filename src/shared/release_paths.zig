//! Resolves files owned by the selected release.

const std = @import("std");

pub const Roots = struct {
    common: []const u8,
    profile: []const u8,

    pub fn fromEnvironment() !Roots {
        const common = std.c.getenv("ARGON_COMMON_ROOT") orelse return error.MissingReleaseRoot;
        const profile = std.c.getenv("ARGON_PROFILE_ROOT") orelse return error.MissingReleaseRoot;
        return .{ .common = try checkedRoot(std.mem.span(common)), .profile = try checkedRoot(std.mem.span(profile)) };
    }

    fn checkedRoot(path: []const u8) ![]const u8 {
        if (path.len == 0 or path[0] != '/' or path[path.len - 1] == '/') return error.InvalidReleaseRoot;
        return path;
    }

    pub fn systemsDir(self: Roots, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "{s}/systems", .{self.common});
    }

    pub fn themeFile(self: Roots, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "{s}/system/themes.toml", .{self.common});
    }

    pub fn overlayFile(self: Roots, buf: []u8, system_tag: []const u8, file: []const u8) ![]const u8 {
        if (!safeComponent(system_tag) or !safeRelativeFile(file)) return error.InvalidPathComponent;
        return std.fmt.bufPrint(buf, "{s}/systems/{s}.system/{s}", .{ self.common, system_tag, file });
    }

    pub fn coreFile(self: Roots, buf: []u8, core: []const u8) ![]const u8 {
        if (!safeComponent(core)) return error.InvalidPathComponent;
        return std.fmt.bufPrint(buf, "{s}/cores/{s}_libretro.so", .{ self.profile, core });
    }
};

fn safeComponent(value: []const u8) bool {
    return value.len > 0 and !std.mem.eql(u8, value, ".") and !std.mem.eql(u8, value, "..") and std.mem.indexOfAny(u8, value, "/\\\x00") == null;
}

fn safeRelativeFile(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfAny(u8, path, "\\\x00") != null) return false;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |component| if (!safeComponent(component)) return false;
    return true;
}

/// Checks a resolved core before any save or runner state is changed.
pub fn coreAvailable(io: std.Io, path: []const u8) bool {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return false;
    file.close(io);
    return true;
}
