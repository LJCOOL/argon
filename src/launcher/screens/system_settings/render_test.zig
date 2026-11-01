//! Exercises render behavior and regression cases.

const subject = @import("list_rows");
const std = @import("std");

test "system-settings selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), subject.selectionFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), subject.rowColour(theme, true));
}

test "system-settings render compiles against list_rows" {
    _ = @import("render.zig").render;
}
