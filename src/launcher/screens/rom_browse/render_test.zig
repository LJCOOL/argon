//! Exercises render behavior and regression cases.

const subject = @import("render.zig");
const Ctx = subject.TestAccess.Ctx;
const art_frame_plan = subject.TestAccess.art_frame_plan;
const art_mod = subject.TestAccess.art_mod;
const atlas = subject.TestAccess.atlas;
const frame_mod = subject.TestAccess.frame_mod;
const horizontalMetadataGeometry = subject.TestAccess.horizontalMetadataGeometry;
const render = subject.render;
const list_rows = @import("list_rows");
const std = @import("std");
const widgets = @import("widgets");
const ui = subject.TestAccess.ui;

const z2d = @import("z2d");

const browse = @import("browse");

fn testArtSource(
    allocator: std.mem.Allocator,
    pixels: []u8,
    width: u32,
    height: u32,
) !*art_mod.ArtSource {
    const source = try allocator.create(art_mod.ArtSource);
    source.* = .{
        .allocator = allocator,
        .pixels = pixels,
        .byte_len = pixels.len,
        .width = width,
        .height = height,
        .stride_bytes = width * 4,
    };
    return source;
}

test "1024x768 layout coverflow title uses scaled native bounds" {
    const bounds = horizontalMetadataGeometry(frame_mod.Layout.init(1024, 768, null, 3));
    try std.testing.expectEqual(@as(f32, 579), bounds.baseline_y);
    try std.testing.expectEqual(@as(f64, 24), bounds.clip_left);
    try std.testing.expectEqual(@as(f64, 999), bounds.clip_right);
}

test "ROM selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), list_rows.selectionFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), list_rows.rowColour(theme, true));
}

test "rom browser clips long list text to the list viewport" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("This is an intentionally overlong ROM title that must stay inside the moving list viewport and must not spill beyond its translated boundary"),
        .file_path = @constCast("/roms/long.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 99,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap_valid = false;
    frame_mod.frame.fast_mode = false;

    for ([_]f64{ -100.0, -300.0 }) |list_x| {
        @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
        frame_mod.frame.transition = .{ .list_x = list_x };
        try render(&ctx, &ctx.screen.rom_browse);

        var min_x: usize = 752;
        var max_x: usize = 0;
        var text_pixels: usize = 0;
        for (surface.image_surface_argb.buf, 0..) |pixel, i| {
            if (pixel.r == 0 or pixel.g == 0 or pixel.b == 0) continue;
            const logical_x = 751 - (i % 752);
            min_x = @min(min_x, logical_x);
            max_x = @max(max_x, logical_x);
            text_pixels += 1;
        }

        try std.testing.expect(text_pixels > 0);
        try std.testing.expect(min_x >= @as(usize, @intFromFloat(@max(0.0, frame_mod.frame.metrics.clip_left + frame_mod.frame.metrics.bar_margin_x + list_x))));
        try std.testing.expect(max_x <= @as(usize, @intFromFloat(752.0 + list_x)));
    }
}

test "rom browser clips scrolling selected text inside the selection bar" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("This is an intentionally overlong ROM title that must stay inside the moving list viewport and must not spill beyond its translated boundary"),
        .file_path = @constCast("/roms/long.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .vertical_coverflow,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap_valid = false;
    frame_mod.frame.fast_mode = false;

    for ([_]f64{ 0.0, -100.0, -300.0 }) |list_x| {
        ctx.marquee_start_ns = @import("screen").getMonotonicNs() - 1_500_000_000;
        @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
        frame_mod.frame.transition = .{ .list_x = list_x };
        try render(&ctx, &ctx.screen.rom_browse);

        var min_x: usize = 752;
        var max_x: usize = 0;
        var text_pixels: usize = 0;
        for (surface.image_surface_argb.buf, 0..) |pixel, i| {
            if (pixel.r <= 0x44 or pixel.g <= 0x77 or pixel.b <= 0xaa) continue;
            const logical_x = 751 - (i % 752);
            min_x = @min(min_x, logical_x);
            max_x = @max(max_x, logical_x);
            text_pixels += 1;
        }

        try std.testing.expect(text_pixels > 0);
        try std.testing.expect(min_x >= @as(usize, @intFromFloat(@max(0.0, frame_mod.frame.metrics.clip_left + frame_mod.frame.metrics.bar_margin_x + frame_mod.frame.metrics.bar_radius + list_x))));
        try std.testing.expect(max_x <= @as(usize, @intFromFloat(752.0 * 0.6 - 16.0 - frame_mod.frame.metrics.bar_radius + list_x)));
    }
}

test "rom browser animates rows and clips them vertically" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("This is an intentionally overlong ROM title that must stay inside the moving list viewport and must not spill beyond its translated boundary"),
        .file_path = @constCast("/roms/long.gb"),
        .system = undefined,
        .is_bundle = false,
    }} ** 2;
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 1,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 99,
            .scroll = 1,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap_valid = false;
    frame_mod.frame.fast_mode = false;

    ctx.animating = true;
    for ([_]atlas.PixelTarget{ .software, .hardware }) |target| {
        atlas.setPixelTarget(target);
        defer atlas.setPixelTarget(.software);
        const previous_pixels = try allocator.alloc(z2d.pixel.ARGB, surface.image_surface_argb.buf.len);
        defer allocator.free(previous_pixels);
        for ([_]f32{ 0.5, 0.75 }, 0..) |offset, step| {
            ctx.current_scroll = offset;
            @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
            try render(&ctx, &ctx.screen.rom_browse);

            var text_pixels: usize = 0;

            for (surface.image_surface_argb.buf, 0..) |pixel, i| {
                if (pixel.r == 0 or pixel.g == 0 or pixel.b == 0) continue;
                // The scroll bar strip is not row text.
                if (inScrollBarStrip(i)) continue;
                const logical_y = if (target == .software) 559 - (i / 752) else i / 752;
                try std.testing.expect(logical_y >= 43);
                try std.testing.expect(logical_y < 97);
                text_pixels += 1;
            }
            try std.testing.expect(text_pixels > 0);
            if (step > 0) try std.testing.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(previous_pixels), std.mem.sliceAsBytes(surface.image_surface_argb.buf)));
            @memcpy(previous_pixels, surface.image_surface_argb.buf);
        }
    }
}

/// Width of the edge strip the scroll bar occupies at 2x scale.
const scroll_bar_column = 16;

/// True for pixels in either physical edge strip; the bar's physical side depends on the panel rotation.
fn inScrollBarStrip(i: usize) bool {
    const x = i % 752;
    return x < scroll_bar_column or x >= 752 - scroll_bar_column;
}

fn clearScrollBarStrip(pixels: []u32) void {
    for (pixels, 0..) |*pixel, i| {
        if (inScrollBarStrip(i)) pixel.* = 0xff000000;
    }
}

test "last visible ROM retains all glyph pixels" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("This is an intentionally overlong ROM title that must stay inside the moving list viewport and must not spill beyond its translated boundary"),
        .file_path = @constCast("/roms/long.gb"),
        .system = undefined,
        .is_bundle = false,
    }} ** 2;
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 1,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 99,
            .scroll = 1,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap_valid = false;
    frame_mod.frame.fast_mode = false;

    ctx.animating = false;
    ctx.screen.rom_browse.roms[1].display_name = @constCast("Last glyphs gjpqy");
    const expected = try allocator.alloc(u32, 752 * 560);
    defer allocator.free(expected);
    for ([_]atlas.PixelTarget{ .software, .hardware }) |target| {
        atlas.setPixelTarget(target);
        defer atlas.setPixelTarget(.software);
        @memset(expected, ctx.theme.background);
        @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
        atlas.drawTextClipped(atlas.getAtlas(.regular, 32), expected, 752, "Last glyphs gjpqy", 16, 55, ctx.theme.foreground, 0, 752);
        try render(&ctx, &ctx.screen.rom_browse);
        // The scroll bar strip is not row text.
        clearScrollBarStrip(expected);
        clearScrollBarStrip(frame_mod.frame.pixels);
        try std.testing.expectEqualSlices(u32, expected, frame_mod.frame.pixels);
    }
}

test "rom list draws unselected text into frame pixels without hardware layers" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("Selected row"), .file_path = @constCast("/roms/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Cached row"), .file_path = @constCast("/roms/cached.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    var plan = art_frame_plan.Plan{};
    defer plan.release();

    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    @memset(pixels, 0);
    var art_snapshot = art_mod.ArtCache.init(allocator);
    defer art_snapshot.deinit();
    frame_mod.frame = .{
        .zctx = &zctx,
        .sfc = &surface,
        .pixels = pixels,
        .layout = frame_mod.Layout.init(752, 560, null, 2),
        .metrics = frame_mod.LauncherMetrics.init(frame_mod.Layout.init(752, 560, null, 2)),
        .screen_width = 752,
        .line_height = frame_mod.LIST_PITCH,
        .art_snap = &art_snapshot,
        .art_snap_valid = false,
        .fast_mode = false,
        .art_identity = .{},
        .art_snapshot_identity = .{},
        .art_plan = &plan,
        .transition = .{},
    };

    atlas.setPixelTarget(.hardware);
    defer atlas.setPixelTarget(.software);
    try render(&ctx, &ctx.screen.rom_browse);

    try std.testing.expectEqual(@as(u8, 0), plan.len);
    var visible_text = false;
    for (pixels[99 * 752 .. 143 * 752]) |pixel| {
        if (pixel == ctx.theme.foreground) visible_text = true;
    }
    try std.testing.expect(visible_text);

    ctx.animating = true;
    ctx.current_scroll = 0.5;
    try render(&ctx, &ctx.screen.rom_browse);
    try std.testing.expectEqual(@as(u8, 0), plan.len);
}

const RowBounds = struct {
    min_x: usize,
    max_x: usize,
};

fn selectedRowBounds(pixels: []const z2d.pixel.ARGB, color: z2d.pixel.ARGB) ?RowBounds {
    var bounds: ?RowBounds = null;
    for (pixels, 0..) |pixel, i| {
        if (!std.meta.eql(pixel, color)) continue;
        const x = 751 - (i % 752);
        if (bounds) |*current| {
            current.min_x = @min(current.min_x, x);
            current.max_x = @max(current.max_x, x);
        } else {
            bounds = .{ .min_x = x, .max_x = x };
        }
    }
    return bounds;
}

test "rom browser list transition shifts selected row left in visual space" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("Transition Game"),
        .file_path = @constCast("/roms/transition.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap_valid = false;
    frame_mod.frame.fast_mode = false;

    var bounds: [2]RowBounds = undefined;
    for ([_]f64{ 0.0, -4.0 }, 0..) |list_x, i| {
        @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
        frame_mod.frame.transition = .{ .list_x = list_x };
        try render(&ctx, &ctx.screen.rom_browse);
        bounds[i] = selectedRowBounds(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.accent)) orelse return error.ExpectedSelectedRow;
    }

    try std.testing.expectEqual(bounds[0].min_x - 4, bounds[1].min_x);
    try std.testing.expectEqual(bounds[0].max_x - 4, bounds[1].max_x);
    try std.testing.expect(bounds[0].max_x < 752 - @as(usize, @intFromFloat(frame_mod.BAR_MARGIN_X)));

    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    frame_mod.frame.transition = .{ .list_x = -500.0 };
    try render(&ctx, &ctx.screen.rom_browse);
}

fn logicalPixel(surface: *const z2d.Surface, x: usize, y: usize) z2d.pixel.ARGB {
    const physical = atlas.sourcePixelPosition(.software, 752, 560, @intCast(x), @intCast(y));
    return surface.image_surface_argb.buf[@as(usize, @intCast(physical.y)) * 752 + @as(usize, @intCast(physical.x))];
}

test "rom list selection bar renders at its interpolated position" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/roms/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Second"), .file_path = @constCast("/roms/second.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 1,
            .scroll = 0,
            .is_recents = false,
        } },
    });
    defer ctx.deinit();
    ctx.current_pos = 0.5;
    ctx.animating = true;

    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 44;
    frame_mod.frame.fast_mode = false;
    frame_mod.frame.art_snap_valid = false;

    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));

    try render(&ctx, &ctx.screen.rom_browse);

    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.accent), logicalPixel(&surface, 700, 100)));
    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.accent), logicalPixel(&surface, 740, 100)));
    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.background), logicalPixel(&surface, 750, 100)));
    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.background), logicalPixel(&surface, 700, 145)));
}

test "1024x768 layout ROM list selection uses 66 pixel rows inside the centered viewport" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 1024, 768);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(1024.0, 768.0);
    zctx.rotate(std.math.pi);
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/roms/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Second"), .file_path = @constCast("/roms/second.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 8,
        .theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{ .consoles = &.{}, .console_selected = 0, .console_scroll = 0, .roms = &roms, .selected = 1, .scroll = 0, .is_recents = false, .root_roms = null, .root_selected = 0, .root_scroll = 0 } },
    });
    defer ctx.deinit();
    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(1024, 768, null, 3);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 1024;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap_valid = false;
    frame_mod.frame.fast_mode = false;
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    try render(&ctx, &ctx.screen.rom_browse);
    const accent = ui.argbFromU32(ctx.theme.accent);
    try std.testing.expect(std.meta.eql(accent, logicalPixelAt(&surface, 1024, 900, 170)));
    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.background), logicalPixelAt(&surface, 1024, 900, 240)));
    try std.testing.expect(std.meta.eql(ui.argbFromU32(ctx.theme.background), logicalPixelAt(&surface, 1024, 1023, 170)));
}

fn logicalPixelAt(surface: *z2d.Surface, width: u32, x: u32, y: u32) z2d.pixel.ARGB {
    const position = atlas.sourcePixelPosition(.software, width, @intCast(surface.image_surface_argb.height), @intCast(x), @intCast(y));
    return surface.image_surface_argb.buf[@as(usize, @intCast(position.y)) * width + @as(usize, @intCast(position.x))];
}

fn initHorizontalRenderTest(
    allocator: std.mem.Allocator,
    surface: *z2d.Surface,
    zctx: *z2d.Context,
    roms: []browse.RomEntry,
    ctx: *Ctx,
    cache: *art_mod.ArtCache,
) !void {
    ctx.* = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff101010, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .horizontal_coverflow,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .selected = 1,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    errdefer ctx.deinit();
    ctx.current_pos = 1.0;

    cache.* = art_mod.ArtCache.init(allocator);
    errdefer cache.deinit();
    const art_byte_len = @as(usize, art_mod.CARD_SEL_W) * art_mod.CARD_SEL_H * 4;
    for (roms, 0..) |rom, index| {
        const pixels = try allocator.alloc(u8, art_byte_len);
        @memset(std.mem.bytesAsSlice(z2d.pixel.ARGB, pixels), ui.argbFromU32(ctx.theme.accent));
        cache.entries[index] = .{
            .rom_index = index,
            .source = try testArtSource(allocator, pixels, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H),
            .width = art_mod.CARD_SEL_W,
            .height = art_mod.CARD_SEL_H,
            .loaded = true,
            .path = std.mem.zeroes([512:0]u8),
            .path_valid = true,
        };
        @memcpy(cache.entries[index].path[0..rom.file_path.len], rom.file_path);
    }

    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = zctx;
    frame_mod.frame.sfc = surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap = cache;
    frame_mod.frame.art_snap_valid = true;
    frame_mod.frame.fast_mode = false;
    frame_mod.frame.art_identity = .{ .request_id = 1, .caller_id = 2, .selected = 1, .neighborhood_id = 3 };
    frame_mod.frame.art_snapshot_identity = frame_mod.frame.art_identity;
}

test "rom browser horizontal coverflow renders center and neighbor cards without rows" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First Cover"), .file_path = @constCast("/roms/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Selected Cover"), .file_path = @constCast("/roms/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Last Cover"), .file_path = @constCast("/roms/last.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer ctx.deinit();
    defer cache.deinit();

    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    const accent = ui.argbFromU32(ctx.theme.accent);
    const background: z2d.pixel.ARGB = .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff };
    var center_pixels: usize = 0;
    var left_pixels: usize = 0;
    var right_pixels: usize = 0;
    var list_row_pixels: usize = 0;
    for (0..560) |y| {
        for (0..752) |x| {
            const pixel = logicalPixel(&surface, x, y);
            // Neighbor cards draw the accent art faded to 217 over the background.
            if (isBlend(pixel, accent, background, 217)) {
                if (x >= 16 and x < 180 and y >= 180 and y < 344) left_pixels += 1;
                if (x >= 572 and x < 736 and y >= 180 and y < 344) right_pixels += 1;
            }
            if (!std.meta.eql(pixel, accent)) continue;
            if (x >= 196 and x < 556 and y >= 74 and y < 434) center_pixels += 1;
            const in_uncovered_row_band =
                (x >= 8 and x < 16) or
                (x >= 180 and x < 196) or
                (x >= 556 and x < 572) or
                (x >= 736 and x < 744);
            if (in_uncovered_row_band and y >= 110 and y < 180) list_row_pixels += 1;
        }
    }

    try std.testing.expect(center_pixels > 0);
    try std.testing.expect(left_pixels > 1000);
    try std.testing.expect(right_pixels > 1000);
    try std.testing.expectEqual(@as(usize, 0), list_row_pixels);
}

test "fast horizontal coverflow preserves intermediate software frames" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First Cover"), .file_path = @constCast("/roms/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Selected Cover"), .file_path = @constCast("/roms/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Last Cover"), .file_path = @constCast("/roms/last.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer ctx.deinit();
    defer cache.deinit();

    const expected = try allocator.alloc(u32, frame_mod.frame.pixels.len);
    defer allocator.free(expected);
    for ([_]f32{ 0.25, 0.5, 0.75, 1.25 }) |position| {
        ctx.current_pos = position;
        frame_mod.frame.fast_mode = false;
        @memset(frame_mod.frame.pixels, ctx.theme.background);
        try render(&ctx, &ctx.screen.rom_browse);
        @memcpy(expected, frame_mod.frame.pixels);

        frame_mod.frame.fast_mode = true;
        @memset(frame_mod.frame.pixels, ctx.theme.background);
        try render(&ctx, &ctx.screen.rom_browse);
        try std.testing.expectEqualSlices(u32, expected, frame_mod.frame.pixels);
    }
}

test "fast horizontal coverflow preserves intermediate hardware card geometry" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First Cover"), .file_path = @constCast("/roms/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Selected Cover"), .file_path = @constCast("/roms/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Last Cover"), .file_path = @constCast("/roms/last.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer ctx.deinit();
    defer cache.deinit();

    for (cache.entries[0..roms.len]) |*entry| {
        const source = entry.source.?;
        source.mma = .{ .padd = 0x1000, .vadd = source.pixels.ptr, .alloc_bytes = @intCast(source.byte_len) };
    }
    defer for (cache.entries[0..roms.len]) |*entry| {
        entry.source.?.mma = null;
    };
    for ([_]f32{ 0.25, 0.5, 0.75, 1.25 }) |position| {
        ctx.current_pos = position;
        var normal: art_frame_plan.Plan = .{};
        defer normal.release();
        var fast: art_frame_plan.Plan = .{};
        defer fast.release();
        frame_mod.frame.fast_mode = false;
        try std.testing.expect(subject.buildArtPlan(&ctx, &ctx.screen.rom_browse, &normal));
        frame_mod.frame.fast_mode = true;
        try std.testing.expect(subject.buildArtPlan(&ctx, &ctx.screen.rom_browse, &fast));
        try std.testing.expect(normal.len > 0);
        try std.testing.expectEqual(normal.len, fast.len);
        for ([_]u8{ 0, 128, 255 }) |opacity| {
            frame_mod.frame.transition = .{ .coverflow_opacity = opacity };
            var fading: art_frame_plan.Plan = .{};
            defer fading.release();
            try std.testing.expect(subject.buildArtPlan(&ctx, &ctx.screen.rom_browse, &fading));
            try std.testing.expectEqual(normal.len, fading.len);
            for (normal.ops[0..normal.len], fading.ops[0..fading.len]) |stationary, faded| {
                const expected_opacity: u8 = @intFromFloat(@round(@as(f32, @floatFromInt(stationary.opacity)) * @as(f32, @floatFromInt(opacity)) / 255.0));
                try std.testing.expectEqual(expected_opacity, faded.opacity);
                try std.testing.expectEqual(stationary.logical_rect, faded.logical_rect);
                try std.testing.expect(faded.logical_rect.x >= 0 and faded.logical_rect.y >= 0);
                try std.testing.expect(@as(i64, faded.logical_rect.x) + faded.logical_rect.width <= 752);
                try std.testing.expect(@as(i64, faded.logical_rect.y) + faded.logical_rect.height <= 560);
            }
        }
        frame_mod.frame.transition = .{};
        for (normal.ops[0..normal.len], fast.ops[0..fast.len]) |expected, actual| {
            try std.testing.expectEqual(expected.source, actual.source);
            try std.testing.expectEqual(expected.logical_rect, actual.logical_rect);
        }
    }
}

test "rom browser horizontal coverflow leaves missing art blank with a stale snapshot" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("Missing Cover"),
        .file_path = @constCast("/roms/missing.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff101010, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .horizontal_coverflow,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    var cache = art_mod.ArtCache.init(allocator);
    defer cache.deinit();
    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap = &cache;
    frame_mod.frame.art_snap_valid = true;
    frame_mod.frame.fast_mode = false;
    frame_mod.frame.art_identity = .{ .request_id = 2, .caller_id = 9, .selected = 0, .neighborhood_id = 4 };
    frame_mod.frame.art_snapshot_identity = .{ .request_id = 1, .caller_id = 9, .selected = 0, .neighborhood_id = 3 };

    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);

    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);
    var border_pixels: usize = 0;
    for (74..434) |y| {
        for (256..496) |x| {
            if (std.meta.eql(logicalPixel(&surface, x, y), ui.argbFromU32(ctx.theme.accent))) border_pixels += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), border_pixels);

    const path = roms[0].file_path;
    cache.entries[0] = .{
        .rom_index = 0,
        .status = .missing,
        .width = 0,
        .height = 0,
        .loaded = true,
        .path = std.mem.zeroes([512:0]u8),
        .path_valid = true,
    };
    @memcpy(cache.entries[0].path[0..path.len], path);

    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);
    border_pixels = 0;
    for (74..434) |y| {
        for (256..496) |x| {
            if (std.meta.eql(logicalPixel(&surface, x, y), ui.argbFromU32(ctx.theme.accent))) border_pixels += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), border_pixels);
}

test "rom browser horizontal coverflow moves cards and title without a position counter" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("Transition Title"),
        .file_path = @constCast("/roms/transition.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff101010, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = .{},
        .saved_theme = .{},
        .view_mode = .horizontal_coverflow,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &roms,
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    var cache = art_mod.ArtCache.init(allocator);
    defer cache.deinit();
    const pixels = try allocator.alloc(u8, art_mod.CARD_SEL_W * art_mod.CARD_SEL_H * 4);
    @memset(std.mem.bytesAsSlice(z2d.pixel.ARGB, pixels), ui.argbFromU32(ctx.theme.accent));
    cache.entries[0] = .{
        .rom_index = 0,
        .source = try testArtSource(allocator, pixels, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H),
        .width = art_mod.CARD_SEL_W,
        .height = art_mod.CARD_SEL_H,
        .loaded = true,
        .path = std.mem.zeroes([512:0]u8),
        .path_valid = true,
    };
    @memcpy(cache.entries[0].path[0..roms[0].file_path.len], roms[0].file_path);
    frame_mod.frame = undefined;
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.foreground_zctx = null;
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap = &cache;
    frame_mod.frame.art_snap_valid = true;
    frame_mod.frame.fast_mode = false;
    frame_mod.frame.art_identity = .{ .request_id = 1, .caller_id = 2, .selected = 0, .neighborhood_id = 3 };
    frame_mod.frame.art_snapshot_identity = frame_mod.frame.art_identity;

    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);

    const accent = ui.argbFromU32(ctx.theme.accent);
    const background = ui.argbFromU32(ctx.theme.background);
    var accent_min_y: [2]usize = undefined;
    var metadata_min_y: [2]usize = undefined;
    var position_band_pixels: [2]usize = undefined;
    for ([_]f64{ 0.0, 20.0 }, 0..) |coverflow_y, sample| {
        frame_mod.frame.transition = .{ .coverflow_y = coverflow_y };
        @memset(surface.image_surface_argb.buf, background);
        try render(&ctx, &ctx.screen.rom_browse);

        accent_min_y[sample] = 560;
        metadata_min_y[sample] = 560;
        position_band_pixels[sample] = 0;
        const position_band_start = 495 + @as(usize, @intFromFloat(coverflow_y));
        for (0..560) |y| {
            for (0..752) |x| {
                const pixel = logicalPixel(&surface, x, y);
                if (std.meta.eql(pixel, accent) and x >= 256 and x < 496) accent_min_y[sample] = @min(accent_min_y[sample], y);
                if (y >= 434 + @as(usize, @intFromFloat(coverflow_y)) and std.meta.eql(pixel, accent)) metadata_min_y[sample] = @min(metadata_min_y[sample], y);
                if (y >= position_band_start and !std.meta.eql(pixel, background)) position_band_pixels[sample] += 1;
            }
        }
    }

    try std.testing.expectEqual(@as(usize, 74), accent_min_y[0]);
    try std.testing.expectEqual(@as(usize, 94), accent_min_y[1]);
    try std.testing.expect(metadata_min_y[0] < 560);
    try std.testing.expectEqual(metadata_min_y[0] + 20, metadata_min_y[1]);
    try std.testing.expectEqual(@as(usize, 0), position_band_pixels[0]);
    try std.testing.expectEqual(@as(usize, 0), position_band_pixels[1]);
}

test "horizontal title fades with covers in software and foreground frames" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("Fade Title"),
        .file_path = @constCast("/roms/fade.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    ctx.theme.accent = 0xffffffff;
    defer ctx.deinit();
    defer cache.deinit();
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    var plan = art_frame_plan.Plan{};
    defer {
        frame_mod.frame.art_plan = null;
        frame_mod.frame.foreground_pixels = null;
        frame_mod.frame.foreground_zctx = null;
        frame_mod.frame.transition = .{};
    }
    for ([_]atlas.PixelTarget{ .software, .hardware, .foreground }) |target| {
        atlas.setPixelTarget(target);
        // Production rotates the z2d context only for software frames.
        zctx.setIdentity();
        if (target == .software) {
            zctx.translate(752, 560);
            zctx.rotate(std.math.pi);
        }
        frame_mod.frame.art_plan = if (target == .foreground) &plan else null;
        frame_mod.frame.foreground_pixels = if (target == .foreground) frame_mod.frame.pixels else null;
        for ([_]u8{ 255, 128, 0 }) |opacity| {
            frame_mod.frame.transition = .{ .coverflow_opacity = opacity };
            @memset(frame_mod.frame.pixels, if (target == .foreground) 0 else 0xff000000);
            try render(&ctx, &ctx.screen.rom_browse);
            var brightest: u8 = 0;
            for (434..478) |y| {
                for (0..752) |x| {
                    const position = atlas.sourcePixelPosition(target, 752, 560, @intCast(x), @intCast(y));
                    const pixel = frame_mod.frame.pixels[@as(usize, @intCast(position.y)) * 752 + @as(usize, @intCast(position.x))];
                    const red: u8 = @truncate(pixel >> 16);
                    brightest = @max(brightest, red);
                    if (target == .foreground) try std.testing.expect(red <= @as(u8, @truncate(pixel >> 24)));
                }
            }
            try std.testing.expectEqual(opacity, brightest);
        }
    }
}

test "vertical coverflow renders a centered cover beside a clipped game list" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);
    var cache: art_mod.ArtCache = undefined;
    var ctx: Ctx = undefined;
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Selected game with a very long name that must stay in its list panel"), .file_path = @constCast("/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Last"), .file_path = @constCast("/last.gb"), .system = undefined, .is_bundle = false },
    };
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer cache.deinit();
    defer ctx.deinit();
    ctx.view_mode = .vertical_coverflow;
    ctx.noteMarquee();
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    try render(&ctx, &ctx.screen.rom_browse);
    const accent = ui.argbFromU32(ctx.theme.accent);
    try std.testing.expectEqual(accent, logicalPixel(&surface, 467, 156));
    try std.testing.expectEqual(accent, logicalPixel(&surface, 723, 412));
    try std.testing.expectEqual(ui.argbFromU32(ctx.theme.background), logicalPixel(&surface, 500, 80));
    try std.testing.expectEqual(accent, logicalPixel(&surface, 20, 125));
    try std.testing.expectEqual(ui.argbFromU32(ctx.theme.background), logicalPixel(&surface, 440, 125));
}

test "vertical coverflow selection bar reaches the list text edge" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);
    var cache: art_mod.ArtCache = undefined;
    var ctx: Ctx = undefined;
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Second"), .file_path = @constCast("/second.gb"), .system = undefined, .is_bundle = false },
    };
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer cache.deinit();
    defer ctx.deinit();
    ctx.view_mode = .vertical_coverflow;
    ctx.animating = false;
    ctx.screen.rom_browse.selected = 0;
    frame_mod.frame.transition = .{};
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    try render(&ctx, &ctx.screen.rom_browse);
    const metrics = frame_mod.frame.metrics;
    const list_right: usize = @intFromFloat(metrics.vertical_list_right);
    const bar_y: usize = @intFromFloat(metrics.selectionBarYAt(0, 0) + @as(f64, @floatFromInt(metrics.row_pitch)) / 2.0);
    try std.testing.expectEqual(ui.argbFromU32(ctx.theme.accent), logicalPixel(&surface, list_right - 1, bar_y));
    try std.testing.expectEqual(ui.argbFromU32(ctx.theme.background), logicalPixel(&surface, list_right + 1, bar_y));
}

test "vertical hardware plans retain only visible covers and match software bounds" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Selected"), .file_path = @constCast("/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Last"), .file_path = @constCast("/last.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer ctx.deinit();
    defer cache.deinit();
    ctx.view_mode = .vertical_coverflow;
    for (cache.entries[0..roms.len]) |*entry| {
        const source = entry.source.?;
        source.mma = .{ .padd = 0x1000, .vadd = source.pixels.ptr, .alloc_bytes = @intCast(source.byte_len) };
    }
    defer for (cache.entries[0..roms.len]) |*entry| {
        entry.source.?.mma = null;
    };
    const coverflow = @import("coverflow");
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.hardware);
    ctx.cover_transition.retarget(2);
    for ([_]f32{ 0, 0.25, 0.5, 0.75, 1 }) |progress| {
        ctx.cover_transition.sample(progress);
        for ([_]u8{ 0, 128, 255 }) |opacity| {
            frame_mod.frame.transition = .{ .list_x = -500, .coverflow_y = -500, .coverflow_opacity = opacity };
            var plan: art_frame_plan.Plan = .{};
            defer plan.release();
            try std.testing.expect(subject.buildArtPlan(&ctx, &ctx.screen.rom_browse, &plan));
            try std.testing.expectEqual(@as(u8, if (progress == 0 or progress == 1) 1 else 2), plan.len);
            if (progress == 0 or progress == 1) {
                try std.testing.expectEqual(cache.entries[if (progress == 0) @as(usize, 1) else 2].source.?, plan.ops[0].source);
                try std.testing.expectEqual(opacity, plan.ops[0].opacity);
                try std.testing.expectEqual(@as(i32, 156), plan.ops[0].logical_rect.y);
            } else if (progress == 0.5 and opacity == 255) {
                try std.testing.expectEqual(cache.entries[1].source.?, plan.ops[0].source);
                try std.testing.expectEqual(cache.entries[2].source.?, plan.ops[1].source);
                try std.testing.expectEqual(@as(u8, 128), plan.ops[0].opacity);
                try std.testing.expectEqual(@as(u8, 128), plan.ops[1].opacity);
                try std.testing.expectEqual(@as(i32, 110), plan.ops[0].logical_rect.y);
                try std.testing.expectEqual(@as(i32, 201), plan.ops[1].logical_rect.y);
            }
            for (plan.ops[0..plan.len]) |op| {
                try std.testing.expect(op.logical_rect.x >= 467);
                try std.testing.expect(op.logical_rect.y >= 64);
                try std.testing.expect(@as(i64, op.logical_rect.x) + op.logical_rect.width <= 736);
                try std.testing.expect(@as(i64, op.logical_rect.y) + op.logical_rect.height <= 504);
            }
            @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
            coverflow.renderVerticalCoverflow(&surface, frame_mod.frame.layout, roms, ctx.cover_transition.cards, &cache, opacity);
            if (progress == 0.5 and opacity == 255) {
                try std.testing.expectEqual(@as(u8, 128), surface.image_surface_argb.buf[115 * 752 + 500].a);
                try std.testing.expectEqual(@as(u8, 128), surface.image_surface_argb.buf[450 * 752 + 500].a);
            }
            for (0..560) |y| {
                for (0..752) |x| {
                    if (surface.image_surface_argb.buf[y * 752 + x].a == 0) continue;
                    var contained = false;
                    for (plan.ops[0..plan.len]) |op| {
                        const rect = op.logical_rect;
                        if (x >= rect.x and y >= rect.y and x < @as(i64, rect.x) + rect.width and y < @as(i64, rect.y) + rect.height) contained = true;
                    }
                    try std.testing.expect(contained);
                }
            }
        }
    }
    cache.entries[2].source.?.mma = null;
    cache.entries[2].path[0] = 'x';
    var missing: art_frame_plan.Plan = .{};
    defer missing.release();
    try std.testing.expect(subject.buildArtPlan(&ctx, &ctx.screen.rom_browse, &missing));
    try std.testing.expectEqual(@as(u8, 0), missing.len);
}

test "vertical layered rendering puts the selection bar and text in the foreground" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var foreground = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer foreground.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    var foreground_zctx = z2d.Context.init(std.testing.io, allocator, &foreground);
    defer foreground_zctx.deinit();
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Selected"), .file_path = @constCast("/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Last"), .file_path = @constCast("/last.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer ctx.deinit();
    defer cache.deinit();
    ctx.view_mode = .vertical_coverflow;
    var plan: art_frame_plan.Plan = .{};
    frame_mod.frame.art_plan = &plan;
    frame_mod.frame.foreground_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(foreground.image_surface_argb.buf));
    frame_mod.frame.foreground_zctx = &foreground_zctx;
    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.foreground);
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    @memset(foreground.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    try render(&ctx, &ctx.screen.rom_browse);
    try std.testing.expectEqual(ui.argbFromU32(ctx.theme.accent), foreground.image_surface_argb.buf[125 * 752 + 340]);
    try std.testing.expectEqual(ui.argbFromU32(ctx.theme.background), surface.image_surface_argb.buf[125 * 752 + 340]);
}

test "Animations Off still scrolls overflowing coverflow titles and list labels" {
    const osd = @import("osd");
    osd.get().animations_enabled = false;
    defer osd.resetState();
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Selected game with a very long name that must stay in its list panel and overflow the title viewport"), .file_path = @constCast("/selected.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Last"), .file_path = @constCast("/last.gb"), .system = undefined, .is_bundle = false },
    };
    var cache: art_mod.ArtCache = undefined;
    var ctx: Ctx = undefined;
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer cache.deinit();
    defer ctx.deinit();
    const expected = try allocator.alloc(u32, frame_mod.frame.pixels.len);
    defer allocator.free(expected);
    for ([_]@TypeOf(ctx.view_mode){ .list, .vertical_coverflow, .horizontal_coverflow }) |mode| {
        ctx.view_mode = mode;
        ctx.marquee_start_ns = @import("screen").getMonotonicNs();
        @memset(frame_mod.frame.pixels, ctx.theme.background);
        try render(&ctx, &ctx.screen.rom_browse);
        @memcpy(expected, frame_mod.frame.pixels);
        ctx.marquee_start_ns -= 2_000_000_000;
        @memset(frame_mod.frame.pixels, ctx.theme.background);
        try render(&ctx, &ctx.screen.rom_browse);
        try std.testing.expect(!std.mem.eql(u32, expected, frame_mod.frame.pixels));
    }
}

fn titlePillBottom(layout: frame_mod.Layout) f64 {
    const pill = subject.TestAccess.horizontalTitlePill(layout, frame_mod.LauncherMetrics.init(layout), 100);
    return pill.y + pill.height;
}

test "horizontal title pill hugs and centres a short title" {
    const layout = frame_mod.Layout.init(752, 560, null, 2);
    const metrics = frame_mod.LauncherMetrics.init(layout);
    const width: f64 = atlas.measureText(atlas.getAtlas(.regular, metrics.body_font), "Short title");
    const pill = subject.TestAccess.horizontalTitlePill(layout, metrics, width);
    try std.testing.expectEqual(width + 2 * metrics.bar_radius, pill.width);
    try std.testing.expectEqual(@as(f64, 376), pill.x + pill.width / 2);
    try std.testing.expectEqual(@as(f64, @floatFromInt(metrics.row_pitch)), pill.height);
    try std.testing.expectEqual(pill.x + metrics.bar_radius, pill.text_x);
    // Text sits in the bar exactly as in a list row.
    const row_top = @as(f64, pill.text_y) - metrics.font_ascent_offset;
    try std.testing.expectEqual(row_top + @as(f64, @floatFromInt(metrics.row_pitch / 2)) - metrics.bar_midpoint_offset, pill.y);
}

test "horizontal title pill caps at text margins for long titles" {
    const layout = frame_mod.Layout.init(752, 560, null, 2);
    const pill = subject.TestAccess.horizontalTitlePill(layout, frame_mod.LauncherMetrics.init(layout), 5000);
    try std.testing.expectEqual(@as(f64, 16), pill.x);
    try std.testing.expectEqual(@as(f64, 736), pill.x + pill.width);
}

fn renderTitlePill(allocator: std.mem.Allocator, surface: *z2d.Surface, pixels: []u32, opacity: u8) !void {
    var zctx = z2d.Context.init(std.testing.io, allocator, surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);
    frame_mod.frame.layout = frame_mod.Layout.init(752, 560, null, 2);
    frame_mod.frame.metrics = frame_mod.LauncherMetrics.init(frame_mod.frame.layout);
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.transition = .{};
    frame_mod.frame.transition.coverflow_opacity = opacity;
    var roms = [_]browse.RomEntry{.{ .display_name = @constCast("Short title"), .file_path = @constCast("/title.gb"), .system = undefined, .is_bundle = false }};
    var state: @FieldType(@import("screen").Screen, "rom_browse") = .{ .consoles = &.{}, .console_selected = 0, .console_scroll = 0, .roms = &roms, .selected = 0, .scroll = 0 };
    var ctx: Ctx = undefined;
    ctx.theme = .{ .foreground = 0xffffffff, .accent = 0xff4477aa, .background = 0xff000000 };
    ctx.marquee_start_ns = @import("screen").getMonotonicNs();
    try subject.TestAccess.renderHorizontalMetadata(&ctx, &state, &zctx, pixels, 0, 0);
}

test "horizontal title pill draws selection fill behind title" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    const pixels = try allocator.alloc(u32, 752 * 560);
    defer allocator.free(pixels);
    @memset(pixels, 0);
    try renderTitlePill(allocator, &surface, pixels, 255);
    const metrics = frame_mod.frame.metrics;
    const width: f64 = atlas.measureText(atlas.getAtlas(.regular, metrics.body_font), "Short title");
    const pill = subject.TestAccess.horizontalTitlePill(frame_mod.frame.layout, metrics, width);
    const inside_x: usize = @intFromFloat(pill.x + 1);
    const inside_y: usize = @intFromFloat(pill.y + pill.height / 2);
    try std.testing.expect(std.meta.eql(ui.argbFromU32(0xff4477aa), logicalPixel(&surface, inside_x, inside_y)));
    try std.testing.expect(std.meta.eql(z2d.pixel.ARGB{ .a = 0, .r = 0, .g = 0, .b = 0 }, logicalPixel(&surface, @intFromFloat(pill.x - 2), inside_y)));
    try std.testing.expect(std.mem.indexOfNone(u32, pixels, &.{0}) != null);
}

test "horizontal title pill is hidden at zero coverflow opacity" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    const pixels = try allocator.alloc(u32, 752 * 560);
    defer allocator.free(pixels);
    @memset(pixels, 0);
    try renderTitlePill(allocator, &surface, pixels, 0);
    try std.testing.expect(std.mem.indexOfNone(u32, pixels, &.{0}) == null);
    for (surface.image_surface_argb.buf) |px| try std.testing.expectEqual(@as(u8, 0), px.a);
}

test "vertical coverflow scroll bar sits at the screen right edge" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First"), .file_path = @constCast("/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Second"), .file_path = @constCast("/second.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Third"), .file_path = @constCast("/third.gb"), .system = undefined, .is_bundle = false },
    };
    try initHorizontalRenderTest(allocator, &surface, &zctx, &roms, &ctx, &cache);
    defer cache.deinit();
    defer ctx.deinit();
    ctx.view_mode = .vertical_coverflow;
    ctx.max_visible = 2;
    ctx.animating = false;
    ctx.screen.rom_browse.selected = 0;
    frame_mod.frame.transition = .{};
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    try render(&ctx, &ctx.screen.rom_browse);
    const layout = frame_mod.frame.layout;
    const bar_x = 752 - layout.px(2) - layout.px(4) / 2;
    const bar_y = frame_mod.frame.metrics.list_top + layout.px(8);
    try std.testing.expectEqual(ui.argbFromU32(ctx.theme.accent), logicalPixel(&surface, bar_x, bar_y));
}

fn renderHorizontalDotsFor(rom_count: usize, selected: usize, setup: *const fn (*Ctx) void, check: *const fn (*const z2d.Surface, *Ctx) anyerror!void) !void {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752, 560);
    zctx.rotate(std.math.pi);
    var ctx: Ctx = undefined;
    var cache: art_mod.ArtCache = undefined;
    const roms = try allocator.alloc(browse.RomEntry, rom_count);
    defer allocator.free(roms);
    for (roms) |*rom| rom.* = .{ .display_name = @constCast("Game"), .file_path = @constCast("/game.gb"), .system = undefined, .is_bundle = false };
    try initHorizontalRenderTest(allocator, &surface, &zctx, roms[0..@min(rom_count, 3)], &ctx, &cache);
    defer cache.deinit();
    defer ctx.deinit();
    ctx.screen.rom_browse.roms = roms;
    ctx.screen.rom_browse.selected = selected;
    ctx.current_pos = @floatFromInt(selected);
    ctx.animating = false;
    frame_mod.frame.art_snap_valid = false;
    setup(&ctx);
    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    try render(&ctx, &ctx.screen.rom_browse);
    try check(&surface, &ctx);
}

fn noSetup(_: *Ctx) void {}

fn dotX(index: usize) usize {
    const g = subject.TestAccess.horizontalDotsGeometry(frame_mod.frame.layout);
    const first = g.center_x - g.spacing * @as(f64, @floatFromInt(g.window - 1)) / 2.0;
    return @intFromFloat(first + g.spacing * @as(f64, @floatFromInt(index)));
}

fn dotY() usize {
    return @intFromFloat(subject.TestAccess.horizontalDotsGeometry(frame_mod.frame.layout).cy);
}

test "horizontal coverflow draws a lit dot under the selection" {
    try renderHorizontalDotsFor(50, 0, noSetup, struct {
        fn check(surface: *const z2d.Surface, ctx: *Ctx) !void {
            const accent = ui.argbFromU32(ctx.theme.accent);
            try std.testing.expectEqual(accent, logicalPixel(surface, dotX(0), dotY()));
            try std.testing.expect(!std.meta.eql(accent, logicalPixel(surface, dotX(1), dotY())));
        }
    }.check);
}

test "horizontal coverflow draws no dots for a single ROM" {
    try renderHorizontalDotsFor(1, 0, noSetup, struct {
        fn check(surface: *const z2d.Surface, ctx: *Ctx) !void {
            const background = ui.argbFromU32(ctx.theme.background);
            const y = dotY();
            for (0..752) |x| try std.testing.expectEqual(background, logicalPixel(surface, x, y));
        }
    }.check);
}

test "horizontal coverflow dot snaps when animations are off" {
    defer @import("osd").resetState();
    try renderHorizontalDotsFor(50, 0, struct {
        fn setup(ctx: *Ctx) void {
            @import("osd").setAnimationsEnabled(false);
            ctx.screen.rom_browse.selected = 1;
            ctx.startLerp(1);
            // A settled lerp leaves nothing to animate.
            std.debug.assert(!ctx.animating);
        }
    }.setup, struct {
        fn check(surface: *const z2d.Surface, ctx: *Ctx) !void {
            try std.testing.expectEqual(ui.argbFromU32(ctx.theme.accent), logicalPixel(surface, dotX(1), dotY()));
        }
    }.check);
}

test "horizontal coverflow dots fade with the coverflow transition" {
    try renderHorizontalDotsFor(50, 0, struct {
        fn setup(_: *Ctx) void {
            frame_mod.frame.transition = .{ .coverflow_opacity = 0 };
        }
    }.setup, struct {
        fn check(surface: *const z2d.Surface, ctx: *Ctx) !void {
            const background = ui.argbFromU32(ctx.theme.background);
            try std.testing.expectEqual(background, logicalPixel(surface, dotX(0), dotY()));
            try std.testing.expectEqual(background, logicalPixel(surface, dotX(1), dotY()));
        }
    }.check);
}

test "horizontal coverflow dots keep clear of the title and cap at fifteen" {
    // Flip layout only: the 1024x768 coverflow is laid out in scaled 2x pixels and its title already meets the footer.
    const layout = frame_mod.Layout.init(752, 560, null, 2);
    const dots = subject.TestAccess.horizontalDotsGeometry(layout);
    const title = subject.TestAccess.horizontalMetadataGeometry(layout);
    _ = title;
    const title_bottom = titlePillBottom(layout);
    try std.testing.expect(dots.cy - dots.radius - title_bottom >= @as(f64, @floatFromInt(layout.px(4))));
    try std.testing.expectEqual(@as(usize, 15), dots.window);
    try std.testing.expectEqual(@as(usize, 15), subject.TestAccess.horizontalDotsGeometry(frame_mod.Layout.init(1024, 768, null, 3)).window);
    // An odd window gives mid-list selections a centre dot under the selected cover.
    const row = widgets.pageDotsLayout(dots.center_x, 50, 100, dots.window, dots.spacing, dots.radius);
    try std.testing.expectEqual(dots.center_x, widgets.pageDotHighlightX(row, row.start, 50));
    try std.testing.expectEqual(dots.center_x, row.dots[row.count / 2].cx);
}

test "1024x768 horizontal coverflow stacks covers, title and dots above the footer" {
    const layout = frame_mod.Layout.init(1024, 768, null, 3);
    const footer_top: f64 = @floatFromInt(layout.origin_y + layout.px(layout.viewport_height - frame_mod.Layout.footer_height));
    const dots = subject.TestAccess.horizontalDotsGeometry(layout);
    const title = subject.TestAccess.horizontalMetadataGeometry(layout);
    const title_top: f64 = title.baseline_y;
    const title_bottom = titlePillBottom(layout);
    const cover_bottom: f64 = @floatFromInt(subject.TestAccess.coverflow_mod.horizontalCoverBottom(layout));
    try std.testing.expect(cover_bottom < title_top);
    try std.testing.expect(title_bottom + @as(f64, @floatFromInt(layout.px(4))) <= dots.cy - dots.radius);
    try std.testing.expect(dots.cy + dots.radius < footer_top);
}

fn isBlend(pixel: z2d.pixel.ARGB, top: z2d.pixel.ARGB, bottom: z2d.pixel.ARGB, alpha: i32) bool {
    inline for (.{ "r", "g", "b" }) |channel| {
        const expected = @divTrunc(@as(i32, @field(top, channel)) * alpha + @as(i32, @field(bottom, channel)) * (255 - alpha) + 127, 255);
        if (@abs(@as(i32, @field(pixel, channel)) - expected) > 2) return false;
    }
    return true;
}
