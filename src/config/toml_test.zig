//! Exercises toml behavior and regression cases.

const subject = @import("toml.zig");
const freeParseResult = subject.freeParseResult;
const freeThemes = subject.freeThemes;
const parse = subject.parse;
const parseStringSetting = subject.parseStringSetting;
const parseTheme = subject.parseTheme;
const parseThemesArray = subject.parseThemesArray;
const std = @import("std");

test "parse basic system.toml" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Game Boy Advance"
        \\core = "gpSP"
        \\extensions = [".gba"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("Game Boy Advance", result.name.?);
    try std.testing.expect(result.core != null);
    try std.testing.expectEqualStrings("gpSP", result.core.?);
    try std.testing.expectEqual(@as(usize, 1), result.extensions.len);
    try std.testing.expectEqualStrings(".gba", result.extensions[0]);
    try std.testing.expectEqual(@as(usize, 0), result.tags.len);
}

test "parse ignores unknown fields" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Game Boy Advance"
        \\unknown_key = "some_value"
        \\extensions = [".gba"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("Game Boy Advance", result.name.?);
    try std.testing.expectEqual(@as(usize, 1), result.extensions.len);
}

test "parse multi-element array" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Game Boy"
        \\extensions = [".gb", ".gbc"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 2), result.extensions.len);
    try std.testing.expectEqualStrings(".gb", result.extensions[0]);
    try std.testing.expectEqualStrings(".gbc", result.extensions[1]);
}

test "parse system tags" {
    const result = try parse(std.testing.allocator, "tags = [\"OLD\"]\ntags = [\"GENESIS\", \"MEGA DRIVE\"]\n");
    defer freeParseResult(std.testing.allocator, result);

    try std.testing.expectEqual(@as(usize, 2), result.tags.len);
    try std.testing.expectEqualStrings("GENESIS", result.tags[0]);
    try std.testing.expectEqualStrings("MEGA DRIVE", result.tags[1]);
}

test "parse empty system tags" {
    const result = try parse(std.testing.allocator, "tags = []\n");
    defer freeParseResult(std.testing.allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.tags.len);
}

test "parse empty extensions" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Tools"
        \\extensions = []
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.extensions.len);
}

test "parse aspect_ratio" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\aspect_ratio = "4:3"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.aspect_ratio != null);
    try std.testing.expectEqualStrings("4:3", result.aspect_ratio.?);
}

test "parse overlays section" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays.752x560]
        \\fit = ["bezels/fit.png"]
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse overlays section multiple entries" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\aspect_ratio = "4:3"
        \\[overlays.752x560]
        \\fit = ["bezels/fit.png"]
        \\integer = ["bezels/int.png"]
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);

    try std.testing.expectEqualStrings("4:3", result.aspect_ratio.?);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_integer.len);
    try std.testing.expectEqualStrings("bezels/int.png", result.overlays_integer[0]);
}

test "parse overlays unknown keys silently ignored" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays.752x560]
        \\unknown_key = ["ignored.png"]
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse overlays multiple paths per key" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays.752x560]
        \\fit = ["primary.png", "fallback.png"]
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 2), result.overlays_fit.len);
    try std.testing.expectEqualStrings("primary.png", result.overlays_fit[0]);
    try std.testing.expectEqualStrings("fallback.png", result.overlays_fit[1]);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse overlays empty section" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\[overlays.752x560]
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "parse core_options section" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "SNES"
        \\[core_options]
        \\snes9x_2005_overclock_cycles = "compatible"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 1), result.core_options.len);
    try std.testing.expectEqualStrings("snes9x_2005_overclock_cycles", result.core_options[0].key);
    try std.testing.expectEqualStrings("compatible", result.core_options[0].value);
}

test "parse core_options and overlays sections independent" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "SNES"
        \\[overlays.752x560]
        \\fit = ["bezels/fit.png"]
        \\[core_options]
        \\snes9x_2005_overclock_cycles = "compatible"
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 1), result.core_options.len);
    try std.testing.expectEqualStrings("snes9x_2005_overclock_cycles", result.core_options[0].key);
    try std.testing.expectEqualStrings("compatible", result.core_options[0].value);
}

test "parse no core_options section yields empty slice" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\core = "gpSP"
        \\extensions = [".gba"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 0), result.core_options.len);
}

test "parseTheme defaults" {
    const result = parseTheme("");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.foreground);
    try expectThemeAccent(result, 0xffc5a8ff);
}

test "parseStringSetting reads a top-level string key" {
    try std.testing.expectEqualStrings("playstation", parseStringSetting("button_layout = \"playstation\"", "button_layout").?);
}

test "parseStringSetting strips quotes and skips comments" {
    const content = "# button_layout = \"nintendo\"\n\nbutton_layout = \"playstation\"";
    try std.testing.expectEqualStrings("playstation", parseStringSetting(content, "button_layout").?);
}

test "parseStringSetting returns null for missing or empty keys" {
    try std.testing.expect(parseStringSetting("theme = \"dark\"", "button_layout") == null);
    try std.testing.expect(parseStringSetting("button_layout = \"\"", "button_layout") == null);
}

test "parseStringSetting ignores values inside sections" {
    const content = "[settings]\nbutton_layout = \"playstation\"";
    try std.testing.expect(parseStringSetting(content, "button_layout") == null);
}

fn expectThemeAccent(result: anytype, expected: u32) !void {
    try std.testing.expect(@hasField(@TypeOf(result), "accent"));
    if (comptime @hasField(@TypeOf(result), "accent")) {
        try std.testing.expectEqual(expected, @field(result, "accent"));
    }
}

test "parseTheme parses accent" {
    const result = parseTheme("accent = \"#ff6600\"");
    try expectThemeAccent(result, 0xffff6600);
}

test "parseTheme missing accent falls back to resulting foreground" {
    const result = parseTheme("foreground = \"#ffffff\"");
    try expectThemeAccent(result, 0xffffffff);
}

test "parseTheme invalid accent falls back to resulting foreground" {
    const result = parseTheme("foreground = \"#ffffff\"\naccent = \"invalid\"");
    try expectThemeAccent(result, 0xffffffff);
}

test "parseTheme falls back to final foreground regardless of field order" {
    const before = parseTheme("accent = \"invalid\"\nforeground = \"#ffffff\"");
    const after = parseTheme("foreground = \"#ffffff\"\naccent = \"invalid\"");
    try expectThemeAccent(before, 0xffffffff);
    try expectThemeAccent(after, 0xffffffff);
}

test "parseTheme invalid foreground leaves accent at default foreground" {
    const result = parseTheme("foreground = \"invalid\"\naccent = \"invalid\"");
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), result.foreground);
    try expectThemeAccent(result, 0xffc5a8ff);
}

test "parseTheme parses background" {
    const result = parseTheme("background = \"#e94560\"");
    try std.testing.expectEqual(@as(u32, 0xffe94560), result.background);
}

test "parseTheme parses all fields" {
    const content =
        \\background = "#12101A"
        \\foreground = "#eaeaea"
        \\accent = "#ff6600"
    ;
    const result = parseTheme(content);
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
    try std.testing.expectEqual(@as(u32, 0xffeaeaea), result.foreground);
    try expectThemeAccent(result, 0xffff6600);
}

test "parseThemesArray parses accent" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "Accent"
        \\background = "#12101A"
        \\foreground = "#eaeaea"
        \\accent = "#ff6600"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try expectThemeAccent(themes[0], 0xffff6600);
}

test "parseThemesArray legacy entry falls back accent to foreground" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "Legacy"
        \\background = "#12101A"
        \\foreground = "#ffffff"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try expectThemeAccent(themes[0], 0xffffffff);
}

test "parseThemesArray invalid accent falls back to resulting foreground" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "InvalidAccent"
        \\foreground = "#ffffff"
        \\accent = "invalid"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try expectThemeAccent(themes[0], 0xffffffff);
}

test "parseThemesArray invalid foreground leaves accent at default foreground" {
    const allocator = std.testing.allocator;
    const content =
        \\[[theme]]
        \\name = "InvalidForeground"
        \\foreground = "invalid"
        \\accent = "invalid"
    ;
    const themes = try parseThemesArray(allocator, content);
    defer freeThemes(allocator, themes);
    try std.testing.expectEqual(@as(u32, 0), themes[0].foreground);
    try expectThemeAccent(themes[0], 0);
}

test "parseTheme ignores unknown keys and comments" {
    const content =
        \\# This is a comment
        \\background = "#aabbcc"
        \\unknown = "#ffffff"
    ;
    const result = parseTheme(content);
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), result.background);
}

test "parseTheme invalid colour yields default" {
    const result = parseTheme("background = \"not-a-colour\"");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
}

test "parse empty content returns defaults" {
    const allocator = std.testing.allocator;
    const result = try parse(allocator, "");
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name == null);
    try std.testing.expect(result.core == null);
    try std.testing.expectEqual(@as(usize, 0), result.extensions.len);
    try std.testing.expect(result.aspect_ratio == null);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
    try std.testing.expectEqual(@as(usize, 0), result.core_options.len);
    try std.testing.expectEqual(false, result.requires_bios);
    try std.testing.expectEqual(false, result.touch_controls);
    try std.testing.expectEqual(false, result.n64_control_layouts);
}

test "parse requires_bios true" {
    const allocator = std.testing.allocator;
    const content =
        \\requires_bios = true
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(true, result.requires_bios);
}

test "parse requires_bios false" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "Test"
        \\requires_bios = false
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(false, result.requires_bios);
    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("Test", result.name.?);
}

test "parse touch_controls true" {
    const allocator = std.testing.allocator;
    const content =
        \\touch_controls = true
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(true, result.touch_controls);
}

test "parse n64_control_layouts true" {
    const allocator = std.testing.allocator;
    const content =
        \\n64_control_layouts = true
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(true, result.n64_control_layouts);
}

test "parse malformed line without equals" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GBA"
        \\garbage line with no equals
        \\core = "gpSP"
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("GBA", result.name.?);
    try std.testing.expect(result.core != null);
    try std.testing.expectEqualStrings("gpSP", result.core.?);
}

test "parse realistic full system.toml" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "SNES"
        \\core = "snes9x_2005_plus"
        \\extensions = [".sfc", ".smc", ".fig"]
        \\aspect_ratio = "4:3"
        \\scale_mode = "fit"
        \\requires_bios = false
        \\[overlays.752x560]
        \\fit = ["bezels/fit_snes.png"]
        \\integer = ["bezels/int_snes.png"]
        \\[core_options]
        \\snes9x_2005_overclock_cycles = "compatible"
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name != null);
    try std.testing.expectEqualStrings("SNES", result.name.?);
    try std.testing.expect(result.core != null);
    try std.testing.expectEqualStrings("snes9x_2005_plus", result.core.?);
    try std.testing.expectEqual(@as(usize, 3), result.extensions.len);
    try std.testing.expectEqualStrings(".sfc", result.extensions[0]);
    try std.testing.expectEqualStrings(".smc", result.extensions[1]);
    try std.testing.expectEqualStrings(".fig", result.extensions[2]);
    try std.testing.expect(result.aspect_ratio != null);
    try std.testing.expectEqualStrings("4:3", result.aspect_ratio.?);
    try std.testing.expect(result.scale_mode != null);
    try std.testing.expectEqualStrings("fit", result.scale_mode.?);
    try std.testing.expectEqual(false, result.requires_bios);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/fit_snes.png", result.overlays_fit[0]);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_integer.len);
    try std.testing.expectEqualStrings("bezels/int_snes.png", result.overlays_integer[0]);
    try std.testing.expectEqual(@as(usize, 1), result.core_options.len);
    try std.testing.expectEqualStrings("snes9x_2005_overclock_cycles", result.core_options[0].key);
    try std.testing.expectEqualStrings("compatible", result.core_options[0].value);
}

test "parseTheme invalid hex colour '#' prefix only returns default" {
    const result = parseTheme("background = \"#\"");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
}

test "parseTheme invalid hex colour non-hex chars returns default" {
    const result = parseTheme("background = \"#GGGGGG\"");
    try std.testing.expectEqual(@as(u32, 0xff12101a), result.background);
}

test "parse string array trailing comma" {
    const allocator = std.testing.allocator;
    const content =
        \\extensions = [".gba", ".zip",]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expectEqual(@as(usize, 2), result.extensions.len);
    try std.testing.expectEqualStrings(".gba", result.extensions[0]);
    try std.testing.expectEqualStrings(".zip", result.extensions[1]);
}

test "parse missing name and core" {
    const allocator = std.testing.allocator;
    const content =
        \\extensions = [".gba", ".gbc"]
    ;
    const result = try parse(allocator, content);
    defer freeParseResult(allocator, result);

    try std.testing.expect(result.name == null);
    try std.testing.expect(result.core == null);
    try std.testing.expectEqual(@as(usize, 2), result.extensions.len);
    try std.testing.expectEqualStrings(".gba", result.extensions[0]);
    try std.testing.expectEqualStrings(".gbc", result.extensions[1]);
}

const resolution_fixture =
    \\name = "GBA"
    \\core = "gpSP"
    \\extensions = [".gba"]
    \\tags = ["ADVANCE"]
    \\aspect_ratio = "3:2"
    \\scale_mode = "fit"
    \\[overlays.752x560]
    \\fit = ["bezels/752x560/first.png", "bezels/752x560/second.png"]
    \\integer = ["bezels/752x560/integer.png"]
    \\[overlays.1024x768]
    \\name = "Wrong name"
    \\extensions = [".wrong"]
    \\fit = ["bezels/1024x768/first.png"]
    \\integer = ["bezels/1024x768/integer.png"]
    \\[core_options]
    \\frameskip = "disabled"
;

test "resolution sets select exact dimensions" {
    const flip = try subject.parseForResolution(std.testing.allocator, resolution_fixture, .{ .width = 752, .height = 560 });
    defer freeParseResult(std.testing.allocator, flip);
    try std.testing.expectEqual(@as(usize, 2), flip.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/752x560/first.png", flip.overlays_fit[0]);
    try std.testing.expectEqualStrings("bezels/752x560/second.png", flip.overlays_fit[1]);
    try std.testing.expectEqualStrings("bezels/752x560/integer.png", flip.overlays_integer[0]);
    try std.testing.expectEqualStrings("GBA", flip.name.?);
    try std.testing.expectEqualStrings(".gba", flip.extensions[0]);
    try std.testing.expectEqualStrings("disabled", flip.core_options[0].value);
    const large = try subject.parseForResolution(std.testing.allocator, resolution_fixture, .{ .width = 1024, .height = 768 });
    defer freeParseResult(std.testing.allocator, large);
    try std.testing.expectEqual(@as(usize, 1), large.overlays_fit.len);
    try std.testing.expectEqualStrings("bezels/1024x768/first.png", large.overlays_fit[0]);
    try std.testing.expectEqualStrings("bezels/1024x768/integer.png", large.overlays_integer[0]);
    try std.testing.expectEqualStrings("GBA", large.name.?);
    try std.testing.expectEqualStrings(".gba", large.extensions[0]);
}

test "missing resolution set yields empty overlays" {
    const result = try subject.parseForResolution(std.testing.allocator, resolution_fixture, .{ .width = 640, .height = 480 });
    defer freeParseResult(std.testing.allocator, result);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
    try std.testing.expectEqualStrings("GBA", result.name.?);
}

test "omitted mode stays empty" {
    const result = try subject.parseForResolution(std.testing.allocator, "[overlays.752x560]\nfit = [\"fit.png\"]\n[overlays.1024x768]\ninteger = [\"other.png\"]", .{ .width = 752, .height = 560 });
    defer freeParseResult(std.testing.allocator, result);
    try std.testing.expectEqual(@as(usize, 1), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "legacy overlays are unavailable" {
    const content = "[overlays]\nfit = [\"legacy.png\"]\ninteger = [\"legacy.png\"]";
    const result = try subject.parseForResolution(std.testing.allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(std.testing.allocator, result);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
}

test "resolution-free parsing exposes only metadata" {
    const result = try parse(std.testing.allocator, resolution_fixture);
    defer freeParseResult(std.testing.allocator, result);
    try std.testing.expectEqualStrings("GBA", result.name.?);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), result.overlays_integer.len);
    const legacy = try parse(std.testing.allocator, "[overlays]\nfit = [\"legacy.png\"]");
    defer freeParseResult(std.testing.allocator, legacy);
    try std.testing.expectEqual(@as(usize, 0), legacy.overlays_fit.len);
}

test "malformed and unknown tables cannot supply overlays or root metadata" {
    for ([_][]const u8{ "overlays.0752x560", "overlays.752X560", "overlays.752x0", "overlays.752x560.extra", "unknown" }) |table| {
        const content = try std.fmt.allocPrint(std.testing.allocator, "name = \"GBA\"\n[{s}]\nname = \"Wrong\"\nfit = [\"wrong.png\"]", .{table});
        defer std.testing.allocator.free(content);
        const result = try subject.parseForResolution(std.testing.allocator, content, .{ .width = 752, .height = 560 });
        defer freeParseResult(std.testing.allocator, result);
        try std.testing.expectEqualStrings("GBA", result.name.?);
        try std.testing.expectEqual(@as(usize, 0), result.overlays_fit.len);
    }
}

fn parseResolutionWithFailingAllocator(allocator: std.mem.Allocator) !void {
    const result = try subject.parseForResolution(allocator, resolution_fixture, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);
}

test "resolution parsing releases every partial allocation" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseResolutionWithFailingAllocator, .{});
}

test "display table opts into overscale for the matching resolution" {
    const allocator = std.testing.allocator;
    const content =
        \\name = "GB"
        \\[display.752x560]
        \\overscale = true
    ;
    const match = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, match);
    try std.testing.expect(match.overscale);
    const other = try subject.parseForResolution(allocator, content, .{ .width = 640, .height = 480 });
    defer freeParseResult(allocator, other);
    try std.testing.expect(!other.overscale);
}

test "root display_effect names the system's native effect" {
    const allocator = std.testing.allocator;
    const named = try subject.parseForResolution(allocator, "display_effect = \"lcd\"\n", .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, named);
    try std.testing.expectEqualStrings("lcd", named.display_effect.?);
    const absent = try subject.parseForResolution(allocator, "name = \"NES\"\n", .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, absent);
    try std.testing.expect(absent.display_effect == null);
}

test "display table overscale false stays disabled" {
    const allocator = std.testing.allocator;
    const content =
        \\[display.752x560]
        \\overscale = false
    ;
    const result = try subject.parseForResolution(allocator, content, .{ .width = 752, .height = 560 });
    defer freeParseResult(allocator, result);
    try std.testing.expect(!result.overscale);
}
