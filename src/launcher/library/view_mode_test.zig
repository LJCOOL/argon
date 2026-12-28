//! Exercises view mode behavior and regression cases.

const subject = @import("view_mode.zig");
const BrowseView = subject.BrowseView;
const std = @import("std");

test "BrowseView cycles in launcher order" {
    try std.testing.expectEqual(BrowseView.vertical_coverflow, BrowseView.list.next());
    try std.testing.expectEqual(BrowseView.horizontal_coverflow, BrowseView.vertical_coverflow.next());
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

test "vertical coverflow survives persisted settings" {
    const restored = BrowseView.fromSetting("vertical_coverflow");
    try std.testing.expect(restored != null);
    try std.testing.expectEqualStrings("vertical_coverflow", restored.?.settingValue());
}

test "vertical cover transitions fade and travel in the navigation direction" {
    var state = subject.CoverTransition.settled(3);
    try std.testing.expect(state.cards[0] == null);
    try std.testing.expectEqual(@as(f32, 0), state.cards[1].?.position);
    try std.testing.expectEqual(@as(f32, 1), state.cards[1].?.opacity);
    state.retarget(4);
    state.sample(0.5);
    try std.testing.expectEqual(@as(usize, 3), state.cards[0].?.index);
    try std.testing.expectEqual(@as(f32, -0.5), state.cards[0].?.position);
    try std.testing.expectEqual(@as(f32, 0.5), state.cards[0].?.opacity);
    try std.testing.expectEqual(@as(usize, 4), state.cards[1].?.index);
    try std.testing.expectEqual(@as(f32, 0.5), state.cards[1].?.position);
    try std.testing.expectEqual(@as(f32, 0.5), state.cards[1].?.opacity);
    state.sample(1);
    try std.testing.expect(state.cards[0] == null);
    state.retarget(2);
    state.sample(0.5);
    try std.testing.expectEqual(@as(f32, 0.5), state.cards[0].?.position);
    try std.testing.expectEqual(@as(f32, -0.5), state.cards[1].?.position);
}

test "vertical repeated input and reversal preserve retained cover positions and opacity" {
    var state = subject.CoverTransition.settled(3);
    state.retarget(4);
    state.sample(0.4);
    const incoming = state.cards[1].?;
    state.retarget(5);
    try std.testing.expectEqual(incoming, state.cards[0].?);
    state.sample(0.3);
    const before = state.cards;
    state.retarget(4);
    try std.testing.expectEqual(before[1].?, state.cards[0].?);
    try std.testing.expectEqual(before[0].?, state.cards[1].?);
    state.sample(1);
    try std.testing.expect(state.cards[0] == null);
    try std.testing.expectEqual(@as(usize, 4), state.cards[1].?.index);
    try std.testing.expectEqual(@as(f32, 1), state.cards[1].?.opacity);
}
