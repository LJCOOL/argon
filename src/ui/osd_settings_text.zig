//! Fits settings text and derives readable colours and placement.

const std = @import("std");
const atlas = @import("atlas");
const ui = @import("ui");
const ScaleMode = @import("osd_settings.zig").ScaleMode;
const ScalingFilter = @import("osd_settings.zig").ScalingFilter;
const display_effect = @import("display_effect");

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

/// Labels the filter row: Unavailable in Integer and Overscale, else the selected filter.
pub fn settingsFilterValue(mode: ScaleMode, filter: ScalingFilter) []const u8 {
    if (mode == .integer or mode == .overscale) return "Unavailable";
    return filter.label();
}

/// Labels the effect row: the selected effect in Integer and Overscale, else Unavailable.
pub fn settingsEffectValue(mode: ScaleMode, effect: display_effect.DisplayEffect) []const u8 {
    if (mode != .integer and mode != .overscale) return "Unavailable";
    return display_effect.label(effect);
}

/// Greys out the overlay row in Stretch and when the current mode has no overlay file.
pub fn settingsOverlayRowDisabled(mode: ScaleMode, available: bool) bool {
    return mode == .stretch or !available;
}

/// Labels the overlay row: Unavailable in Stretch, None without a file, else On or Off.
pub fn settingsOverlayValue(mode: ScaleMode, available: bool, on: bool) []const u8 {
    if (mode == .stretch) return "Unavailable";
    if (!available) return "None";
    return if (on) "On" else "Off";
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const ui = ModuleTestOwner.ui;
} else struct {};
