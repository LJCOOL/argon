//! Runs the native Argon update transaction helper.

const std = @import("std");
const device = @import("device");
const paths = @import("paths.zig");
const transaction = @import("transaction");
const updater_ui = @import("updater_ui");

/// Maps transaction outcomes to the supervisor shell protocol.
pub fn exitCode(result: transaction.RunResult) u8 {
    return switch (result) {
        .activated_pending => 2,
        .committed, .rolled_back, .rejected, .no_update => 0,
    };
}

/// Maps unrecoverable helper errors to the supervisor shell protocol.
pub fn errorExitCode(_: anyerror) u8 {
    return 1;
}

/// Runs one native update transaction against the active device layout.
pub fn main(init: std.process.Init) void {
    const io = init.io;
    const stdout = std.Io.File.stdout();

    stdout.writeStreamingAll(io, "phase: run\n") catch {};

    var engine = transaction.Engine{
        .allocator = std.heap.c_allocator,
        .io = io,
        .layout = paths.Layout.init(init.environ_map.get("ARGON_ROOT") orelse device.sdcard_path),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
        .log_file = stdout,
    };
    const result = engine.run() catch |err| {
        var diagnostic: [128]u8 = undefined;
        const message = std.fmt.bufPrint(&diagnostic, "result: error={s}\n", .{@errorName(err)}) catch "result: error\n";
        stdout.writeStreamingAll(io, message) catch {};
        std.process.exit(errorExitCode(err));
    };

    var diagnostic: [64]u8 = undefined;
    const message = std.fmt.bufPrint(&diagnostic, "result: {s}\n", .{@tagName(result)}) catch "result: complete\n";
    stdout.writeStreamingAll(io, message) catch {};
    std.process.exit(exitCode(result));
}

test "helper maps safe outcomes to zero" {
    try std.testing.expectEqual(@as(u8, 0), exitCode(.no_update));
    try std.testing.expectEqual(@as(u8, 0), exitCode(.committed));
    try std.testing.expectEqual(@as(u8, 0), exitCode(.rejected));
    try std.testing.expectEqual(@as(u8, 0), exitCode(.rolled_back));
}

test "helper maps activated pending to two" {
    try std.testing.expectEqual(@as(u8, 2), exitCode(.activated_pending));
}

test "helper maps unrecoverable outcomes to one" {
    try std.testing.expectEqual(@as(u8, 1), errorExitCode(error.RecoveryFailed));
}
