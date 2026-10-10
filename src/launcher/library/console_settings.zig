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
    overlay_index: usize = 0,
    /// Retains the shared Fit and Stretch filter.
    scaling_filter: osd.ScalingFilter = .nearest,
    /// Stores the selected display effect.
    display_effect: display_effect.DisplayEffect = .off,
};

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
    const filter_raw = platform.parseSectionString(content, system_tag, "scaling_filter");
    const filter = osd.ScalingFilter.fromString(filter_raw orelse "nearest");
    const effect_raw = platform.parseSectionString(content, system_tag, "display_effect");
    const effect: display_effect.DisplayEffect = if (effect_raw) |s| display_effect.fromString(s) else .off;
    return .{
        .scale_mode = scale,
        .overlay_index = overlay_idx,
        .display_effect = display_effect.forSystem(effect, system_tag),
        .scaling_filter = filter,
    };
}

/// Reads persisted overrides, defaulting missing values.
pub fn readConsoleOverrides(io: std.Io, allocator: std.mem.Allocator, system_tag: []const u8, default_scale_mode: ?osd.ScaleMode) ConsoleOverrides {
    const path = device.data_path ++ "/settings.toml";
    const scale_owned = settings.readSectionString(io, allocator, path, system_tag, "scale_mode");
    defer if (scale_owned) |s| allocator.free(s);
    const idx_owned = settings.readSectionString(io, allocator, path, system_tag, "overlay_index");
    defer if (idx_owned) |s| allocator.free(s);
    const filter_owned = settings.readSectionString(io, allocator, path, system_tag, "scaling_filter");
    defer if (filter_owned) |s| allocator.free(s);
    const filter = osd.ScalingFilter.fromString(filter_owned orelse "nearest");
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
        .display_effect = display_effect.forSystem(effect, system_tag),
        .scaling_filter = filter,
    };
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
