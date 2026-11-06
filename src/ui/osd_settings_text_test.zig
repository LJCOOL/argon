//! Exercises osd settings text behavior and regression cases.

const subject = @import("osd_settings_text.zig");
const atlas = subject.TestAccess.atlas;
const fitSettingsValueText = subject.fitSettingsValueText;
const mutedSettingsTextColour = subject.mutedSettingsTextColour;
const settingsOverlayValue = subject.settingsOverlayValue;
const settingsOverlayRowDisabled = subject.settingsOverlayRowDisabled;
const std = @import("std");
const ui = subject.TestAccess.ui;

test "settings card truncates long values within the value region" {
    const atl = atlas.getAtlas(.regular, 28.0);
    var buffer: [96]u8 = undefined;
    const value = fitSettingsValueText(atl, "an-overlay-name-that-does-not-fit", 154.0, &buffer);

    try std.testing.expect(std.mem.endsWith(u8, value, "..."));
    try std.testing.expect(@as(f64, atlas.measureText(atl, value)) <= 154.0);
    try std.testing.expectEqualStrings("Fit", fitSettingsValueText(atl, "Fit", 114.0, &buffer));
}

test "settings card keeps overlay visible but unavailable during stretch" {
    try std.testing.expectEqualStrings("Unavailable", settingsOverlayValue(.stretch, true, true));
    try std.testing.expectEqualStrings("None", settingsOverlayValue(.fit, false, true));
    try std.testing.expectEqualStrings("On", settingsOverlayValue(.integer, true, true));
    try std.testing.expectEqualStrings("Off", settingsOverlayValue(.fit, true, false));
}

test "disabled settings text uses opaque readable colors" {
    const background = 0xff101010;
    const foreground = 0xfff0f0f0;
    const muted = mutedSettingsTextColour(foreground, background);

    try std.testing.expectEqual(@as(u8, 0xff), @as(u8, @truncate(muted >> 24)));
    try std.testing.expect(ui.contrastRatio(muted, background) >= 3.0);
}

test "settings text fitting preserves UTF-8 boundaries and borrowed storage" {
    const atl = atlas.getAtlas(.regular, 28.0);
    var buffer: [96]u8 = undefined;
    var tiny: [2]u8 = undefined;
    const input: []const u8 = "Fit";
    try std.testing.expectEqualStrings("", fitSettingsValueText(atl, input, 0, &buffer));
    try std.testing.expectEqualStrings("", fitSettingsValueText(atl, input, 114, &tiny));
    try std.testing.expectEqualStrings("", fitSettingsValueText(atl, "an-overlay-name-that-does-not-fit", @as(f64, atlas.measureText(atl, "...")) / 2, &buffer));
    const borrowed = fitSettingsValueText(atl, input, 114, &buffer);
    try std.testing.expectEqualStrings(input, borrowed);
    try std.testing.expect(borrowed.ptr == input.ptr);
    const max_width: f64 = atlas.measureText(atl, "é...");
    const fitted = fitSettingsValueText(atl, "éééééééééééééééééééé", max_width, &buffer);
    try std.testing.expect(std.mem.endsWith(u8, fitted, "..."));
    try std.testing.expect(std.unicode.utf8ValidateSlice(fitted));
    try std.testing.expect(@as(f64, atlas.measureText(atl, fitted)) <= max_width);
    try std.testing.expect(fitted.ptr == buffer[0..].ptr);
}

test "overlay row greys out in stretch and when the mode has no overlay" {
    try std.testing.expect(settingsOverlayRowDisabled(.stretch, true));
    try std.testing.expect(settingsOverlayRowDisabled(.fit, false));
    try std.testing.expect(settingsOverlayRowDisabled(.integer, false));
    try std.testing.expect(!settingsOverlayRowDisabled(.fit, true));
    try std.testing.expect(!settingsOverlayRowDisabled(.overscale, true));
}

test "filter row reads Unavailable in integer and overscale" {
    try std.testing.expectEqualStrings("Unavailable", subject.settingsFilterValue(.integer, .bilinear));
    try std.testing.expectEqualStrings("Unavailable", subject.settingsFilterValue(.overscale, .nearest));
    try std.testing.expectEqualStrings("Bilinear", subject.settingsFilterValue(.fit, .bilinear));
    try std.testing.expectEqualStrings("Nearest", subject.settingsFilterValue(.stretch, .nearest));
}

test "effect row reads Unavailable outside integer and overscale" {
    try std.testing.expectEqualStrings("Unavailable", subject.settingsEffectValue(.fit, .lcd));
    try std.testing.expectEqualStrings("Unavailable", subject.settingsEffectValue(.stretch, .off));
    try std.testing.expect(!std.mem.eql(u8, "Unavailable", subject.settingsEffectValue(.integer, .lcd)));
    try std.testing.expect(!std.mem.eql(u8, "Unavailable", subject.settingsEffectValue(.overscale, .off)));
}
