//! Renders button-layout choices into the launcher frame.

const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;
const ButtonLayoutState = @FieldType(screen_mod.Screen, "button_layout");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

/// Renders button-layout options with the shared settings row geometry.
pub fn render(ctx: *Ctx, payload: *ButtonLayoutState) !void {
    const f = &frame_mod.frame;
    const list_x = f.transition.list_x;

    if (payload.selected < screen_mod.button_layout_options.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(payload.selected);
        const bar_y = f.metrics.selectionBarYAt(selection_position, payload.scroll);
        const bar_w: f64 = f.metrics.clip_right - f.metrics.clip_left - 2.0 * f.metrics.bar_margin_x;
        const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
        try widgets.drawSelectedRow(f.zctx, f.metrics.clip_left + f.metrics.bar_margin_x + list_x, bar_y, bar_w, bar_h, f.metrics.bar_radius, selectedRowFill(ctx.theme));
    }

    var visible: usize = 0;
    while (visible < @min(ctx.max_visible, f.metrics.list_capacity) and payload.scroll + visible < screen_mod.button_layout_options.len) : (visible += 1) {
        const idx = payload.scroll + visible;
        const y: u32 = @intCast(f.metrics.rowTop(visible));
        const selected = idx == payload.selected;
        const fg = if (selected) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        const text_atlas = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
        atlas.drawTextClipped(text_atlas, f.pixels, f.screen_width, screen_mod.button_layout_options[idx], @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius + list_x), @floatCast(@as(f64, @floatFromInt(y)) + f.metrics.font_ascent_offset), fg, @floatCast(f.metrics.clip_left + list_x), @floatCast(f.metrics.clip_right + list_x));
    }
}

/// Renders the button-layout breadcrumb.
pub fn renderButtonLayoutBreadcrumb(ctx: *Ctx, payload: *ButtonLayoutState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font));
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "BUTTON LAYOUT", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y + f.layout.px(2))) + f.transition.header_y), ctx.theme.foreground);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Ctx = ModuleTestOwner.Ctx;
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const frame_mod = ModuleTestOwner.frame_mod;
    /// Provides the original declaration for regression tests.
    pub const selectedRowFill = ModuleTestOwner.selectedRowFill;
    /// Provides the original declaration for regression tests.
    pub const selectedRowTextColour = ModuleTestOwner.selectedRowTextColour;
    /// Provides the original declaration for regression tests.
    pub const ui = ModuleTestOwner.ui;
} else struct {};
