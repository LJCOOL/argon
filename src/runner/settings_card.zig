//! Manages runner scale and overlay settings.
const std = @import("std");
const linux = std.os.linux;

const libretro = @import("libretro.zig");
const video = @import("video.zig");
const osd = @import("osd");
const input = @import("input.zig");
const device = @import("device");
const settings = @import("settings");
const log = @import("log.zig");

var scale_mode: osd.ScaleMode = .fit;
var overlay_index: u32 = 0;
var overlay_count: u32 = 0;
var previous_buttons: u32 = 0;
var system_tag: []const u8 = undefined;
var theme_background: u32 = 0xff12101a;
var theme_foreground: u32 = 0xff9d7fe8;
var theme_accent: u32 = 0xff9d7fe8;

fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

/// Applies theme colors to settings card.
pub fn setTheme(background: u32, foreground: u32, accent: u32) void {
    theme_background = background;
    theme_foreground = foreground;
    theme_accent = accent;
    video.setOsdThemeColours(theme_background, theme_foreground, theme_accent);
}

test "settings card stores all theme colours" {
    const old_background = theme_background;
    const old_foreground = theme_foreground;
    const old_accent = theme_accent;
    defer setTheme(old_background, old_foreground, old_accent);

    setTheme(0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expectEqual(@as(u32, 0xff101010), theme_background);
    try std.testing.expectEqual(@as(u32, 0xfff0f0f0), theme_foreground);
    try std.testing.expectEqual(@as(u32, 0xffe94560), theme_accent);
}

fn loadOverlay(allocator: std.mem.Allocator, params: anytype) void {
    const paths: []const []const u8 = switch (osd.settings_scale_mode) {
        .integer => params.overlay_integer_paths,
        .fit => params.overlay_fit_paths,
        .stretch => &.{},
    };
    overlay_count = paths.len + 1;
    if (overlay_index == 0) {
        video.reloadOverlay(allocator, "");
        osd.settings_overlay_label = "none";
        return;
    }
    const path_index = overlay_index - 1;
    if (path_index >= paths.len) {
        video.reloadOverlay(allocator, "");
        osd.settings_overlay_label = "none";
        return;
    }
    var path_buf: [512]u8 = undefined;
    const path = std.fmt.bufPrintZ(&path_buf, "{s}/{s}.system/{s}", .{
        device.systems_path,
        system_tag,
        paths[path_index],
    }) catch {
        video.reloadOverlay(allocator, "");
        osd.settings_overlay_label = "none";
        return;
    };
    video.reloadOverlay(allocator, path);
    const stem = std.fs.path.stem(paths[path_index]);
    if (stem.len <= osd.settings_overlay_label_buf.len) {
        @memcpy(osd.settings_overlay_label_buf[0..stem.len], stem);
        osd.settings_overlay_label = osd.settings_overlay_label_buf[0..stem.len];
    } else {
        osd.settings_overlay_label = "overlay";
    }
}

/// Loads settings and initializes display state.
pub fn initialize(params: anytype, allocator: std.mem.Allocator) void {
    const saved_scale = settings.readSectionString(
        params.io,
        allocator,
        device.data_path ++ "/settings.toml",
        params.system_tag,
        "scale_mode",
    );
    defer if (saved_scale) |value| allocator.free(value);
    scale_mode = if (saved_scale) |value| osd.scaleModeFromString(value) else params.scale_mode;
    overlay_index = 0;
    osd.settings_scale_mode = scale_mode;
    osd.settings_overlay_label = "none";
    const paths: []const []const u8 = switch (scale_mode) {
        .integer => params.overlay_integer_paths,
        .fit, .stretch => params.overlay_fit_paths,
    };
    overlay_count = paths.len + 1;
    previous_buttons = 0;
    system_tag = params.system_tag;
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
    if (osd.anim_state == .idle) return;
    if (osd.anim_state == .held_visible) {
        const pressed = input.button_state & ~previous_buttons;
        previous_buttons = input.button_state;
        const up_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_UP));
        const down_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_DOWN));
        const left_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_LEFT));
        const right_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_RIGHT));
        const a_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_A));
        const b_bit: u32 = @as(u32, 1) << @as(u5, @intCast(libretro.RETRO_DEVICE_ID_JOYPAD_B));
        const candidate: ?osd.ScaleMode = if (pressed & up_bit != 0)
            osd.scaleModeNext(osd.settings_scale_mode)
        else if (pressed & down_bit != 0)
            osd.scaleModePrev(osd.settings_scale_mode)
        else
            null;
        if (candidate) |new_mode| {
            osd.settings_scale_mode = new_mode;
            scale_mode = new_mode;
            const paths = if (new_mode == .integer) params.overlay_integer_paths else params.overlay_fit_paths;
            overlay_index = osd.clampOverlayIndexForMode(new_mode, overlay_index, paths.len);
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
            osd.settings_card_tile_ready = false;
        }
        if (osd.settings_scale_mode != .stretch and pressed & left_bit != 0) {
            overlay_index = if (overlay_index == 0) overlay_count - 1 else overlay_index - 1;
            loadOverlay(allocator, params);
            osd.settings_card_tile_ready = false;
        }
        if (osd.settings_scale_mode != .stretch and pressed & right_bit != 0) {
            overlay_index = (overlay_index + 1) % overlay_count;
            loadOverlay(allocator, params);
            osd.settings_card_tile_ready = false;
        }
        if (pressed & a_bit != 0) {
            settings.writeSectionSetting(params.io, allocator, system_tag, "scale_mode", osd.scaleModeToString(scale_mode), log.info);
            var index_buf: [4]u8 = undefined;
            const index_text = std.fmt.bufPrint(&index_buf, "{}", .{overlay_index}) catch "0";
            settings.writeSectionSetting(params.io, allocator, system_tag, "overlay_index", index_text, log.info);
            osd.startDismissal(now);
        }
        if (pressed & b_bit != 0) {
            const saved_scale = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", system_tag, "scale_mode");
            defer if (saved_scale) |value| allocator.free(value);
            scale_mode = if (saved_scale) |value| osd.scaleModeFromString(value) else params.scale_mode;
            const saved_index = settings.readSectionString(params.io, allocator, device.data_path ++ "/settings.toml", system_tag, "overlay_index");
            defer if (saved_index) |value| allocator.free(value);
            overlay_index = if (saved_index) |value| std.fmt.parseInt(usize, value, 10) catch 0 else 0;
            osd.settings_scale_mode = scale_mode;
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
            osd.settings_card_tile_ready = false;
            osd.startDismissal(now);
        }
    }
    video.compositeAndSubmitSettingsFrame();
}
