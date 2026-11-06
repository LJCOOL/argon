//! Renders button-layout choices into the launcher frame.

const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const frame_mod = @import("render_frame");
const ui = @import("ui");
const list_rows = @import("list_rows");

const Ctx = ctx_mod.Ctx;
const ButtonLayoutState = @FieldType(screen_mod.Screen, "button_layout");

/// Renders button-layout options with the shared settings row geometry.
pub fn render(ctx: *Ctx, payload: *ButtonLayoutState) !void {
    const options = screen_mod.button_layout_options;
    try list_rows.drawSelectionBar(ctx, payload.selected, payload.scroll, options.len);

    var rows = list_rows.visibleRows(ctx, payload.scroll, payload.selected, options.len);
    while (rows.next()) |row| list_rows.drawRowLabel(ctx, row, options[row.idx]);
    try list_rows.drawListScrollIndicator(ctx, payload.scroll, options.len);
}

/// Renders the button-layout breadcrumb.
pub fn renderButtonLayoutBreadcrumb(ctx: *Ctx, payload: *ButtonLayoutState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font));
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "BUTTON LAYOUT", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y)) + f.transition.header_y), ctx.theme.foreground);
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
    pub const ui = ModuleTestOwner.ui;
} else struct {};
