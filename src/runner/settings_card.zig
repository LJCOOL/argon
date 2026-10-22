//! Manages runner scale, overlay, and display-effect settings.
const std = @import("std");
const linux = std.os.linux;

const libretro = @import("libretro.zig");
const video = @import("video.zig");
const osd = @import("osd");
const display_effect_mod = @import("display_effect");
const input = @import("input.zig");
const device = @import("device");
const settings = @import("settings");
const log = @import("log.zig");
const input_map = @import("input_map");

var scale_mode: osd.ScaleMode = .fit;
var scaling_filter: osd.ScalingFilter = .nearest;
var display_effect: osd.DisplayEffect = .off;
var ds_layout: osd.DsLayout = .pip;
var overlay_index: u32 = 0;
var overlay_count: u32 = 0;
var previous_buttons: u32 = 0;
var system_tag: []const u8 = undefined;
var theme_background: u32 = 0xff12101a;
var theme_foreground: u32 = 0xffc5a8ff;
var theme_accent: u32 = 0xffe14b58;

fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn buttonBit(button: input_map.FaceButton) u32 {
    const id: u16 = switch (button) {
        .a => libretro.RETRO_DEVICE_ID_JOYPAD_A,
        .b => libretro.RETRO_DEVICE_ID_JOYPAD_B,
        .x => libretro.RETRO_DEVICE_ID_JOYPAD_X,
        .y => libretro.RETRO_DEVICE_ID_JOYPAD_Y,
    };
    return @as(u32, 1) << @as(u5, @intCast(id));
}

fn previewHeld(layout: input_map.ButtonLayout, buttons: u32) bool {
    return buttons & buttonBit(input_map.buttonForAction(layout, .auxiliary)) != 0;
}

/// Applies theme colors to settings card.
pub fn setTheme(background: u32, foreground: u32, accent: u32) void {
    theme_background = background;
    theme_foreground = foreground;
    theme_accent = accent;
    video.setOsdThemeColours(theme_background, theme_foreground, theme_accent);
}

fn loadOverlay(allocator: std.mem.Allocator, params: anytype) void {
    const paths: []const []const u8 = switch (osd.get().settings_scale_mode) {
        .integer => params.overlay_integer_paths,
        .fit => params.overlay_fit_paths,
        .stretch => &.{},
    };
    overlay_count = paths.len + 1;
    if (overlay_index == 0) {
        video.reloadOverlay(allocator, "");
        osd.get().settings_overlay_label = "None";
        return;
    }
    const path_index = overlay_index - 1;
    if (path_index >= paths.len) {
        video.reloadOverlay(allocator, "");
        osd.get().settings_overlay_label = "None";
        return;
    }
    var path_buf: [512]u8 = undefined;
    const roots = device.release_paths.Roots.fromEnvironment() catch {
        video.reloadOverlay(allocator, "");
        osd.get().settings_overlay_label = "None";
        return;
    };
    const overlay_path = roots.overlayFile(path_buf[0 .. path_buf.len - 1], system_tag, paths[path_index]) catch {
        video.reloadOverlay(allocator, "");
        osd.get().settings_overlay_label = "None";
        return;
    };
    path_buf[overlay_path.len] = 0;
    const path: [:0]const u8 = path_buf[0..overlay_path.len :0];
    video.reloadOverlay(allocator, path);
    const stem = std.fs.path.stem(paths[path_index]);
    osd.setSettingsOverlayLabel(stem);
}

fn applyScaleMode(params: anytype, allocator: std.mem.Allocator, new_mode: osd.ScaleMode) void {
    osd.get().settings_scale_mode = new_mode;
    scale_mode = new_mode;

    const paths: []const []const u8 = if (new_mode == .integer) params.overlay_integer_paths else params.overlay_fit_paths;
    overlay_index = @intCast(osd.clampOverlayIndexForMode(new_mode, overlay_index, paths.len));
    const dims = video.getBaseDimensions();
    const geometry = libretro.c.retro_game_geometry{
        .base_width = dims.w,
        .base_height = dims.h,
        .aspect_ratio = 0,
        .max_width = dims.w,
        .max_height = dims.h,
    };
    video.setScaleParams(scale_mode, params.aspect_ratio_override, geometry);
    loadOverlay(allocator, params);
    osd.get().settings_card_tile_ready = false;
}

/// Restores the saved DS layout for game startup or settings cancellation.
pub fn restoreDsLayout(params: anytype, allocator: std.mem.Allocator) void {
    const saved = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", params.system_tag, "ds_layout");
    defer if (saved) |value| allocator.free(value);
    ds_layout = if (saved) |value| osd.DsLayout.fromString(value) else .pip;
    osd.get().settings_ds_layout = ds_layout;
    video.setDsLayout(ds_layout);
}

/// Loads settings and initializes display state.
pub fn initialize(params: anytype, allocator: std.mem.Allocator) void {
    osd.setSettingsButtonLayout(params.button_layout);
    restoreDsLayout(params, allocator);
    const saved_scale = settings.readSectionString(
        params.io,
        allocator,
        device.data_path ++ "/settings.toml",
        params.system_tag,
        "scale_mode",
    );
    defer if (saved_scale) |value| allocator.free(value);
    scale_mode = if (saved_scale) |value| osd.scaleModeFromString(value) else params.scale_mode;
    const saved_effect = settings.readSectionString(
        params.io,
        allocator,
        device.data_path ++ "/settings.toml",
        params.system_tag,
        "display_effect",
    );
    defer if (saved_effect) |value| allocator.free(value);
    display_effect = display_effect_mod.forSystem(if (saved_effect) |value| display_effect_mod.fromString(value) else .off, params.system_tag);
    const saved_filter = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", params.system_tag, "scaling_filter");
    defer if (saved_filter) |value| allocator.free(value);
    scaling_filter = if (saved_filter) |value| osd.ScalingFilter.fromString(value) else .nearest;
    osd.get().settings_scaling_filter = scaling_filter;
    video.setScalingFilter(scaling_filter);
    overlay_index = 0;
    osd.get().settings_scale_mode = scale_mode;
    osd.get().settings_display_effect = display_effect;
    osd.get().settings_system_tag = params.system_tag;
    osd.beginSettingsCard();
    osd.get().settings_overlay_label = "None";
    const paths: []const []const u8 = switch (scale_mode) {
        .integer => params.overlay_integer_paths,
        .fit, .stretch => params.overlay_fit_paths,
    };
    overlay_count = paths.len + 1;
    previous_buttons = 0;
    system_tag = params.system_tag;
    video.setDisplayEffect(display_effect);
    const saved_index = settings.readSectionString(
        params.io,
        allocator,
        device.data_path ++ "/settings.toml",
        params.system_tag,
        "overlay_index",
    );
    defer if (saved_index) |value| allocator.free(value);
    if (saved_index) |value| {
        const parsed = std.fmt.parseInt(usize, value, 10) catch 0;
        if (parsed > 0) overlay_index = parsed;
    }
    if (overlay_index > 0) loadOverlay(allocator, params);
}

/// Handles settings persistence and one-based overlays.
pub fn handle(params: anytype, allocator: std.mem.Allocator) void {
    const now = @as(i64, @intCast(monotonicNs()));
    video.renderOsdAnimState();
    if (osd.get().anim_state == .idle) {
        video.clearRawSnapshot();
        return;
    }
    if (osd.get().anim_state == .held_visible) {
        const pressed = input.button_state & ~previous_buttons;
        previous_buttons = input.button_state;
        osd.get().settings_hidden = previewHeld(params.button_layout, input.button_state);
        if (osd.get().settings_hidden) {
            video.compositeAndSubmitSettingsFrame();
            return;
        }
        const up_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_UP));
        const down_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN));
        const left_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT));
        const right_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT));
        const apply_bit = buttonBit(input_map.buttonForAction(params.button_layout, .confirm));
        const cancel_bit = buttonBit(input_map.buttonForAction(params.button_layout, .back));
        const direction: ?osd.SettingsInput = if (pressed & up_bit != 0)
            .up
        else if (pressed & down_bit != 0)
            .down
        else if (pressed & left_bit != 0)
            .left
        else if (pressed & right_bit != 0)
            .right
        else
            null;
        if (direction) |input_direction| {
            const before = osd.SettingsNavigationState{
                .focus = osd.get().settings_focus,
                .scale_mode = osd.get().settings_scale_mode,
                .overlay_index = @intCast(overlay_index),
                .overlay_count = @intCast(overlay_count),
                .effect = osd.get().settings_display_effect,
                .system_tag = system_tag,
                .filter = osd.get().settings_scaling_filter,
                .ds_layout = osd.get().settings_ds_layout,
            };
            const after = osd.applySettingsInput(before, input_direction);
            _ = osd.setSettingsFocus(after.focus);
            if (after.scale_mode != before.scale_mode) {
                applyScaleMode(params, allocator, after.scale_mode);
            } else if (after.filter != before.filter) {
                scaling_filter = after.filter;
                osd.get().settings_scaling_filter = scaling_filter;
                video.setScalingFilter(scaling_filter);
                osd.get().settings_card_tile_ready = false;
            } else if (after.overlay_index != before.overlay_index) {
                overlay_index = @intCast(after.overlay_index);
                loadOverlay(allocator, params);
                osd.get().settings_card_tile_ready = false;
            } else if (after.ds_layout != before.ds_layout) {
                ds_layout = after.ds_layout;
                osd.get().settings_ds_layout = ds_layout;
                video.setDsLayout(ds_layout);
                osd.get().settings_card_tile_ready = false;
            } else if (after.effect != before.effect) {
                display_effect = after.effect;
                osd.get().settings_display_effect = display_effect;
                video.setDisplayEffect(display_effect);
                osd.get().settings_card_tile_ready = false;
            }
        }
        if (pressed & apply_bit != 0) {
            if (std.mem.eql(u8, system_tag, "DS")) settings.writeSectionSetting(params.io, allocator, system_tag, "ds_layout", ds_layout.toString(), log.info);
            settings.writeSectionSetting(params.io, allocator, system_tag, "scale_mode", osd.scaleModeToString(scale_mode), log.info);
            settings.writeSectionSetting(params.io, allocator, system_tag, "scaling_filter", scaling_filter.toString(), log.info);
            var index_buf: [4]u8 = undefined;
            const index_text = std.fmt.bufPrint(&index_buf, "{}", .{overlay_index}) catch "0";
            settings.writeSectionSetting(params.io, allocator, system_tag, "overlay_index", index_text, log.info);
            settings.writeSectionSetting(params.io, allocator, system_tag, "display_effect", display_effect_mod.toString(display_effect), log.info);
            osd.startDismissal(now);
        }
        if (pressed & cancel_bit != 0) {
            restoreDsLayout(params, allocator);
            const saved_scale = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", system_tag, "scale_mode");
            defer if (saved_scale) |value| allocator.free(value);
            scale_mode = if (saved_scale) |value| osd.scaleModeFromString(value) else params.scale_mode;
            const saved_index = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", system_tag, "overlay_index");
            defer if (saved_index) |value| allocator.free(value);
            overlay_index = if (saved_index) |value| std.fmt.parseInt(usize, value, 10) catch 0 else 0;
            const saved_effect = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", system_tag, "display_effect");
            defer if (saved_effect) |value| allocator.free(value);
            display_effect = display_effect_mod.forSystem(if (saved_effect) |value| display_effect_mod.fromString(value) else .off, params.system_tag);
            const saved_filter = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", system_tag, "scaling_filter");
            defer if (saved_filter) |value| allocator.free(value);
            scaling_filter = if (saved_filter) |value| osd.ScalingFilter.fromString(value) else .nearest;
            osd.get().settings_scaling_filter = scaling_filter;
            video.setScalingFilter(scaling_filter);
            applyScaleMode(params, allocator, scale_mode);
            osd.get().settings_display_effect = display_effect;
            video.setDisplayEffect(display_effect);
            osd.startDismissal(now);
        }
    }
    video.compositeAndSubmitSettingsFrame();
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides preview input reduction for regression tests.
    pub const previewHeld = ModuleTestOwner.previewHeld;
    /// Borrows original mutable storage for regression tests.
    pub const theme_accent = &ModuleTestOwner.theme_accent;
    /// Borrows original mutable storage for regression tests.
    pub const theme_background = &ModuleTestOwner.theme_background;
    /// Borrows original mutable storage for regression tests.
    pub const theme_foreground = &ModuleTestOwner.theme_foreground;
} else struct {};
