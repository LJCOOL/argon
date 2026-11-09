//! Shared selection bar, row iteration and label drawing for launcher list screens.

const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const frame_mod = @import("render_frame");
const ui = @import("ui");
const widgets = @import("widgets");
const z2d = @import("z2d");

const Ctx = ctx_mod.Ctx;

/// Returns the colour of the selection bar behind the selected row.
pub fn selectionFill(theme: anytype) u32 {
    return theme.accent;
}

/// Returns the text colour for a row, readable on the accent bar when selected.
pub fn rowColour(theme: anytype, selected: bool) u32 {
    return if (selected) ui.accentTextColour(theme.accent, theme.background, theme.foreground) else theme.foreground;
}

/// Draws the selection bar for a list of `len` rows; draws nothing when `selected` is out of range.
pub fn drawSelectionBar(ctx: *Ctx, selected: usize, scroll: usize, len: usize) !void {
    if (selected >= len) return;
    const f = &frame_mod.frame;
    const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(selected);
    const bar_y = f.metrics.selectionBarYAt(selection_position, scroll);
    const bar_w: f64 = f.metrics.clip_right - f.metrics.clip_left - 2.0 * f.metrics.bar_margin_x - scrollGutter(ctx, len);
    const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
    try widgets.drawSelectedRow(f.zctx, f.metrics.clip_left + f.metrics.bar_margin_x + f.transition.list_x, bar_y, bar_w, bar_h, f.metrics.bar_radius, selectionFill(ctx.theme));
}

/// Returns how many rows fit on screen at once.
pub fn visibleCapacity(ctx: *const Ctx) usize {
    return @min(ctx.max_visible, frame_mod.frame.metrics.list_capacity);
}

/// Returns the width rows give up at the right edge so the scroll bar stays clear; zero when the list fits.
pub fn scrollGutter(ctx: *const Ctx, len: usize) f64 {
    if (len <= visibleCapacity(ctx)) return 0;
    return @floatFromInt(frame_mod.frame.layout.px(8));
}

/// Draws the scroll bar against `right_x` for a list of `len` rows; draws nothing when every row fits.
pub fn drawScrollIndicator(ctx: *const Ctx, zctx: *z2d.Context, scroll: usize, len: usize, right_x: f64) !void {
    const f = &frame_mod.frame;
    const visible = visibleCapacity(ctx);
    // Only the ROM list lerps its scroll offset; other screens' current_scroll is stale.
    const position: f32 = if (ctx.animating and ctx.screen == .rom_browse) ctx.current_scroll else @floatFromInt(scroll);
    const width: f64 = @floatFromInt(f.layout.px(4));
    // The list slides out to the left; the bar mirrors it and leaves through the right edge.
    const x = right_x - width - @as(f64, @floatFromInt(f.layout.px(2))) - f.transition.list_x;
    // Rows start right under the header; inset the track so the bar clears it.
    const inset = f.layout.px(6);
    const track_y: f64 = @floatFromInt(f.metrics.list_top + inset);
    const track_h: f64 = @floatFromInt(visible * f.metrics.row_pitch - inset);
    const track = (ctx.theme.foreground & 0x00ffffff) | (@as(u32, widgets.dim_slot_alpha) << 24);
    try widgets.drawScrollBar(zctx, x, track_y, width, track_h, position, len, visible, @floatFromInt(f.layout.px(16)), track, ctx.theme.accent);
}

/// Draws the scroll bar on the frame's main target at the screen's right edge.
pub fn drawListScrollIndicator(ctx: *const Ctx, scroll: usize, len: usize) !void {
    const f = &frame_mod.frame;
    try drawScrollIndicator(ctx, f.zctx, scroll, len, f.metrics.clip_right);
}

/// One visible list row.
pub const Row = struct {
    /// Index into the full list.
    idx: usize,
    /// Top edge of the row in frame pixels.
    y: u32,
    /// True when this row is the selected one.
    selected: bool,
    /// Text colour for this row.
    fg: u32,
    /// Space reserved at the right edge for the scroll bar.
    gutter: f64 = 0,
};

/// Walks the rows visible from `scroll`, bounded by the screen capacity and `len`.
pub const RowIterator = struct {
    ctx: *Ctx,
    scroll: usize,
    selected: usize,
    len: usize,
    visible: usize = 0,

    /// Returns the next visible row, or null when the window or list is exhausted.
    pub fn next(self: *RowIterator) ?Row {
        const f = &frame_mod.frame;
        if (self.visible >= @min(self.ctx.max_visible, f.metrics.list_capacity)) return null;
        if (self.scroll + self.visible >= self.len) return null;
        const idx = self.scroll + self.visible;
        const selected = idx == self.selected;
        const row: Row = .{
            .idx = idx,
            .y = f.metrics.rowTop(self.visible),
            .selected = selected,
            .fg = rowColour(self.ctx.theme, selected),
            .gutter = scrollGutter(self.ctx, self.len),
        };
        self.visible += 1;
        return row;
    }
};

/// Starts iteration over the visible rows of a list with `len` entries.
pub fn visibleRows(ctx: *Ctx, scroll: usize, selected: usize, len: usize) RowIterator {
    return .{ .ctx = ctx, .scroll = scroll, .selected = selected, .len = len };
}

/// Draws a row's label in the body font, clipped to the list viewport.
pub fn drawRowLabel(ctx: *Ctx, row: Row, text: []const u8) void {
    _ = ctx;
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;
    const text_atlas = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
    atlas.drawTextClipped(text_atlas, f.pixels, f.screen_width, text, @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius + list_x), @floatCast(@as(f64, @floatFromInt(row.y)) + f.metrics.font_ascent_offset), row.fg, @floatCast(f.metrics.clip_left + list_x), @floatCast(f.metrics.clip_right - row.gutter + list_x));
}
