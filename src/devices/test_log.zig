//! Provides silent logging for host tests.

const std = @import("std");

/// Selects the open mode accepted by the shared logger.
pub const OpenMode = enum { truncate, append };
/// Opens the silent test logger.
pub fn open(_: [*:0]const u8, _: OpenMode) void {}
/// Records a levelled message without output.
pub fn write(_: []const u8, _: []const u8) void {}
/// Records an informational message without output.
pub fn info(_: []const u8) void {}
/// Records a warning without output.
pub fn warn(_: []const u8) void {}
/// Records an error without output.
pub fn err(_: []const u8) void {}
/// Closes the silent test logger.
pub fn close() void {}
