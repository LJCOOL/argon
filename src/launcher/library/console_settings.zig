//! Reads per-console display, scale, and overlay settings.

const std = @import("std");
const device = @import("device");
const platform = @import("toml");
const osd = @import("osd");
const settings = @import("settings");
const display_effect = @import("display_effect");

/// Stores parsed console rendering overrides.
pub const ConsoleOverrides = struct {
    scale_mode: osd.ScaleMode = .fit,
    /// Shows the overlay for the current screen size when one exists.
    overlay: bool = false,
    /// Retains the shared Fit and Stretch filter.
    scaling_filter: osd.ScalingFilter = .nearest,
    /// Stores the selected display effect.
    display_effect: display_effect.DisplayEffect = .off,
    /// Selects the DS screen layout.
    ds_layout: osd.DsLayout = .pip,
};

/// Resolves a system package's display_effect name to the effect it offers.
pub const nativeEffect = display_effect.nativeEffect;

/// Parses overrides, defaulting invalid values safely.
pub fn parseConsoleOverridesFromContent(content: []const u8, system_tag: []const u8, default_scale_mode: ?osd.ScaleMode, native_effect: display_effect.DisplayEffect) ConsoleOverrides {
    const parsed_scale = platform.parseSectionString(content, system_tag, "scale_mode");
    const scale: osd.ScaleMode = if (parsed_scale) |s|
        osd.scaleModeFromString(s)
    else
        default_scale_mode orelse .fit;
    const overlay = if (platform.parseSectionString(content, system_tag, "overlay")) |s|
        std.mem.eql(u8, s, "on")
    else if (platform.parseSectionString(content, system_tag, "overlay_index")) |s|
        (std.fmt.parseInt(usize, s, 10) catch 0) > 0
    else
        false;
    const filter_raw = platform.parseSectionString(content, system_tag, "scaling_filter");
    const filter = osd.ScalingFilter.fromString(filter_raw orelse "nearest");
    const effect_raw = platform.parseSectionString(content, system_tag, "display_effect");
    const effect: display_effect.DisplayEffect = if (effect_raw) |s| display_effect.fromString(s) else .off;
    const layout_raw = platform.parseSectionString(content, system_tag, "ds_layout");
    return .{
        .scale_mode = scale,
        .overlay = overlay,
        .display_effect = display_effect.forSystem(effect, native_effect),
        .scaling_filter = filter,
        .ds_layout = osd.DsLayout.fromString(layout_raw orelse "pip"),
    };
}

/// Reads persisted overrides once, defaulting missing values.
pub fn readConsoleOverrides(io: std.Io, allocator: std.mem.Allocator, system_tag: []const u8, default_scale_mode: ?osd.ScaleMode, native_effect: display_effect.DisplayEffect) ConsoleOverrides {
    const path = device.data_path ++ "/settings.toml";
    const content = settings.readFileAlloc(io, allocator, path) orelse
        return parseConsoleOverridesFromContent("", system_tag, default_scale_mode, native_effect);
    defer allocator.free(content);
    return parseConsoleOverridesFromContent(content, system_tag, default_scale_mode, native_effect);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const display_effect = ModuleTestOwner.display_effect;
    /// Provides the original declaration for regression tests.
    pub const osd = ModuleTestOwner.osd;
} else struct {};
