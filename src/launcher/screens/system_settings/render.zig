//! Renders system-settings state into launcher frame.

const std = @import("std");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const SystemSettingsState = @FieldType(screen_mod.Screen, "system_settings");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

/// Consumes system-settings payload, bounds visible entries, and writes setting labels through caller-owned launcher frame.
pub fn render(ctx: *Ctx, payload: *SystemSettingsState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    if (payload.selected < screen_mod.system_settings_entries.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = f.metrics.selectionBarYAt(selection_position, payload.scroll);
        const bar_w: f64 = f.metrics.clip_right - f.metrics.clip_left - 2.0 * f.metrics.bar_margin_x;
        const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
        try widgets.drawSelectedRow(f.zctx, f.metrics.clip_left + f.metrics.bar_margin_x + list_x, bar_y, bar_w, bar_h, f.metrics.bar_radius, selectedRowFill(ctx.theme));
    }

    var ss_visible: usize = 0;
    while (ss_visible < @min(ctx.max_visible, f.metrics.list_capacity) and payload.scroll + ss_visible < screen_mod.system_settings_entries.len) : (ss_visible += 1) {
        const idx = payload.scroll + ss_visible;
        const ss_entry = screen_mod.system_settings_entries[idx];
        const ss_y: u32 = @intCast(f.metrics.rowTop(ss_visible));
        const ss_is_sel = idx == payload.selected;

        const ss_fg = if (ss_is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        const ss_atl = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
        var ss_label_buf: [128]u8 = undefined;
        const ss_label = if (std.mem.eql(u8, ss_entry.name, "UI Scale"))
            std.fmt.bufPrint(&ss_label_buf, "UI Scale: {d}x", .{ctx.ui_scale}) catch ss_entry.name
        else
            ss_entry.name;
        atlas.drawTextClipped(ss_atl, f.pixels, f.screen_width, ss_label, @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius + list_x), @floatCast(@as(f64, @floatFromInt(ss_y)) + f.metrics.font_ascent_offset), ss_fg, @floatCast(f.metrics.clip_left + list_x), @floatCast(f.metrics.clip_right + list_x));
    }
}

/// Renders system-settings breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderSystemSettingsBreadcrumb(ctx: *Ctx, payload: *SystemSettingsState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font));
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "SYSTEM SETTINGS", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y + f.layout.px(2))) + f.transition.header_y), ctx.theme.foreground);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const selectedRowFill = ModuleTestOwner.selectedRowFill;
    /// Provides the original declaration for regression tests.
    pub const selectedRowTextColour = ModuleTestOwner.selectedRowTextColour;
} else struct {};
