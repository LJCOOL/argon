//! Renders button-layout choices into the launcher frame.

const std = @import("std");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const footer = @import("footer");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;
const ButtonLayoutState = @FieldType(screen_mod.Screen, "button_layout");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

test "button-layout selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

/// Renders button-layout options with the shared settings row geometry.
pub fn render(ctx: *Ctx, payload: *ButtonLayoutState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    if (payload.selected < screen_mod.button_layout_options.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = frame_mod.selectionBarYAt(selection_position, payload.scroll, f.line_height);
        const bar_w: f64 = @as(f64, @floatFromInt(f.screen_width)) - 2.0 * frame_mod.BAR_MARGIN_X;
        const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
        try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X + list_x, bar_y, bar_w, bar_h, frame_mod.BAR_RADIUS, selectedRowFill(ctx.theme));
    }

    var visible: usize = 0;
    while (visible < ctx.max_visible and payload.scroll + visible < screen_mod.button_layout_options.len) : (visible += 1) {
        const idx = payload.scroll + visible;
        const y: u32 = @intCast(55 + visible * f.line_height);
        const selected = idx == payload.selected;
        const fg = if (selected) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        const text_atlas = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);
        atlas.drawTextClipped(text_atlas, f.pixels, f.screen_width, screen_mod.button_layout_options[idx], @floatCast(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS + list_x), @floatCast(@as(f64, @floatFromInt(y)) + frame_mod.FONT_ASCENT_OFFSET), fg, @floatCast(list_x), @floatCast(@as(f64, @floatFromInt(f.screen_width)) + list_x));
    }
}

/// Renders the button-layout breadcrumb.
pub fn renderButtonLayoutBreadcrumb(ctx: *Ctx, payload: *ButtonLayoutState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, 36.0);
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "BUTTON LAYOUT", @floatCast(footer.MARGIN_R), @floatCast(4.0 + f.transition.header_y), ctx.theme.foreground);
}
