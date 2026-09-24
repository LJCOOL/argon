//! Renders console-list state into launcher frame.

const std = @import("std");
const device = @import("device");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const marquee = @import("marquee");
const footer = @import("footer");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const ConsoleListState = @FieldType(screen_mod.Screen, "console_list");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

test "console selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

/// Consumes console-list payload, bounds visible rows, and writes through the caller-owned launcher frame.
pub fn render(ctx: *Ctx, payload: *ConsoleListState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    if (payload.selected < payload.consoles.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = frame_mod.selectionBarYAt(selection_position, payload.scroll, f.line_height);
        const bar_w: f64 = @as(f64, @floatFromInt(f.screen_width)) - 2.0 * frame_mod.BAR_MARGIN_X;
        const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
        try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X + list_x, bar_y, bar_w, bar_h, frame_mod.BAR_RADIUS, selectedRowFill(ctx.theme));
    }

    var visible: usize = 0;
    while (visible < ctx.max_visible and payload.scroll + visible < payload.consoles.len) : (visible += 1) {
        const idx = payload.scroll + visible;
        const entry = payload.consoles[idx];
        const y: u32 = @intCast(55 + visible * f.line_height);
        const is_sel = idx == payload.selected;

        const atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);
        const marquee_offset: f64 = if (is_sel) blk: {
            const tw = atlas.measureText(atl, entry.display_name);
            const vp_w = @as(f64, @floatFromInt(f.screen_width)) - 2.0 * (frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS);
            break :blk marquee.computeMarqueeOffset(tw, vp_w, ctx.marquee_start_ns, screen_mod.getMonotonicNs());
        } else 0.0;

        const fg = if (is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        atlas.drawTextClipped(atl, f.pixels, f.screen_width, entry.display_name, @floatCast(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS - marquee_offset + list_x), @floatCast(@as(f64, @floatFromInt(y)) + frame_mod.FONT_ASCENT_OFFSET), fg, @floatCast(list_x), @floatCast(@as(f64, @floatFromInt(f.screen_width)) + list_x));
    }
}

/// Renders console-list breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderConsoleListBreadcrumb(ctx: *Ctx, payload: *ConsoleListState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    var bread_buf: [64]u8 = undefined;
    const bread_text = std.fmt.bufPrint(&bread_buf, "{s} - LIBRARY", .{device.config.device_display_name}) catch "MINI FLIP - LIBRARY";
    atlas.drawText(atlas.getAtlas(.bold, 36.0), f.pixels, f.screen_width, bread_text, @floatCast(footer.MARGIN_R), @floatCast(4.0 + f.transition.header_y), ctx.theme.foreground);
}
