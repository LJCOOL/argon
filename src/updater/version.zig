//! Defines strict semantic versions used by update manifests.

const std = @import("std");

/// Represents a three-component non-negative release version.
pub const Version = struct {
    /// Stores the incompatible API or release generation component.
    major: u32,
    /// Stores the backwards-compatible feature component.
    minor: u32,
    /// Stores the backwards-compatible fix component.
    patch: u32,

    /// Parses exactly three unsigned decimal components separated by dots.
    pub fn parse(text: []const u8) !Version {
        var components: [3]u32 = undefined;
        var iterator = std.mem.splitScalar(u8, text, '.');
        for (&components) |*component| {
            const part = iterator.next() orelse return error.InvalidVersion;
            if (part.len == 0) return error.InvalidVersion;
            for (part) |character| {
                if (character < '0' or character > '9') return error.InvalidVersion;
            }
            component.* = std.fmt.parseInt(u32, part, 10) catch return error.InvalidVersion;
        }
        if (iterator.next() != null) return error.InvalidVersion;
        return .{ .major = components[0], .minor = components[1], .patch = components[2] };
    }

    /// Compares major, minor, then patch numerically.
    pub fn compare(self: Version, other: Version) std.math.Order {
        if (self.major != other.major) return std.math.order(self.major, other.major);
        if (self.minor != other.minor) return std.math.order(self.minor, other.minor);
        return std.math.order(self.patch, other.patch);
    }
};
