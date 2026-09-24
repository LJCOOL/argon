//! Renders theme-browser state into launcher frame.

const std = @import("std");
const device = @import("device");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const footer = @import("footer");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const ThemeBrowserState = @FieldType(screen_mod.Screen, "theme_browser");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

test "theme-browser selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

/// Consumes theme-browser payload, draws themes through caller-owned launcher frame, and shows load-result fallback text when none exist.
pub fn render(ctx: *Ctx, payload: *ThemeBrowserState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    if (payload.selected < payload.themes.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = frame_mod.selectionBarYAt(selection_position, payload.scroll, f.line_height);
        const bar_w: f64 = @as(f64, @floatFromInt(f.screen_width)) - 2.0 * frame_mod.BAR_MARGIN_X;
        const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
        try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X + list_x, bar_y, bar_w, bar_h, frame_mod.BAR_RADIUS, selectedRowFill(ctx.theme));
    }

    var tb_visible: usize = 0;
    while (tb_visible < ctx.max_visible and payload.scroll + tb_visible < payload.themes.len) : (tb_visible += 1) {
        const idx = payload.scroll + tb_visible;
        const tb_theme_entry = payload.themes[idx];
        const tb_y: u32 = @intCast(55 + tb_visible * f.line_height);
        const tb_is_sel = idx == payload.selected;

        const tb_fg = if (tb_is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        const tb_atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);
        atlas.drawTextClipped(tb_atl, f.pixels, f.screen_width, tb_theme_entry.name, @floatCast(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS + list_x), @floatCast(@as(f64, @floatFromInt(tb_y)) + frame_mod.FONT_ASCENT_OFFSET), tb_fg, @floatCast(list_x), @floatCast(@as(f64, @floatFromInt(f.screen_width)) + list_x));
    }

    if (payload.themes.len == 0) {
        const tb_msg: []const u8 = switch (payload.load_result) {
            .missing => "Missing themes.toml",
            .empty => "No theme presets found",
            .loaded => unreachable,
        };
        const tb_msg_atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);
        const tb_msg_width = atlas.measureText(tb_msg_atl, tb_msg);
        const tb_center_x = (@as(f64, @floatFromInt(f.screen_width)) - tb_msg_width) / 2.0;
        atlas.drawText(tb_msg_atl, f.pixels, f.screen_width, tb_msg, @floatCast(tb_center_x + list_x), @floatCast(@as(f64, @floatFromInt(55)) + frame_mod.FONT_ASCENT_OFFSET), ctx.theme.foreground);
    }
}

/// Renders theme-browser breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderThemeBrowserBreadcrumb(ctx: *Ctx, payload: *ThemeBrowserState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, 36.0);
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "THEME BROWSER", @floatCast(footer.MARGIN_R), @floatCast(4.0 + f.transition.header_y), ctx.theme.foreground);
}
