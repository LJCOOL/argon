//! Exercises handler behavior and regression cases.

const subject = @import("handler.zig");
const Layout = subject.TestAccess.Layout;
const nextScale = subject.nextScale;
const std = @import("std");

test "scale selector cycles only through fitted values" {
    const testing = std.testing;
    try testing.expectEqual(@as(u8, 2), nextScale(Layout.init(752, 560, null, 2), 1));
    try testing.expectEqual(@as(u8, 1), nextScale(Layout.init(752, 560, null, 2), 2));
    try testing.expectEqual(@as(u8, 3), nextScale(Layout.init(1024, 768, null, 3), 2));
    try testing.expectEqual(@as(u8, 1), nextScale(Layout.init(1024, 768, null, 3), 3));
}
