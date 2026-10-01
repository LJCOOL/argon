//! Exercises osd settings text behavior and regression cases.

const subject = @import("osd_settings_text.zig");
const atlas = subject.TestAccess.atlas;
const fitSettingsValueText = subject.fitSettingsValueText;
const mutedSettingsTextColour = subject.mutedSettingsTextColour;
const settingsOverlayValue = subject.settingsOverlayValue;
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
    try std.testing.expectEqualStrings("Unavailable", settingsOverlayValue(.stretch, "bezel"));
    try std.testing.expectEqualStrings("None", settingsOverlayValue(.fit, "none"));
    try std.testing.expectEqualStrings("bezel", settingsOverlayValue(.integer, "bezel"));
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
    const label: []const u8 = "bezel";
    try std.testing.expect(settingsOverlayValue(.integer, label).ptr == label.ptr);
}
