//! Provides silent logging for host tests.

const std = @import("std");

/// Opens the silent test logger.
pub fn open() void {}
/// Records an informational message without output.
pub fn info(_: []const u8) void {}
/// Records a warning without output.
pub fn warn(_: []const u8) void {}
/// Records an error without output.
pub fn err(_: []const u8) void {}
/// Closes the silent test logger.
pub fn close() void {}
