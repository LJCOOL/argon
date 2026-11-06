//! Manages runner scale, overlay, and display-effect settings.
const std = @import("std");

const libretro = @import("libretro");
const monotonicNs = @import("clock").monotonicNs;
const video = @import("../video/root.zig");
const osd = @import("osd");
const display_effect_mod = @import("display_effect");
const input = @import("runner_input");
const console_settings = @import("console_settings");
const settings = @import("settings");
const log = @import("runner_log");
const input_map = @import("input_map");

var scale_mode: osd.ScaleMode = .fit;
var scaling_filter: osd.ScalingFilter = .nearest;
var display_effect: osd.DisplayEffect = .off;
var ds_layout: osd.DsLayout = .pip;
var overlay: bool = false;
var previous_buttons: u32 = 0;
var system_tag: []const u8 = undefined;
var native_effect: display_effect_mod.DisplayEffect = .off;
var overscale_allowed: bool = false;
var integer_allowed: bool = true;
var session_console: ?console_settings.ConsoleOverrides = null;
var theme_background: u32 = 0xff12101a;
var theme_foreground: u32 = 0xffc5a8ff;
var theme_accent: u32 = 0xffe14b58;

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

fn modeOverlayPath(params: anytype) ?[:0]const u8 {
    return osd.overlayForMode(osd.get().settings_scale_mode, true, params.overlay_fit_path, params.overlay_integer_path);
}

fn activeOverlayPath(params: anytype) ?[:0]const u8 {
    return if (overlay) modeOverlayPath(params) else null;
}

fn loadOverlay(allocator: std.mem.Allocator, params: anytype) void {
    osd.setSettingsOverlay(overlay, modeOverlayPath(params) != null);
    video.reloadOverlay(allocator, activeOverlayPath(params) orelse "");
}

fn applyScaleMode(params: anytype, allocator: std.mem.Allocator, new_mode: osd.ScaleMode) void {
    osd.setSettingsScaleMode(new_mode);
    scale_mode = new_mode;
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
    osd.invalidateSettingsCard();
}

/// Applies a DS layout to card state and video.
pub fn applyDsLayout(layout: osd.DsLayout) void {
    ds_layout = layout;
    osd.setSettingsDsLayout(ds_layout);
    video.setDsLayout(ds_layout);
}

/// Initializes display state from launch params without reading settings.
pub fn initialize(params: anytype, allocator: std.mem.Allocator) void {
    const console = session_console orelse params.console;
    osd.setSettingsButtonLayout(params.button_layout);
    applyDsLayout(console.ds_layout);
    overscale_allowed = params.overscale_allowed;
    integer_allowed = params.integer_allowed;
    scale_mode = osd.resolveScaleMode(console.scale_mode, overscale_allowed, integer_allowed);
    display_effect = console.display_effect;
    scaling_filter = console.scaling_filter;
    osd.setSettingsScalingFilter(scaling_filter);
    video.setScalingFilter(scaling_filter);
    overlay = console.overlay;
    osd.setSettingsScaleMode(scale_mode);
    osd.setSettingsDisplayEffect(display_effect);
    osd.setSettingsSystemTag(params.system_tag);
    osd.setSettingsNativeEffect(params.native_display_effect);
    osd.beginSettingsCard();
    osd.setSettingsOverlay(overlay, modeOverlayPath(params) != null);
    previous_buttons = 0;
    system_tag = params.system_tag;
    native_effect = params.native_display_effect;
    video.setDisplayEffect(display_effect);
    if (activeOverlayPath(params) != null) loadOverlay(allocator, params);
}

/// Forgets settings applied during the previous game so the next card opens from launch params.
pub fn resetSession() void {
    session_console = null;
}

fn recordApplied() void {
    session_console = .{
        .scale_mode = scale_mode,
        .overlay = overlay,
        .scaling_filter = scaling_filter,
        .display_effect = display_effect,
        .ds_layout = ds_layout,
    };
}

fn navigationState(params: anytype) osd.SettingsNavigationState {
    return .{
        .focus = osd.get().settings_focus,
        .scale_mode = osd.get().settings_scale_mode,
        .overlay = overlay,
        .overlay_available = modeOverlayPath(params) != null,
        .effect = osd.get().settings_display_effect,
        .system_tag = system_tag,
        .native_effect = native_effect,
        .filter = osd.get().settings_scaling_filter,
        .ds_layout = osd.get().settings_ds_layout,
        .overscale_allowed = overscale_allowed,
        .integer_allowed = integer_allowed,
    };
}

fn applySaved(params: anytype, allocator: std.mem.Allocator, saved: console_settings.ConsoleOverrides) void {
    applyDsLayout(saved.ds_layout);
    scale_mode = osd.resolveScaleMode(saved.scale_mode, overscale_allowed, integer_allowed);
    overlay = saved.overlay;
    display_effect = saved.display_effect;
    scaling_filter = saved.scaling_filter;
    osd.setSettingsScalingFilter(scaling_filter);
    video.setScalingFilter(scaling_filter);
    applyScaleMode(params, allocator, scale_mode);
    osd.setSettingsDisplayEffect(display_effect);
    video.setDisplayEffect(display_effect);
}

/// Handles settings input, preview, and persistence.
pub fn handle(params: anytype, allocator: std.mem.Allocator, input_state: *const input.State) void {
    const now = @as(i64, @intCast(monotonicNs()));
    video.renderOsdAnimState();
    if (osd.get().anim_state == .idle) {
        video.clearRawSnapshot();
        return;
    }
    if (osd.get().anim_state == .held_visible) {
        const pressed = input_state.button_state & ~previous_buttons;
        previous_buttons = input_state.button_state;
        osd.setSettingsHidden(previewHeld(params.button_layout, input_state.button_state));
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
            const before = navigationState(params);
            const after = osd.applySettingsInput(before, input_direction);
            _ = osd.setSettingsFocus(after.focus);
            if (after.scale_mode != before.scale_mode) {
                applyScaleMode(params, allocator, after.scale_mode);
            } else if (after.filter != before.filter) {
                scaling_filter = after.filter;
                osd.setSettingsScalingFilter(scaling_filter);
                video.setScalingFilter(scaling_filter);
                osd.invalidateSettingsCard();
            } else if (after.overlay != before.overlay) {
                overlay = after.overlay;
                loadOverlay(allocator, params);
                osd.invalidateSettingsCard();
            } else if (after.ds_layout != before.ds_layout) {
                ds_layout = after.ds_layout;
                osd.setSettingsDsLayout(ds_layout);
                video.setDsLayout(ds_layout);
                osd.invalidateSettingsCard();
            } else if (after.effect != before.effect) {
                display_effect = after.effect;
                osd.setSettingsDisplayEffect(display_effect);
                video.setDisplayEffect(display_effect);
                osd.invalidateSettingsCard();
            }
        }
        if (pressed & apply_bit != 0) {
            if (std.mem.eql(u8, system_tag, "DS")) settings.writeSectionSetting(params.io, allocator, system_tag, "ds_layout", ds_layout.toString(), log.info);
            settings.writeSectionSetting(params.io, allocator, system_tag, "scale_mode", osd.scaleModeToString(scale_mode), log.info);
            settings.writeSectionSetting(params.io, allocator, system_tag, "scaling_filter", scaling_filter.toString(), log.info);
            settings.writeSectionSetting(params.io, allocator, system_tag, "overlay", if (overlay) "on" else "off", log.info);
            settings.writeSectionSetting(params.io, allocator, system_tag, "display_effect", display_effect_mod.toString(display_effect), log.info);
            recordApplied();
            osd.startDismissal(now);
        }
        if (pressed & cancel_bit != 0) {
            applySaved(params, allocator, console_settings.readConsoleOverrides(params.io, allocator, system_tag, params.console.scale_mode, native_effect));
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
    /// Provides the cancel-path restore for regression tests.
    pub const applySaved = ModuleTestOwner.applySaved;
    /// Provides the settings input snapshot for regression tests.
    pub const navigationState = ModuleTestOwner.navigationState;
    /// Provides the apply-path session update for regression tests.
    pub const recordApplied = ModuleTestOwner.recordApplied;
    /// Provides the overlay path the card would show for regression tests.
    pub const activeOverlayPath = ModuleTestOwner.activeOverlayPath;
    /// Provides scale-mode switching for regression tests.
    pub const applyScaleMode = ModuleTestOwner.applyScaleMode;
    /// Borrows original mutable storage for regression tests.
    pub const overlay = &ModuleTestOwner.overlay;
    /// Borrows original mutable storage for regression tests.
    pub const scale_mode = &ModuleTestOwner.scale_mode;
    /// Borrows original mutable storage for regression tests.
    pub const scaling_filter = &ModuleTestOwner.scaling_filter;
    /// Borrows original mutable storage for regression tests.
    pub const display_effect = &ModuleTestOwner.display_effect;
    /// Borrows original mutable storage for regression tests.
    pub const ds_layout = &ModuleTestOwner.ds_layout;
    /// Borrows original mutable storage for regression tests.
    pub const theme_accent = &ModuleTestOwner.theme_accent;
    /// Borrows original mutable storage for regression tests.
    pub const theme_background = &ModuleTestOwner.theme_background;
    /// Borrows original mutable storage for regression tests.
    pub const theme_foreground = &ModuleTestOwner.theme_foreground;
} else struct {};
