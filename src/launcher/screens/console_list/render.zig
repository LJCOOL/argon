//! Renders console-list state into launcher frame.

const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const marquee = @import("marquee");
const list_rows = @import("list_rows");

const Ctx = ctx_mod.Ctx;

const ConsoleListState = @FieldType(screen_mod.Screen, "console_list");

/// Consumes console-list payload, bounds visible rows, and writes through the caller-owned launcher frame.
pub fn render(ctx: *Ctx, payload: *ConsoleListState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;
    const list_zctx = if (f.art_plan != null) f.foreground_zctx orelse f.zctx else f.zctx;
    const list_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;

    if (payload.selected < payload.consoles.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = f.metrics.selectionBarYAt(selection_position, payload.scroll);
        const bar_w: f64 = f.metrics.clip_right - f.metrics.clip_left - 2.0 * f.metrics.bar_margin_x - list_rows.scrollGutter(ctx, payload.consoles.len);
        const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
        try widgets.drawSelectedRow(list_zctx, f.metrics.clip_left + f.metrics.bar_margin_x + list_x, bar_y, bar_w, bar_h, f.metrics.bar_radius, list_rows.selectionFill(ctx.theme));
    }

    var rows = list_rows.visibleRows(ctx, payload.scroll, payload.selected, payload.consoles.len);
    while (rows.next()) |row| {
        const entry = payload.consoles[row.idx];
        const y = row.y;
        const is_sel = row.selected;

        const atl = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
        const marquee_offset: f64 = if (is_sel) blk: {
            const tw = atlas.measureText(atl, entry.display_name);
            const vp_w = f.metrics.clip_right - f.metrics.clip_left - 2.0 * (f.metrics.bar_margin_x + f.metrics.bar_radius) - row.gutter;
            break :blk marquee.computeMarqueeOffsetScaled(tw, vp_w, ctx.marquee_start_ns, screen_mod.getMonotonicNs(), f.layout.scale);
        } else 0.0;

        const text_inset = if (is_sel) f.metrics.bar_margin_x + f.metrics.bar_radius else 0.0;
        atlas.drawTextClipped(atl, list_pixels, f.screen_width, entry.display_name, @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius - marquee_offset + list_x), @floatCast(@as(f64, @floatFromInt(y)) + f.metrics.font_ascent_offset), row.fg, @floatCast(f.metrics.clip_left + text_inset + list_x), @floatCast(f.metrics.clip_right - text_inset - row.gutter + list_x));
    }
    try list_rows.drawScrollIndicator(ctx, list_zctx, payload.scroll, payload.consoles.len, f.metrics.clip_right);
}

/// Renders console-list breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderConsoleListBreadcrumb(ctx: *Ctx, payload: *ConsoleListState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_text = "LIBRARY";
    const breadcrumb_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
    atlas.drawText(atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font)), breadcrumb_pixels, f.screen_width, bread_text, @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y)) + f.transition.header_y), ctx.theme.foreground);
}
