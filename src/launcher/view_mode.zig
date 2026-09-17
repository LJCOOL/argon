//! Defines the persisted launcher browse-view state.

const std = @import("std");

/// Selects the launcher browse presentation and its persisted setting value.
pub const BrowseView = enum {
    list,
    vertical_art,
    horizontal_coverflow,

    /// Returns the next browse view in launcher cycle order.
    pub fn next(self: BrowseView) BrowseView {
        return switch (self) {
            .list => .vertical_art,
            .vertical_art => .horizontal_coverflow,
            .horizontal_coverflow => .list,
        };
    }

    /// Parses a persisted browse-view value, returning null for unknown values.
    pub fn fromSetting(value: []const u8) ?BrowseView {
        if (std.mem.eql(u8, value, "list")) return .list;
        if (std.mem.eql(u8, value, "vertical_art")) return .vertical_art;
        if (std.mem.eql(u8, value, "horizontal_coverflow")) return .horizontal_coverflow;
        return null;
    }

    /// Returns the stable persisted value for this browse view.
    pub fn settingValue(self: BrowseView) []const u8 {
        return switch (self) {
            .list => "list",
            .vertical_art => "vertical_art",
            .horizontal_coverflow => "horizontal_coverflow",
        };
    }
};

test "BrowseView cycles in launcher order" {
    try std.testing.expectEqual(BrowseView.vertical_art, BrowseView.list.next());
    try std.testing.expectEqual(BrowseView.horizontal_coverflow, BrowseView.vertical_art.next());
    try std.testing.expectEqual(BrowseView.list, BrowseView.horizontal_coverflow.next());
}

test "BrowseView accepts only persisted view values" {
    try std.testing.expectEqual(BrowseView.list, BrowseView.fromSetting("list").?);
    try std.testing.expectEqual(BrowseView.vertical_art, BrowseView.fromSetting("vertical_art").?);
    try std.testing.expectEqual(BrowseView.horizontal_coverflow, BrowseView.fromSetting("horizontal_coverflow").?);
    try std.testing.expect(BrowseView.fromSetting("unknown") == null);
}

test "BrowseView emits stable setting values" {
    try std.testing.expectEqualStrings("list", BrowseView.list.settingValue());
    try std.testing.expectEqualStrings("vertical_art", BrowseView.vertical_art.settingValue());
    try std.testing.expectEqualStrings("horizontal_coverflow", BrowseView.horizontal_coverflow.settingValue());
}
