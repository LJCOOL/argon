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
    try std.testing.expect(!result.overlay);
}

test "parseConsoleOverrides: integer mode" {
    const content =
        \\[GBA]
        \\scale_mode = "integer"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.integer, result.scale_mode);
    try std.testing.expect(!result.overlay);
}

test "parseConsoleOverrides: stretch mode" {
    const content =
        \\[GBA]
        \\scale_mode = "stretch"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.stretch, result.scale_mode);
    try std.testing.expect(!result.overlay);
}

test "parseConsoleOverrides: unknown junk defaults to fit" {
    const content =
        \\[GBA]
        \\scale_mode = "banana"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expect(!result.overlay);
}

test "parseConsoleOverrides: missing scale mode falls back to default" {
    const content =
        \\[GBA]
        \\overlay_index = "2"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", .fit, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expect(result.overlay);
}

test "parseConsoleOverrides: missing section returns defaults" {
    const content =
        \\[SNES]
        \\scale_mode = "integer"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expect(!result.overlay);
}

test "parseConsoleOverrides: empty content returns defaults" {
    const result = parseConsoleOverridesFromContent("", "GBA", null, .lcd);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expect(!result.overlay);
}

test "parseConsoleOverrides: overlay on" {
    try std.testing.expect(parseConsoleOverridesFromContent("[GBA]\noverlay = \"on\"\n", "GBA", null, .lcd).overlay);
}

test "parseConsoleOverrides: overlay off" {
    try std.testing.expect(!parseConsoleOverridesFromContent("[GBA]\noverlay = \"off\"\n", "GBA", null, .lcd).overlay);
}

test "parseConsoleOverrides: legacy overlay_index above zero reads as on" {
    try std.testing.expect(parseConsoleOverridesFromContent("[GBA]\noverlay_index = \"2\"\n", "GBA", null, .lcd).overlay);
}

test "parseConsoleOverrides: legacy overlay_index zero reads as off" {
    try std.testing.expect(!parseConsoleOverridesFromContent("[GBA]\noverlay_index = \"0\"\n", "GBA", null, .lcd).overlay);
}

test "parseConsoleOverrides: garbage legacy overlay_index reads as off" {
    try std.testing.expect(!parseConsoleOverridesFromContent("[GBA]\noverlay_index = \"x\"\n", "GBA", null, .lcd).overlay);
}

test "parseConsoleOverrides: overlay key wins over legacy overlay_index" {
    try std.testing.expect(!parseConsoleOverridesFromContent("[GBA]\noverlay_index = \"2\"\noverlay = \"off\"\n", "GBA", null, .lcd).overlay);
    try std.testing.expect(parseConsoleOverridesFromContent("[GBA]\noverlay_index = \"0\"\noverlay = \"on\"\n", "GBA", null, .lcd).overlay);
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
