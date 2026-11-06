//! Renders animation choices into the launcher frame.

const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const frame_mod = @import("render_frame");
const list_rows = @import("list_rows");

const Ctx = ctx_mod.Ctx;
const AnimationsState = @FieldType(screen_mod.Screen, "animations");

/// Renders animation options with the shared settings row geometry.
pub fn render(ctx: *Ctx, payload: *AnimationsState) !void {
    const options = screen_mod.animation_options;
    try list_rows.drawSelectionBar(ctx, payload.selected, payload.scroll, options.len);

    var rows = list_rows.visibleRows(ctx, payload.scroll, payload.selected, options.len);
    while (rows.next()) |row| list_rows.drawRowLabel(ctx, row, options[row.idx]);
    try list_rows.drawListScrollIndicator(ctx, payload.scroll, options.len);
}

/// Renders the animation breadcrumb.
pub fn renderAnimationsBreadcrumb(ctx: *Ctx, payload: *AnimationsState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font));
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "ANIMATIONS", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y)) + f.transition.header_y), ctx.theme.foreground);
}
