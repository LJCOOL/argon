//! Checks that GPU output buffers are never rendered while they may be on screen.

const std = @import("std");
const outputs = @import("brick/gles_outputs.zig");

test "a buffer is not handed out until the vblank after its replacement" {
    var r: outputs.Rotation = .{};
    try std.testing.expectEqual(@as(?u2, 0), r.next());
    r.committed(0);
    try std.testing.expectEqual(@as(?u2, 1), r.next());
    r.committed(1);
    try std.testing.expectEqual(@as(?u2, 2), r.next());
    r.committed(2);
    try std.testing.expectEqual(@as(?u2, null), r.next());
    r.vblank();
    try std.testing.expectEqual(@as(?u2, 0), r.next());
}

test "first commit retires nothing" {
    var r: outputs.Rotation = .{};
    const first = r.next().?;
    r.committed(first);
    r.vblank();
    try std.testing.expectEqual(outputs.State.shown, r.states[first]);
    var free: usize = 0;
    for (r.states) |s| free += @intFromBool(s == .free);
    try std.testing.expectEqual(@as(usize, 2), free);
}

test "a handed-out buffer is not handed out twice" {
    var r: outputs.Rotation = .{};
    const a = r.next().?;
    const b = r.next().?;
    try std.testing.expect(a != b);
    r.cancel(a);
    try std.testing.expectEqual(@as(?u2, a), r.next());
}
