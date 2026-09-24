//! Renders system-settings state into launcher frame.

const std = @import("std");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const footer = @import("footer");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const SystemSettingsState = @FieldType(screen_mod.Screen, "system_settings");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

test "system-settings selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

/// Consumes system-settings payload, bounds visible entries, and writes setting labels through caller-owned launcher frame.
pub fn render(ctx: *Ctx, payload: *SystemSettingsState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    if (payload.selected < screen_mod.system_settings_entries.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = frame_mod.selectionBarYAt(selection_position, payload.scroll, f.line_height);
        const bar_w: f64 = @as(f64, @floatFromInt(f.screen_width)) - 2.0 * frame_mod.BAR_MARGIN_X;
        const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
        try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X + list_x, bar_y, bar_w, bar_h, frame_mod.BAR_RADIUS, selectedRowFill(ctx.theme));
    }

    var ss_visible: usize = 0;
    while (ss_visible < ctx.max_visible and payload.scroll + ss_visible < screen_mod.system_settings_entries.len) : (ss_visible += 1) {
        const idx = payload.scroll + ss_visible;
        const ss_entry = screen_mod.system_settings_entries[idx];
        const ss_y: u32 = @intCast(55 + ss_visible * f.line_height);
        const ss_is_sel = idx == payload.selected;

        const ss_fg = if (ss_is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        const ss_atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);
        var ss_label_buf: [128]u8 = undefined;
        const ss_label = std.fmt.bufPrint(&ss_label_buf, "{s}", .{ss_entry.name}) catch ss_entry.name;
        atlas.drawTextClipped(ss_atl, f.pixels, f.screen_width, ss_label, @floatCast(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS + list_x), @floatCast(@as(f64, @floatFromInt(ss_y)) + frame_mod.FONT_ASCENT_OFFSET), ss_fg, @floatCast(list_x), @floatCast(@as(f64, @floatFromInt(f.screen_width)) + list_x));
    }
}

/// Renders system-settings breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderSystemSettingsBreadcrumb(ctx: *Ctx, payload: *SystemSettingsState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, 36.0);
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "SYSTEM SETTINGS", @floatCast(footer.MARGIN_R), @floatCast(4.0 + f.transition.header_y), ctx.theme.foreground);
}
