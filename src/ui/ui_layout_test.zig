//! Exercises ui layout behavior and regression cases.

const subject = @import("ui_layout.zig");
const Layout = subject.TestAccess.Layout;
const body_font = subject.body_font;
const row_pitch = subject.row_pitch;

const std = @import("std");

test "Flip and 1024x768 layout defaults scale row and body font" {
    const flip = Layout.init(752, 560, null, 2);
    try std.testing.expectEqual(@as(u32, 44), flip.px(row_pitch));
    try std.testing.expectEqual(@as(u32, 32), flip.px(body_font));
    const large = Layout.init(1024, 768, null, 3);
    try std.testing.expectEqual(@as(u32, 66), large.px(row_pitch));
    try std.testing.expectEqual(@as(u32, 48), large.px(body_font));
}

test "viewport floors design dimensions and centers physical remainder" {
    const layout = Layout.init(1025, 769, null, 3);
    try std.testing.expectEqual(@as(u32, 341), layout.viewport_width);
    try std.testing.expectEqual(@as(u32, 256), layout.viewport_height);
    try std.testing.expectEqual(@as(u32, 1), layout.origin_x);
    try std.testing.expectEqual(@as(u32, 0), layout.origin_y);
}

test "invalid preference falls back to device default" {
    try std.testing.expectEqual(@as(u8, 2), Layout.init(752, 560, 0, 2).scale);
    try std.testing.expectEqual(@as(u8, 2), Layout.init(752, 560, 3, 2).scale);
    try std.testing.expectEqual(@as(u8, 1), Layout.init(752, 560, 1, 2).scale);
}

test "fit rejects a scale when largest dialog cannot fit" {
    const flip = Layout.init(752, 560, null, 2);
    try std.testing.expect(flip.fits(2));
    try std.testing.expect(!flip.fits(3));
    const large = Layout.init(1024, 768, null, 3);
    try std.testing.expect(large.fits(3));
    try std.testing.expect(!large.fits(4));
}

test "one-row content state fits at its exact height and rejects one unit less" {
    const exact = Layout.init(320, 82, null, 1);
    const short = Layout.init(320, 81, null, 1);
    try std.testing.expect(exact.fitsState(1, .row));
    try std.testing.expect(!short.fitsState(1, .row));
    try std.testing.expect(!exact.fits(1)); // The dialog state still has to fit.
}

test "dialog replaces row and fits at its exact height" {
    const exact = Layout.init(320, 240, null, 1);
    const short = Layout.init(320, 239, null, 1);
    try std.testing.expect(exact.fitsState(1, .dialog));
    try std.testing.expect(!short.fitsState(1, .dialog));
    try std.testing.expect(exact.fits(1));
    try std.testing.expect(!short.fits(1));
}
