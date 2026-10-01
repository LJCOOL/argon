//! Renders theme-browser state into launcher frame.

const device = @import("device");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const ThemeBrowserState = @FieldType(screen_mod.Screen, "theme_browser");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

/// Consumes theme-browser payload, draws themes through caller-owned launcher frame, and shows load-result fallback text when none exist.
pub fn render(ctx: *Ctx, payload: *ThemeBrowserState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    if (payload.selected < payload.themes.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = f.metrics.selectionBarYAt(selection_position, payload.scroll);
        const bar_w: f64 = f.metrics.clip_right - f.metrics.clip_left - 2.0 * f.metrics.bar_margin_x;
        const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
        try widgets.drawSelectedRow(f.zctx, f.metrics.clip_left + f.metrics.bar_margin_x + list_x, bar_y, bar_w, bar_h, f.metrics.bar_radius, selectedRowFill(ctx.theme));
    }

    var tb_visible: usize = 0;
    while (tb_visible < @min(ctx.max_visible, f.metrics.list_capacity) and payload.scroll + tb_visible < payload.themes.len) : (tb_visible += 1) {
        const idx = payload.scroll + tb_visible;
        const tb_theme_entry = payload.themes[idx];
        const tb_y: u32 = @intCast(f.metrics.rowTop(tb_visible));
        const tb_is_sel = idx == payload.selected;

        const tb_fg = if (tb_is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        const tb_atl = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
        atlas.drawTextClipped(tb_atl, f.pixels, f.screen_width, tb_theme_entry.name, @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius + list_x), @floatCast(@as(f64, @floatFromInt(tb_y)) + f.metrics.font_ascent_offset), tb_fg, @floatCast(f.metrics.clip_left + list_x), @floatCast(f.metrics.clip_right + list_x));
    }

    if (payload.themes.len == 0) {
        const tb_msg: []const u8 = switch (payload.load_result) {
            .missing => "Missing themes.toml",
            .empty => "No theme presets found",
            .loaded => unreachable,
        };
        const tb_msg_atl = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
        const tb_msg_width = atlas.measureText(tb_msg_atl, tb_msg);
        const tb_center_x = (f.metrics.clip_left + f.metrics.clip_right - tb_msg_width) / 2.0;
        atlas.drawText(tb_msg_atl, f.pixels, f.screen_width, tb_msg, @floatCast(tb_center_x + list_x), @floatCast(@as(f64, @floatFromInt(f.metrics.list_top)) + f.metrics.font_ascent_offset), ctx.theme.foreground);
    }
}

/// Renders theme-browser breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderThemeBrowserBreadcrumb(ctx: *Ctx, payload: *ThemeBrowserState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font));
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "THEME BROWSER", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y + f.layout.px(2))) + f.transition.header_y), ctx.theme.foreground);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const selectedRowFill = ModuleTestOwner.selectedRowFill;
    /// Provides the original declaration for regression tests.
    pub const selectedRowTextColour = ModuleTestOwner.selectedRowTextColour;
} else struct {};
