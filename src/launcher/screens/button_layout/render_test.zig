//! Exercises render behavior and regression cases.

const subject = @import("render.zig");
const Ctx = subject.TestAccess.Ctx;
const atlas = subject.TestAccess.atlas;
const frame_mod = subject.TestAccess.frame_mod;
const render = subject.render;
const selectedRowFill = subject.TestAccess.selectedRowFill;
const selectedRowTextColour = subject.TestAccess.selectedRowTextColour;
const ui = subject.TestAccess.ui;

const std = @import("std");

const z2d = @import("z2d");

test "button-layout selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

test "1024x768 layout button-layout row follows 66 pixel pitch and list transition" {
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
