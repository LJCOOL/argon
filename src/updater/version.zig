//! Defines strict release versions used by update manifests.

const std = @import("std");

/// Represents a three-component non-negative release version with an optional beta suffix.
pub const Version = struct {
    /// Stores the incompatible API or release generation component.
    major: u32,
    /// Stores the backwards-compatible feature component.
    minor: u32,
    /// Stores the backwards-compatible fix component.
    patch: u32,
    /// Stores the beta sequence number, or null for a final release.
    beta: ?u32 = null,

    /// Parses three unsigned decimal components and an optional terminal uppercase B suffix.
    pub fn parse(text: []const u8) !Version {
        var iterator = std.mem.splitScalar(u8, text, '.');
        const major = try parseComponent(iterator.next() orelse return error.InvalidVersion);
        const minor = try parseComponent(iterator.next() orelse return error.InvalidVersion);
        const patch_part = iterator.next() orelse return error.InvalidVersion;
        if (iterator.next() != null) return error.InvalidVersion;

        const beta_marker = std.mem.indexOfScalar(u8, patch_part, 'B');
        const patch_end = beta_marker orelse patch_part.len;
        const patch = try parseComponent(patch_part[0..patch_end]);
        const beta = if (beta_marker) |marker| blk: {
            const beta_text = patch_part[marker + 1 ..];
            break :blk try parseComponent(beta_text);
        } else null;

        return .{ .major = major, .minor = minor, .patch = patch, .beta = beta };
    }

    /// Compares release components numerically, with beta releases before the matching final release.
    pub fn compare(self: Version, other: Version) std.math.Order {
        if (self.major != other.major) return std.math.order(self.major, other.major);
        if (self.minor != other.minor) return std.math.order(self.minor, other.minor);
        if (self.patch != other.patch) return std.math.order(self.patch, other.patch);
        if (self.beta) |self_beta| {
            if (other.beta) |other_beta| return std.math.order(self_beta, other_beta);
            return .lt;
        }
        return if (other.beta == null) .eq else .gt;
    }
};

fn parseComponent(text: []const u8) !u32 {
    if (text.len == 0) return error.InvalidVersion;
    for (text) |character| {
        if (character < '0' or character > '9') return error.InvalidVersion;
    }
    return std.fmt.parseInt(u32, text, 10) catch return error.InvalidVersion;
}
