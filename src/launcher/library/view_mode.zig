//! Defines the persisted launcher browse-view state.

const std = @import("std");

/// Selects the launcher browse presentation and its persisted setting value.
pub const BrowseView = enum {
    list,
    horizontal_coverflow,

    /// Returns the next browse view in launcher cycle order.
    pub fn next(self: BrowseView) BrowseView {
        return switch (self) {
            .list => .horizontal_coverflow,
            .horizontal_coverflow => .list,
        };
    }

    /// Parses a persisted browse-view value, returning null for unknown values.
    pub fn fromSetting(value: []const u8) ?BrowseView {
        if (std.mem.eql(u8, value, "list")) return .list;
        if (std.mem.eql(u8, value, "horizontal_coverflow")) return .horizontal_coverflow;
        return null;
    }

    /// Returns the stable persisted value for this browse view.
    pub fn settingValue(self: BrowseView) []const u8 {
        return switch (self) {
            .list => "list",
            .horizontal_coverflow => "horizontal_coverflow",
        };
    }
};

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
