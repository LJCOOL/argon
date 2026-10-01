//! Exercises view mode behavior and regression cases.

const subject = @import("view_mode.zig");
const BrowseView = subject.BrowseView;
const std = @import("std");

test "BrowseView cycles in launcher order" {
    try std.testing.expectEqual(BrowseView.horizontal_coverflow, BrowseView.list.next());
    try std.testing.expectEqual(BrowseView.list, BrowseView.horizontal_coverflow.next());
}

test "BrowseView accepts only persisted view values" {
    try std.testing.expectEqual(BrowseView.list, BrowseView.fromSetting("list").?);
    try std.testing.expectEqual(BrowseView.horizontal_coverflow, BrowseView.fromSetting("horizontal_coverflow").?);
    try std.testing.expect(BrowseView.fromSetting("vertical_art") == null);
    try std.testing.expect(BrowseView.fromSetting("unknown") == null);
}

test "BrowseView emits stable setting values" {
    try std.testing.expectEqualStrings("list", BrowseView.list.settingValue());
    try std.testing.expectEqualStrings("horizontal_coverflow", BrowseView.horizontal_coverflow.settingValue());
}
