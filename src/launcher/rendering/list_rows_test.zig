//! Exercises the shared list-row helpers.

const std = @import("std");
const z2d = @import("z2d");
const ui = @import("ui");
const subject = @import("list_rows.zig");
const ctx_mod = @import("input_dispatch");
const frame_mod = @import("render_frame");

const Ctx = ctx_mod.Ctx;

const width = 752;
const height = 560;

fn testCtx(allocator: std.mem.Allocator, max_visible: usize) Ctx {
    return Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = max_visible,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .button_layout = .{ .selected = 0, .scroll = 0 } },
    });
}

fn setupFrame(surface: *z2d.Surface, zctx: *z2d.Context) void {
    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(width, height, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = zctx;
    frame_mod.frame.sfc = surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = width;
}

test "rowColour selected uses accent text colour" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), subject.selectionFill(theme));
    try std.testing.expectEqual(ui.accentTextColour(theme.accent, theme.background, theme.foreground), subject.rowColour(theme, true));
    try std.testing.expectEqual(@as(u32, 0xffffffff), subject.rowColour(theme, true));
}

test "rowColour unselected uses foreground" {
    const theme = .{ .background = 0xff000000, .foreground = 0xff123456, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff123456), subject.rowColour(theme, false));
}

test "visibleRows bounds by list_capacity and len" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, width, height);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    setupFrame(&surface, &zctx);

    var ctx = testCtx(allocator, 8);
    defer ctx.deinit();
    var short = subject.visibleRows(&ctx, 0, 1, 3);
    var count: usize = 0;
    while (short.next()) |row| : (count += 1) {
        try std.testing.expectEqual(count, row.idx);
        try std.testing.expectEqual(frame_mod.frame.metrics.rowTop(count), row.y);
        try std.testing.expectEqual(count == 1, row.selected);
        try std.testing.expectEqual(subject.rowColour(ctx.theme, row.selected), row.fg);
    }
    try std.testing.expectEqual(@as(usize, 3), count);

    var big_ctx = testCtx(allocator, 100000);
    defer big_ctx.deinit();
    var long = subject.visibleRows(&big_ctx, 2, 0, 100000);
    count = 0;
    while (long.next()) |row| : (count += 1) try std.testing.expectEqual(count + 2, row.idx);
    try std.testing.expectEqual(@as(usize, frame_mod.frame.metrics.list_capacity), count);
}

test "visibleRows empty list yields nothing" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, width, height);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    setupFrame(&surface, &zctx);
    var ctx = testCtx(allocator, 8);
    defer ctx.deinit();
    var rows = subject.visibleRows(&ctx, 0, 0, 0);
    try std.testing.expect(rows.next() == null);
}

test "drawSelectionBar no-op when selected >= len" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, width, height);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    setupFrame(&surface, &zctx);
    var ctx = testCtx(allocator, 8);
    defer ctx.deinit();
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    const before = try allocator.dupe(z2d.pixel.ARGB, surface.image_surface_argb.buf);
    defer allocator.free(before);
    try subject.drawSelectionBar(&ctx, 3, 0, 3);
    try std.testing.expectEqualSlices(z2d.pixel.ARGB, before, surface.image_surface_argb.buf);
}

test "drawSelectionBar uses current_pos while animating" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, width, height);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    setupFrame(&surface, &zctx);
    var ctx = testCtx(allocator, 8);
    defer ctx.deinit();
    const background = ui.argbFromU32(ctx.theme.background);

    // Reference: static bar at row 2.
    @memset(surface.image_surface_argb.buf, background);
    ctx.animating = false;
    try subject.drawSelectionBar(&ctx, 2, 0, 5);
    const at_two = try allocator.dupe(z2d.pixel.ARGB, surface.image_surface_argb.buf);
    defer allocator.free(at_two);

    // Static bar at row 0 differs from row 2.
    @memset(surface.image_surface_argb.buf, background);
    try subject.drawSelectionBar(&ctx, 0, 0, 5);
    try std.testing.expect(!std.mem.eql(z2d.pixel.ARGB, at_two, surface.image_surface_argb.buf));

    // Animating at current_pos 2 with selected 0 matches the row-2 reference.
    @memset(surface.image_surface_argb.buf, background);
    ctx.animating = true;
    ctx.current_pos = 2.0;
    try subject.drawSelectionBar(&ctx, 0, 0, 5);
    try std.testing.expectEqualSlices(z2d.pixel.ARGB, at_two, surface.image_surface_argb.buf);
}
