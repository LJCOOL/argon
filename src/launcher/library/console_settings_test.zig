//! Exercises console settings behavior and regression cases.

const subject = @import("console_settings.zig");
const device = subject.TestAccess.device;
const display_effect = subject.TestAccess.display_effect;
const osd = subject.TestAccess.osd;
const parseConsoleOverridesFromContent = subject.parseConsoleOverridesFromContent;
const std = @import("std");

test "parseConsoleOverrides: fit mode" {
    const content =
        \\[GBA]
        \\scale_mode = "fit"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: integer mode" {
    const content =
        \\[GBA]
        \\scale_mode = "integer"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.integer, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: stretch mode" {
    const content =
        \\[GBA]
        \\scale_mode = "stretch"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.stretch, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: unknown junk defaults to fit" {
    const content =
        \\[GBA]
        \\scale_mode = "banana"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: missing scale mode falls back to default" {
    const content =
        \\[GBA]
        \\overlay_index = "2"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", .fit, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 2), result.overlay_index);
}

test "parseConsoleOverrides: missing section returns defaults" {
    const content =
        \\[SNES]
        \\scale_mode = "integer"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: empty content returns defaults" {
    const result = parseConsoleOverridesFromContent("", "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: overlay_index parsed correctly" {
    const content =
        \\[GBA]
        \\scale_mode = "fit"
        \\overlay_index = "3"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 3), result.overlay_index);
}

test "parseConsoleOverrides reads lcd" {
    const content =
        "[GBA]\n" ++
        "display_effect = \"lcd\"\n";
    try std.testing.expectEqual(display_effect.DisplayEffect.lcd, parseConsoleOverridesFromContent(content, "GBA", null, .lcd).display_effect);
}

test "parseConsoleOverrides drops disabled CRT effect" {
    const scanlines = parseConsoleOverridesFromContent("[NES]\ndisplay_effect = \"scanlines\"\n", "NES", null, .lcd);
    try std.testing.expectEqual(display_effect.DisplayEffect.off, scanlines.display_effect);
}

test "parseConsoleOverrides maps unknown effects to off" {
    const unknown = parseConsoleOverridesFromContent("[GBA]\ndisplay_effect = \"unsupported\"\n", "GBA", null, .lcd);
    try std.testing.expectEqual(display_effect.DisplayEffect.off, unknown.display_effect);
}

test "parseConsoleOverrides parses ds_layout" {
    const result = parseConsoleOverridesFromContent("[NDS]\nds_layout = \"single_screen\"\n", "NDS", null, .lcd);
    try std.testing.expectEqual(osd.DsLayout.single_screen, result.ds_layout);
    try std.testing.expect(result.ds_layout != osd.DsLayout.pip);
}

test "parseConsoleOverrides missing ds_layout defaults to pip" {
    const result = parseConsoleOverridesFromContent("[NDS]\nscale_mode = \"fit\"\n", "NDS", null, .lcd);
    try std.testing.expectEqual(osd.DsLayout.pip, result.ds_layout);
}

fn replicaSelectOverlayPath(
    buf: []u8,
    scale_mode: osd.ScaleMode,
    overlay_index: usize,
    overlays_fit: []const []const u8,
    overlays_integer: []const []const u8,
) ?[:0]const u8 {
    if (scale_mode == .stretch) return null;
    if (overlay_index == 0) return null;
    const array = if (scale_mode == .integer) overlays_integer else overlays_fit;
    const real_idx = overlay_index - 1;
    if (real_idx >= array.len) return null;
    return std.fmt.bufPrintZ(buf, "{s}/{s}.system/{s}", .{ device.systems_path, "GBA", array[real_idx] }) catch null;
}

test "selectOverlayPath: fit + valid index selects exactly array[idx-1]" {
    const overlays_fit = &[_][]const u8{ "bezels/fit1.png", "bezels/fit2.png" };
    const overlays_integer = &[_][]const u8{};
    var buf: [512]u8 = undefined;
    const path = replicaSelectOverlayPath(&buf, .fit, 2, overlays_fit, overlays_integer);
    try std.testing.expect(path != null);
    try std.testing.expect(std.mem.indexOf(u8, path.?, "bezels/fit2.png") != null);

    try std.testing.expect(std.mem.indexOf(u8, path.?, "bezels/fit1.png") == null);
}

test "selectOverlayPath: integer + valid index selects exactly array[idx-1]" {
    const overlays_fit = &[_][]const u8{};
    const overlays_integer = &[_][]const u8{ "bezels/int1.png", "bezels/int2.png" };
    var buf: [512]u8 = undefined;
    const path = replicaSelectOverlayPath(&buf, .integer, 1, overlays_fit, overlays_integer);
    try std.testing.expect(path != null);
    try std.testing.expect(std.mem.indexOf(u8, path.?, "bezels/int1.png") != null);
}

test "selectOverlayPath: index 0 returns null" {
    const overlays_fit = &[_][]const u8{"bezels/fit.png"};
    const overlays_integer = &[_][]const u8{"bezels/int.png"};
    var buf: [512]u8 = undefined;
    try std.testing.expect(replicaSelectOverlayPath(&buf, .fit, 0, overlays_fit, overlays_integer) == null);
    try std.testing.expect(replicaSelectOverlayPath(&buf, .integer, 0, overlays_fit, overlays_integer) == null);
}

test "selectOverlayPath: out-of-range index returns null" {
    const overlays_fit = &[_][]const u8{ "bezels/fit1.png", "bezels/fit2.png" };
    const overlays_integer = &[_][]const u8{"bezels/int.png"};
    var buf: [512]u8 = undefined;

    try std.testing.expect(replicaSelectOverlayPath(&buf, .fit, overlays_fit.len + 1, overlays_fit, overlays_integer) == null);
    try std.testing.expect(replicaSelectOverlayPath(&buf, .integer, overlays_integer.len + 1, overlays_fit, overlays_integer) == null);
}

test "selectOverlayPath: stretch returns null regardless of index" {
    const overlays_fit = &[_][]const u8{"bezels/fit.png"};
    const overlays_integer = &[_][]const u8{"bezels/int.png"};
    var buf: [512]u8 = undefined;
    try std.testing.expect(replicaSelectOverlayPath(&buf, .stretch, 0, overlays_fit, overlays_integer) == null);
    try std.testing.expect(replicaSelectOverlayPath(&buf, .stretch, 2, overlays_fit, overlays_integer) == null);
    try std.testing.expect(replicaSelectOverlayPath(&buf, .stretch, 99, overlays_fit, overlays_integer) == null);
}

test "selectOverlayPath: empty arrays return null" {
    const overlays_fit = &[_][]const u8{};
    const overlays_integer = &[_][]const u8{};
    var buf: [512]u8 = undefined;
    try std.testing.expect(replicaSelectOverlayPath(&buf, .fit, 1, overlays_fit, overlays_integer) == null);
    try std.testing.expect(replicaSelectOverlayPath(&buf, .integer, 1, overlays_fit, overlays_integer) == null);
}

test "console overrides default the filter and retain the shared saved selection" {
    const defaults = parseConsoleOverridesFromContent("[GBA]\n", "GBA", null, .lcd);
    try std.testing.expectEqual(subject.TestAccess.osd.ScalingFilter.nearest, defaults.scaling_filter);
    const saved = parseConsoleOverridesFromContent("[GBA]\nscale_mode = \"integer\"\nscaling_filter = \"bilinear\"\n", "GBA", null, .lcd);
    try std.testing.expectEqual(subject.TestAccess.osd.ScalingFilter.bilinear, saved.scaling_filter);
}

test "console overrides reject effects for the wrong display type" {
    const handhelds = [_][]const u8{ "GB", "GBA", "GG", "DS" };
    const consoles = [_][]const u8{ "NES", "SNES", "SMS", "MD", "PS1" };
    var buf: [128]u8 = undefined;
    for (handhelds) |tag| {
        const content = try std.fmt.bufPrint(&buf, "[{s}]\ndisplay_effect = \"crt\"\n", .{tag});
        try std.testing.expectEqual(display_effect.DisplayEffect.off, parseConsoleOverridesFromContent(content, tag, null, .lcd).display_effect);
    }
    for (consoles) |tag| {
        const content = try std.fmt.bufPrint(&buf, "[{s}]\ndisplay_effect = \"lcd\"\n", .{tag});
        try std.testing.expectEqual(display_effect.DisplayEffect.off, parseConsoleOverridesFromContent(content, tag, null, .off).display_effect);
    }
    try std.testing.expectEqual(display_effect.DisplayEffect.off, parseConsoleOverridesFromContent("[CUSTOM]\ndisplay_effect = \"crt\"\n", "CUSTOM", null, .off).display_effect);
}
