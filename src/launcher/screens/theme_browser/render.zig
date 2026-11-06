//! Renders theme-browser state into launcher frame.

const device = @import("device");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const frame_mod = @import("render_frame");
const list_rows = @import("list_rows");

const Ctx = ctx_mod.Ctx;

const ThemeBrowserState = @FieldType(screen_mod.Screen, "theme_browser");

/// Consumes theme-browser payload, draws themes through caller-owned launcher frame, and shows load-result fallback text when none exist.
pub fn render(ctx: *Ctx, payload: *ThemeBrowserState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    try list_rows.drawSelectionBar(ctx, payload.selected, payload.scroll, payload.themes.len);

    var rows = list_rows.visibleRows(ctx, payload.scroll, payload.selected, payload.themes.len);
    while (rows.next()) |row| list_rows.drawRowLabel(ctx, row, payload.themes[row.idx].name);
    try list_rows.drawListScrollIndicator(ctx, payload.scroll, payload.themes.len);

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
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "THEME", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y)) + f.transition.header_y), ctx.theme.foreground);
}
