//! Encodes validated startup completion records.
const std = @import("std");

/// Records whether supervision began and its resulting exit status.
pub const Completion = struct {
    /// Distinguishes supervision from failure before execution.
    began: bool,
    /// Preserves the supervisor or dispatch exit status.
    status: u8,
};

/// Writes the versioned completion protocol into caller storage.
pub fn encode(value: Completion, buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "1 {d} {d}\n", .{ @intFromBool(value.began), value.status });
}

/// Rejects malformed records and unsupported protocol versions.
pub fn decode(text: []const u8) error{InvalidCompletion}!Completion {
    var tokens = std.mem.tokenizeAny(u8, text, " \t\r\n");
    if (!std.mem.eql(u8, tokens.next() orelse return error.InvalidCompletion, "1")) return error.InvalidCompletion;
    const began = tokens.next() orelse return error.InvalidCompletion;
    const status = tokens.next() orelse return error.InvalidCompletion;
    if (tokens.next() != null) return error.InvalidCompletion;
    if (!std.mem.eql(u8, began, "0") and !std.mem.eql(u8, began, "1")) return error.InvalidCompletion;
    for (status) |byte| if (byte < '0' or byte > '9') return error.InvalidCompletion;
    return .{ .began = began[0] == '1', .status = std.fmt.parseInt(u8, status, 10) catch return error.InvalidCompletion };
}
