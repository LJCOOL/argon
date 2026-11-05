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
    /// Records a legacy `XBN` beta spelling so on-card release paths keep their original name.
    legacy_beta: bool = false,

    /// Parses `MAJOR.MINOR.PATCH`, optionally followed by `-beta.N` or the legacy `BN` suffix.
    pub fn parse(text: []const u8) !Version {
        var core = text;
        var beta: ?u32 = null;
        var legacy_beta = false;
        if (std.mem.indexOfScalar(u8, text, '-')) |dash| {
            const suffix = text[dash + 1 ..];
            if (!std.mem.startsWith(u8, suffix, "beta.")) return error.InvalidVersion;
            beta = try parseComponent(suffix["beta.".len..]);
            core = text[0..dash];
        } else if (std.mem.indexOfScalar(u8, text, 'B')) |marker| {
            beta = try parseComponent(text[marker + 1 ..]);
            legacy_beta = true;
            core = text[0..marker];
        }

        var iterator = std.mem.splitScalar(u8, core, '.');
        const major = try parseComponent(iterator.next() orelse return error.InvalidVersion);
        const minor = try parseComponent(iterator.next() orelse return error.InvalidVersion);
        const patch = try parseComponent(iterator.next() orelse return error.InvalidVersion);
        if (iterator.next() != null) return error.InvalidVersion;

        return .{ .major = major, .minor = minor, .patch = patch, .beta = beta, .legacy_beta = legacy_beta };
    }

    /// Formats the version in the spelling it was parsed from.
    pub fn format(self: Version, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{d}.{d}.{d}", .{ self.major, self.minor, self.patch });
        if (self.beta) |beta| {
            if (self.legacy_beta) try writer.print("B{d}", .{beta}) else try writer.print("-beta.{d}", .{beta});
        }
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
