//! Exercises render behavior and regression cases.

const subject = @import("render.zig");
const selectedRowFill = subject.TestAccess.selectedRowFill;
const selectedRowTextColour = subject.TestAccess.selectedRowTextColour;
const std = @import("std");

test "system-settings selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}
