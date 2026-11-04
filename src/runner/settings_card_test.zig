//! Exercises settings card behavior and regression cases.

const subject = @import("menu/settings_card.zig");
const setTheme = subject.setTheme;
const std = @import("std");

test "settings card stores all theme colours" {
    const old_background = subject.TestAccess.theme_background.*;
    const old_foreground = subject.TestAccess.theme_foreground.*;
    const old_accent = subject.TestAccess.theme_accent.*;
    defer setTheme(old_background, old_foreground, old_accent);

    setTheme(0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expectEqual(@as(u32, 0xff101010), subject.TestAccess.theme_background.*);
    try std.testing.expectEqual(@as(u32, 0xfff0f0f0), subject.TestAccess.theme_foreground.*);
    try std.testing.expectEqual(@as(u32, 0xffe94560), subject.TestAccess.theme_accent.*);
}

test "preview hold follows the configured auxiliary button" {
    const x: u32 = 1 << 9;
    const y: u32 = 1 << 1;
    try std.testing.expect(subject.TestAccess.previewHeld(.nintendo, x));
    try std.testing.expect(!subject.TestAccess.previewHeld(.nintendo, y));
    try std.testing.expect(subject.TestAccess.previewHeld(.playstation, y));
    try std.testing.expect(!subject.TestAccess.previewHeld(.playstation, x));
    try std.testing.expect(!subject.TestAccess.previewHeld(.playstation, 0));
}

const osd = @import("osd");
const console_settings = @import("console_settings");
const input_map = @import("input_map");

const empty_paths: []const []const u8 = &.{};

const FixtureParams = struct {
    console: console_settings.ConsoleOverrides,
    button_layout: input_map.ButtonLayout = .nintendo,
    system_tag: []const u8 = "DS",
    system_dir: []const u8 = "/mnt/SDCARD/Systems/DS.system",
    overlay_fit_paths: []const []const u8 = empty_paths,
    overlay_integer_paths: []const []const u8 = empty_paths,
    aspect_ratio_override: ?[]const u8 = null,
    overscale_allowed: bool = false,
};

test "initialize uses params without reading settings" {
    const params = FixtureParams{ .console = .{
        .scale_mode = .stretch,
        .scaling_filter = .bilinear,
        .display_effect = .lcd,
        .ds_layout = .single_screen,
    } };
    subject.initialize(&params, std.testing.allocator);
    try std.testing.expectEqual(osd.ScaleMode.stretch, subject.TestAccess.scale_mode.*);
    try std.testing.expectEqual(osd.ScalingFilter.bilinear, subject.TestAccess.scaling_filter.*);
    try std.testing.expectEqual(osd.DisplayEffect.lcd, subject.TestAccess.display_effect.*);
    try std.testing.expectEqual(osd.DsLayout.single_screen, subject.TestAccess.ds_layout.*);
}

test "cancel restores value saved mid-session" {
    const params = FixtureParams{ .console = .{ .scale_mode = .fit, .display_effect = .off } };
    subject.initialize(&params, std.testing.allocator);
    const saved = console_settings.parseConsoleOverridesFromContent(
        "[DS]\nscale_mode = \"stretch\"\ndisplay_effect = \"lcd\"\nds_layout = \"single_screen\"\n",
        "DS",
        null,
    );
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    try std.testing.expectEqual(osd.ScaleMode.stretch, subject.TestAccess.scale_mode.*);
    try std.testing.expectEqual(osd.DisplayEffect.lcd, subject.TestAccess.display_effect.*);
    try std.testing.expectEqual(osd.DsLayout.single_screen, subject.TestAccess.ds_layout.*);
}

test "saved overscale falls back to integer without opt-in" {
    const params = FixtureParams{ .console = .{ .scale_mode = .fit }, .system_tag = "GB" };
    subject.initialize(&params, std.testing.allocator);
    const saved = console_settings.parseConsoleOverridesFromContent("[GB]\nscale_mode = \"overscale\"\n", "GB", null);
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    try std.testing.expectEqual(osd.ScaleMode.integer, subject.TestAccess.scale_mode.*);
}

test "saved overscale is kept with opt-in" {
    const params = FixtureParams{ .console = .{ .scale_mode = .fit }, .system_tag = "GB", .overscale_allowed = true };
    subject.initialize(&params, std.testing.allocator);
    const saved = console_settings.parseConsoleOverridesFromContent("[GB]\nscale_mode = \"overscale\"\n", "GB", null);
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    try std.testing.expectEqual(osd.ScaleMode.overscale, subject.TestAccess.scale_mode.*);
    try std.testing.expect(subject.TestAccess.navigationState().overscale_allowed);
}

test "initialize resolves overscale without opt-in" {
    const params = FixtureParams{ .console = .{ .scale_mode = .overscale }, .system_tag = "GB" };
    subject.initialize(&params, std.testing.allocator);
    try std.testing.expectEqual(osd.ScaleMode.integer, subject.TestAccess.scale_mode.*);
    try std.testing.expect(!subject.TestAccess.navigationState().overscale_allowed);
}

test "reopening the card shows settings applied this session" {
    subject.resetSession();
    defer subject.resetSession();
    const params = FixtureParams{ .console = .{ .scale_mode = .fit, .display_effect = .off }, .system_tag = "GB", .overscale_allowed = true };
    subject.initialize(&params, std.testing.allocator);
    const saved = console_settings.parseConsoleOverridesFromContent("[GB]\nscale_mode = \"overscale\"\ndisplay_effect = \"lcd\"\n", "GB", null);
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    subject.TestAccess.recordApplied();
    subject.initialize(&params, std.testing.allocator);
    try std.testing.expectEqual(osd.ScaleMode.overscale, subject.TestAccess.scale_mode.*);
    try std.testing.expectEqual(osd.DisplayEffect.lcd, subject.TestAccess.display_effect.*);
}

test "a new session starts from launch params" {
    const params = FixtureParams{ .console = .{ .scale_mode = .stretch }, .system_tag = "GB" };
    subject.initialize(&params, std.testing.allocator);
    subject.TestAccess.recordApplied();
    subject.resetSession();
    const next = FixtureParams{ .console = .{ .scale_mode = .fit }, .system_tag = "GB" };
    subject.initialize(&next, std.testing.allocator);
    try std.testing.expectEqual(osd.ScaleMode.fit, subject.TestAccess.scale_mode.*);
}

test "overlay reload path is under params.system_dir" {
    const params = FixtureParams{ .console = .{ .scale_mode = .fit } };
    var buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings("/mnt/SDCARD/Systems/DS.system/bezels/752x560/fit.png", subject.TestAccess.overlayPath(&buf, &params, "bezels/752x560/fit.png").?);
    try std.testing.expect(subject.TestAccess.overlayPath(&buf, &params, "../escape.png") == null);
}
