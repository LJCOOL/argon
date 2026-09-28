//! Renders button-layout choices into the launcher frame.

const std = @import("std");
const z2d = @import("z2d");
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

test "button-layout selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

test "Brick button-layout row follows 66 pixel pitch and list transition" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 1024, 768);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(1024.0, 768.0);
    zctx.rotate(std.math.pi);
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 8,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .button_layout = .{ .selected = 1, .scroll = 0 } },
    });
    defer ctx.deinit();
    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(1024, 768, null, 3);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 1024;
    frame_mod.frame.transition = .{};
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    try render(&ctx, &ctx.screen.button_layout);
    const accent = ui.argbFromU32(ctx.theme.accent);
    try std.testing.expect(std.meta.eql(accent, buttonPixel(&surface, 900, 170)));
    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.background), buttonPixel(&surface, 900, 100)));
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    frame_mod.frame.transition = .{ .list_x = -100.0 };
    try render(&ctx, &ctx.screen.button_layout);
    try std.testing.expect(std.meta.eql(accent, buttonPixel(&surface, 800, 170)));
    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.background), buttonPixel(&surface, 950, 170)));
}

fn buttonPixel(surface: *const z2d.Surface, x: usize, y: usize) z2d.pixel.ARGB {
    const position = atlas.sourcePixelPosition(.software, 1024, 768, @intCast(x), @intCast(y));
    return surface.image_surface_argb.buf[@as(usize, @intCast(position.y)) * 1024 + @as(usize, @intCast(position.x))];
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
