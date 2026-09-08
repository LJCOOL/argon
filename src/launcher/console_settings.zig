//! Reads per-console display, scale, and overlay settings.

const std = @import("std");
const device = @import("device");
const platform = @import("platform");
const osd = @import("osd");
const settings = @import("settings");
const display_effect = @import("display_effect");

/// Stores parsed console rendering overrides.
pub const ConsoleOverrides = struct {
    scale_mode: osd.ScaleMode = .fit,
    overlay_index: usize = 0,
    /// Stores the selected display effect.
    display_effect: display_effect.DisplayEffect = .off,
};

test "parseConsoleOverrides: fit mode" {
    const content =
        \\[GBA]
        \\scale_mode = "fit"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: integer mode" {
    const content =
        \\[GBA]
        \\scale_mode = "integer"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null);
    try std.testing.expectEqual(osd.ScaleMode.integer, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: stretch mode" {
    const content =
        \\[GBA]
        \\scale_mode = "stretch"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null);
    try std.testing.expectEqual(osd.ScaleMode.stretch, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: unknown junk defaults to fit" {
    const content =
        \\[GBA]
        \\scale_mode = "banana"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: missing scale mode falls back to default" {
    const content =
        \\[GBA]
        \\overlay_index = "2"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", .fit);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 2), result.overlay_index);
}

test "parseConsoleOverrides: missing section returns defaults" {
    const content =
        \\[SNES]
        \\scale_mode = "integer"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: empty content returns defaults" {
    const result = parseConsoleOverridesFromContent("", "GBA", null);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
}

test "parseConsoleOverrides: overlay_index parsed correctly" {
    const content =
        \\[GBA]
        \\scale_mode = "fit"
        \\overlay_index = "3"
    ;
    const result = parseConsoleOverridesFromContent(content, "GBA", null);
    try std.testing.expectEqual(osd.ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 3), result.overlay_index);
}

test "parseConsoleOverrides maps lcd to off" {
    const content =
        "[GBA]\n" ++
        "display_effect = \"lcd\"\n";
    try std.testing.expectEqual(display_effect.DisplayEffect.off, parseConsoleOverridesFromContent(content, "GBA", null).display_effect);
}

test "parseConsoleOverrides reads scanlines" {
    const scanlines = parseConsoleOverridesFromContent("[NES]\ndisplay_effect = \"scanlines\"\n", "NES", null);
    try std.testing.expectEqual(display_effect.DisplayEffect.scanlines, scanlines.display_effect);
}

test "parseConsoleOverrides maps unknown effects to off" {
    const unknown = parseConsoleOverridesFromContent("[GBA]\ndisplay_effect = \"unsupported\"\n", "GBA", null);
    try std.testing.expectEqual(display_effect.DisplayEffect.off, unknown.display_effect);
}

/// Parses overrides, defaulting invalid values safely.
pub fn parseConsoleOverridesFromContent(content: []const u8, system_tag: []const u8, default_scale_mode: ?osd.ScaleMode) ConsoleOverrides {
    const parsed_scale = platform.parseSectionString(content, system_tag, "scale_mode");
    const scale: osd.ScaleMode = if (parsed_scale) |s|
        osd.scaleModeFromString(s)
    else
        default_scale_mode orelse .fit;
    const overlay_idx_raw = platform.parseSectionString(content, system_tag, "overlay_index");
    const overlay_idx: usize = if (overlay_idx_raw) |s|
        std.fmt.parseInt(usize, s, 10) catch 0
    else
        0;
    const effect_raw = platform.parseSectionString(content, system_tag, "display_effect");
    const effect: display_effect.DisplayEffect = if (effect_raw) |s| display_effect.fromString(s) else .off;
    return .{
        .scale_mode = scale,
        .overlay_index = overlay_idx,
        .display_effect = effect,
    };
}

/// Reads persisted overrides, defaulting missing values.
pub fn readConsoleOverrides(io: std.Io, allocator: std.mem.Allocator, system_tag: []const u8, default_scale_mode: ?osd.ScaleMode) ConsoleOverrides {
    const path = device.data_path ++ "/settings.toml";
    const scale_owned = settings.readSectionString(io, allocator, path, system_tag, "scale_mode");
    defer if (scale_owned) |s| allocator.free(s);
    const idx_owned = settings.readSectionString(io, allocator, path, system_tag, "overlay_index");
    defer if (idx_owned) |s| allocator.free(s);
    const effect_owned = settings.readSectionString(io, allocator, path, system_tag, "display_effect");
    defer if (effect_owned) |s| allocator.free(s);

    const scale: osd.ScaleMode = if (scale_owned) |s|
        osd.scaleModeFromString(s)
    else
        default_scale_mode orelse .fit;
    const overlay_idx: usize = if (idx_owned) |s|
        std.fmt.parseInt(usize, s, 10) catch 0
    else
        0;
    const effect: display_effect.DisplayEffect = if (effect_owned) |s| display_effect.fromString(s) else .off;
    return .{
        .scale_mode = scale,
        .overlay_index = overlay_idx,
        .display_effect = effect,
    };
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
