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

const FixtureParams = struct {
    console: console_settings.ConsoleOverrides,
    button_layout: input_map.ButtonLayout = .nintendo,
    system_tag: []const u8 = "DS",
    native_display_effect: osd.DisplayEffect = .off,
    overlay_fit_path: ?[:0]const u8 = null,
    overlay_integer_path: ?[:0]const u8 = null,
    aspect_ratio_override: ?[]const u8 = null,
    overscale_allowed: bool = false,
    integer_allowed: bool = true,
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
        .lcd,
    );
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    try std.testing.expectEqual(osd.ScaleMode.stretch, subject.TestAccess.scale_mode.*);
    try std.testing.expectEqual(osd.DisplayEffect.lcd, subject.TestAccess.display_effect.*);
    try std.testing.expectEqual(osd.DsLayout.single_screen, subject.TestAccess.ds_layout.*);
}

test "saved overscale falls back to integer without opt-in" {
    const params = FixtureParams{ .console = .{ .scale_mode = .fit }, .system_tag = "GB" };
    subject.initialize(&params, std.testing.allocator);
    const saved = console_settings.parseConsoleOverridesFromContent("[GB]\nscale_mode = \"overscale\"\n", "GB", null, .off);
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    try std.testing.expectEqual(osd.ScaleMode.integer, subject.TestAccess.scale_mode.*);
}

test "saved overscale is kept with opt-in" {
    const params = FixtureParams{ .console = .{ .scale_mode = .fit }, .system_tag = "GB", .overscale_allowed = true };
    subject.initialize(&params, std.testing.allocator);
    const saved = console_settings.parseConsoleOverridesFromContent("[GB]\nscale_mode = \"overscale\"\n", "GB", null, .off);
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    try std.testing.expectEqual(osd.ScaleMode.overscale, subject.TestAccess.scale_mode.*);
    try std.testing.expect(subject.TestAccess.navigationState(&params).overscale_allowed);
}

test "initialize resolves overscale without opt-in" {
    const params = FixtureParams{ .console = .{ .scale_mode = .overscale }, .system_tag = "GB" };
    subject.initialize(&params, std.testing.allocator);
    try std.testing.expectEqual(osd.ScaleMode.integer, subject.TestAccess.scale_mode.*);
    try std.testing.expect(!subject.TestAccess.navigationState(&params).overscale_allowed);
}

test "reopening the card shows settings applied this session" {
    subject.resetSession();
    defer subject.resetSession();
    const params = FixtureParams{ .console = .{ .scale_mode = .fit, .display_effect = .off }, .system_tag = "GB", .overscale_allowed = true };
    subject.initialize(&params, std.testing.allocator);
    const saved = console_settings.parseConsoleOverridesFromContent("[GB]\nscale_mode = \"overscale\"\ndisplay_effect = \"lcd\"\n", "GB", null, .lcd);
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

test "overlay stays on across a mode without a file and returns with fit" {
    subject.resetSession();
    defer subject.resetSession();
    const params = FixtureParams{ .console = .{ .scale_mode = .fit, .overlay = true }, .system_tag = "GBA", .overlay_fit_path = "/missing/752x560.fit.png" };
    subject.initialize(&params, std.testing.allocator);
    try std.testing.expectEqualStrings("/missing/752x560.fit.png", subject.TestAccess.activeOverlayPath(&params).?);
    try std.testing.expect(osd.get().settings_overlay_available);

    subject.TestAccess.applyScaleMode(&params, std.testing.allocator, .integer);
    try std.testing.expect(subject.TestAccess.overlay.*);
    try std.testing.expect(subject.TestAccess.activeOverlayPath(&params) == null);
    try std.testing.expect(!osd.get().settings_overlay_available);

    subject.TestAccess.applyScaleMode(&params, std.testing.allocator, .fit);
    try std.testing.expect(subject.TestAccess.overlay.*);
    try std.testing.expectEqualStrings("/missing/752x560.fit.png", subject.TestAccess.activeOverlayPath(&params).?);
}

test "apply records the overlay choice for the session" {
    subject.resetSession();
    defer subject.resetSession();
    const params = FixtureParams{ .console = .{ .scale_mode = .fit, .overlay = true }, .system_tag = "GBA" };
    subject.initialize(&params, std.testing.allocator);
    subject.TestAccess.recordApplied();
    const off = FixtureParams{ .console = .{ .scale_mode = .fit }, .system_tag = "GBA" };
    subject.initialize(&off, std.testing.allocator);
    try std.testing.expect(subject.TestAccess.overlay.*);
}

test "saved integer falls back to fit without Integer" {
    const params = FixtureParams{ .console = .{ .scale_mode = .integer }, .system_tag = "PS", .integer_allowed = false };
    subject.initialize(&params, std.testing.allocator);
    try std.testing.expectEqual(osd.ScaleMode.fit, subject.TestAccess.scale_mode.*);
    const saved = console_settings.parseConsoleOverridesFromContent("[PS]\nscale_mode = \"overscale\"\n", "PS", null, .off);
    subject.TestAccess.applySaved(&params, std.testing.allocator, saved);
    try std.testing.expectEqual(osd.ScaleMode.fit, subject.TestAccess.scale_mode.*);
    try std.testing.expect(!subject.TestAccess.navigationState(&params).integer_allowed);
}
