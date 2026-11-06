//! Renders font choices into the launcher frame.

const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const frame_mod = @import("render_frame");
const list_rows = @import("list_rows");

const Ctx = ctx_mod.Ctx;
const FontState = @FieldType(screen_mod.Screen, "font");

/// Renders font options with the shared settings row geometry.
pub fn render(ctx: *Ctx, payload: *FontState) !void {
    const options = screen_mod.font_options;
    try list_rows.drawSelectionBar(ctx, payload.selected, payload.scroll, options.len);

    var rows = list_rows.visibleRows(ctx, payload.scroll, payload.selected, options.len);
    while (rows.next()) |row| list_rows.drawRowLabel(ctx, row, options[row.idx]);
    try list_rows.drawListScrollIndicator(ctx, payload.scroll, options.len);
}

/// Renders the font breadcrumb.
pub fn renderFontBreadcrumb(ctx: *Ctx, payload: *FontState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font));
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "FONT", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y)) + f.transition.header_y), ctx.theme.foreground);
}
