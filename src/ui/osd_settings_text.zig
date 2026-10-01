//! Fits settings text and derives readable colours and placement.

const std = @import("std");
const atlas = @import("atlas");
const ui = @import("ui");
const ScaleMode = @import("osd_settings.zig").ScaleMode;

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

/// Returns opaque muted text, retaining the original colour when contrast would fall below three.
pub fn mutedSettingsTextColour(color: u32, background: u32) u32 {
    const red = (((color >> 16) & 0xff) * 3 + ((background >> 16) & 0xff) * 2) / 5;
    const green = (((color >> 8) & 0xff) * 3 + ((background >> 8) & 0xff) * 2) / 5;
    const blue = ((color & 0xff) * 3 + (background & 0xff) * 2) / 5;
    const muted = 0xff000000 | (red << 16) | (green << 8) | blue;
    return if (ui.contrastRatio(muted, background) >= 3.0) muted else (color | 0xff000000);
}

/// Returns the preceding UTF-8 boundary. Assume valid input and an end offset within the slice.
pub fn previousUtf8Boundary(text: []const u8, end: usize) usize {
    if (end == 0) return 0;
    var boundary = end - 1;
    while (boundary > 0 and (text[boundary] & 0xc0) == 0x80) : (boundary -= 1) {}
    return boundary;
}

/// Fits text without allocation; returns borrowed input, static text, or supplied buffer storage. Assume valid UTF-8 input.
pub fn fitSettingsValueText(atl: *const atlas.Atlas, text: []const u8, max_width: f64, buffer: []u8) []const u8 {
    if (max_width <= 0.0 or buffer.len < 3) return "";
    if (@as(f64, atlas.measureText(atl, text)) <= max_width) return text;

    const ellipsis = "...";
    if (@as(f64, atlas.measureText(atl, ellipsis)) > max_width) return "";

    var prefix_end = text.len;
    while (true) {
        const candidate_len = prefix_end + ellipsis.len;
        if (candidate_len <= buffer.len) {
            @memcpy(buffer[0..prefix_end], text[0..prefix_end]);
            @memcpy(buffer[prefix_end..candidate_len], ellipsis);
            const candidate = buffer[0..candidate_len];
            if (@as(f64, atlas.measureText(atl, candidate)) <= max_width) return candidate;
        }
        if (prefix_end == 0) break;
        prefix_end = previousUtf8Boundary(text, prefix_end);
    }
    return ellipsis;
}

/// Returns a borrowed overlay label or a static unavailable or disabled label.
pub fn settingsOverlayValue(mode: ScaleMode, label: []const u8) []const u8 {
    if (mode == .stretch) return "Unavailable";
    if (std.ascii.eqlIgnoreCase(label, "none")) return "None";
    return label;
}

/// Centers visible glyph bounds; ignores missing glyphs and stops at malformed UTF-8. Returns supplied top without visible glyphs.
pub fn centeredSettingsTextY(atl: *const atlas.Atlas, text: []const u8, box_y: f64, box_h: f64) f64 {
    var min_top: f64 = 0.0;
    var max_bottom: f64 = 0.0;
    var found_glyph = false;
    var i: usize = 0;
    while (i < text.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(text[i]) catch break;
        if (i + seq_len > text.len) break;
        const codepoint = std.unicode.utf8Decode(text[i .. i + seq_len]) catch break;
        i += seq_len;

        const glyph = atlas.getGlyph(atl, codepoint) orelse continue;
        if (glyph.bitmap_w == 0 or glyph.bitmap_h == 0) continue;
        const glyph_top: f64 = -@as(f64, @floatCast(glyph.bearing_y));
        const glyph_bottom = glyph_top + @as(f64, @floatFromInt(glyph.bitmap_h));
        if (!found_glyph) {
            min_top = glyph_top;
            max_bottom = glyph_bottom;
            found_glyph = true;
        } else {
            min_top = @min(min_top, glyph_top);
            max_bottom = @max(max_bottom, glyph_bottom);
        }
    }
    if (!found_glyph) return box_y;
    return box_y + (box_h - (max_bottom - min_top)) / 2.0 - min_top;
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
