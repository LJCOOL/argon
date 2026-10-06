//! Defines the persisted launcher browse-view state.

const std = @import("std");

/// Selects the launcher browse presentation and its persisted setting value.
pub const BrowseView = enum {
    list,
    vertical_coverflow,
    horizontal_coverflow,

    /// Returns the next browse view in launcher cycle order.
    pub fn next(self: BrowseView) BrowseView {
        return switch (self) {
            .list => .vertical_coverflow,
            .vertical_coverflow => .horizontal_coverflow,
            .horizontal_coverflow => .list,
        };
    }

    /// Parses a persisted browse-view value, returning null for unknown values.
    pub fn fromSetting(value: []const u8) ?BrowseView {
        if (std.mem.eql(u8, value, "list")) return .list;
        if (std.mem.eql(u8, value, "vertical_coverflow")) return .vertical_coverflow;
        if (std.mem.eql(u8, value, "horizontal_coverflow")) return .horizontal_coverflow;
        return null;
    }

    /// Returns the stable persisted value for this browse view.
    pub fn settingValue(self: BrowseView) []const u8 {
        return switch (self) {
            .list => "list",
            .vertical_coverflow => "vertical_coverflow",
            .horizontal_coverflow => "horizontal_coverflow",
        };
    }
};

/// Tracks two fully visible covers through selection changes.
pub const CoverTransition = @import("cover_transition.zig");
