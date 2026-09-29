//! Renders ROM-browser state into launcher frame.

const std = @import("std");
const z2d = @import("z2d");
const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const row_cache = @import("row_cache");
const device = @import("device");
const screen_mod = @import("screen");
const browse = @import("browse");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const marquee = @import("marquee");
const coverflow_mod = @import("coverflow");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const RomBrowseState = @FieldType(screen_mod.Screen, "rom_browse");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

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

fn canAppendRowLayer(plan: *const art_frame_plan.Plan, source: *art_mod.ArtSource) bool {
    return plan.valid and plan.len < art_frame_plan.MAX_LAYER_OPS and source.physicalAddress() != null;
}

fn appendRowLayer(plan: *art_frame_plan.Plan, source: *art_mod.ArtSource, y: u32, width: u32, height: u32) bool {
    if (!canAppendRowLayer(plan, source)) return false;
    return plan.append(.{
        .source = source,
        .logical_rect = .{ .x = 0, .y = @intCast(y), .width = width, .height = height },
        .source_orientation = .card_local,
    });
}

const HORIZONTAL_TITLE_Y: f32 = 450.0;
const HORIZONTAL_TEXT_MARGIN: f64 = 16.0;

test "Brick coverflow title uses scaled native bounds" {
    const bounds = horizontalMetadataGeometry(frame_mod.Layout.init(1024, 768, null, 3));
    try std.testing.expectEqual(@as(f32, 693), bounds.baseline_y);
    try std.testing.expectEqual(@as(f64, 24), bounds.clip_left);
    try std.testing.expectEqual(@as(f64, 999), bounds.clip_right);
    try std.testing.expectEqual(@as(f64, 48), bounds.font_size);
}

fn renderHorizontalMetadata(ctx: *const Ctx, state: *const RomBrowseState, pixels: []u32, transition_x: f64, transition_y: f64) void {
    const f = &frame_mod.frame;
    const selected = @min(state.selected, state.roms.len - 1);
    const geometry = horizontalMetadataGeometry(f.layout);
    const title_atlas = atlas.getAtlas(.bold, geometry.font_size);
    const title_width = @as(f64, atlas.measureText(title_atlas, state.roms[selected].display_name));
    const title_viewport = geometry.clip_right - geometry.clip_left;
    const title_offset = marquee.computeMarqueeOffsetScaled(title_width, title_viewport, ctx.marquee_start_ns, screen_mod.getMonotonicNs(), f.layout.scale);
    const title_x = (geometry.clip_left + geometry.clip_right - title_width) / 2.0 + transition_x - title_offset;
    atlas.drawTextClipped(
        title_atlas,
        pixels,
        f.screen_width,
        state.roms[selected].display_name,
        @floatCast(title_x),
        geometry.baseline_y + @as(f32, @floatCast(transition_y)),
        ctx.theme.foreground,
        @floatCast(geometry.clip_left + transition_x),
        @floatCast(geometry.clip_right + transition_x),
    );
}

fn horizontalMetadataGeometry(layout: frame_mod.Layout) struct { baseline_y: f32, clip_left: f64, clip_right: f64, font_size: f64 } {
    const scale = @as(f64, @floatFromInt(layout.scale)) / 2.0;
    const viewport_left = @as(f64, @floatFromInt(layout.origin_x));
    const viewport_right = viewport_left + @as(f64, @floatFromInt(layout.px(layout.viewport_width)));
    return .{
        .baseline_y = @floatCast(@as(f64, @floatFromInt(layout.origin_y)) + (HORIZONTAL_TITLE_Y + 12.0) * scale),
        .clip_left = viewport_left + HORIZONTAL_TEXT_MARGIN * scale,
        .clip_right = viewport_right - HORIZONTAL_TEXT_MARGIN * scale,
        .font_size = 32.0 * scale,
    };
}

test "ROM selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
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
        .current_theme_name = null,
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

test "rom list row cache produces the same text pixels and one row layer" {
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
        .current_theme_name = null,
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

    var cache = try row_cache.RowCache.init(allocator, 1, 752, frame_mod.LIST_PITCH, false);
    defer cache.deinit();
    const source = cache.entries[0].source;
    source.dirty.store(false, .release);
    source.mma = .{ .padd = 0x1000, .vadd = source.pixels.ptr, .alloc_bytes = @intCast(source.byte_len) };
    defer source.mma = null;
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
        .row_cache = &cache,
        .transition = .{},
    };

    atlas.setPixelTarget(.hardware);
    defer atlas.setPixelTarget(.software);
    try render(&ctx, &ctx.screen.rom_browse);

    try std.testing.expectEqual(@as(u8, 1), plan.len);
    try std.testing.expectEqual(art_frame_plan.Rect{ .x = 0, .y = 99, .width = 752, .height = 44 }, plan.ops[0].logical_rect);
    try std.testing.expectEqual(art_frame_plan.LayerSourceOrientation.card_local, plan.ops[0].source_orientation);
    try std.testing.expect(source.dirty.load(.acquire));

    const source_bytes: []align(@alignOf(u32)) u8 = @alignCast(source.pixels);
    const cached_pixels = std.mem.bytesAsSlice(u32, source_bytes);
    const expected_pixels = try allocator.alloc(u32, 752 * frame_mod.LIST_PITCH);
    defer allocator.free(expected_pixels);
    @memset(expected_pixels, 0);
    const render_inputs = row_cache.RenderInputs{
        .foreground = ctx.theme.foreground,
        .width = 752,
        .height = frame_mod.LIST_PITCH,
        .clip_left = 0,
        .clip_right = 752,
        .origin_x = @intFromFloat(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS),
        .origin_y = @intFromFloat(frame_mod.FONT_ASCENT_OFFSET),
        .selected = false,
        .font_style = .regular,
        .font_size = @intFromFloat(frame_mod.FONT_SIZE),
    };
    atlas.drawTextClipped(
        atlas.getAtlas(.regular, frame_mod.FONT_SIZE),
        expected_pixels,
        752,
        roms[1].display_name,
        @floatFromInt(render_inputs.origin_x),
        @floatFromInt(render_inputs.origin_y),
        render_inputs.foreground,
        @floatFromInt(render_inputs.clip_left),
        @floatFromInt(render_inputs.clip_right),
    );
    try std.testing.expectEqualSlices(u32, expected_pixels, cached_pixels);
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
        .current_theme_name = null,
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
        .current_theme_name = null,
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

test "Brick ROM list selection uses 66 pixel rows inside the centered viewport" {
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
        .current_theme_name = null,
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
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff101010, .foreground = 0xffffffff, .accent = 0xff4477aa },
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .horizontal_coverflow,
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
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();
    ctx.current_pos = 1.0;

    var cache = art_mod.ArtCache.init(allocator);
    defer cache.deinit();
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
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap = &cache;
    frame_mod.frame.art_snap_valid = true;
    frame_mod.frame.fast_mode = false;
    frame_mod.frame.art_identity = .{ .request_id = 1, .caller_id = 2, .selected = 1, .neighborhood_id = 3 };
    frame_mod.frame.art_snapshot_identity = frame_mod.frame.art_identity;

    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    const accent = ui.argbFromU32(ctx.theme.accent);
    var center_pixels: usize = 0;
    var left_pixels: usize = 0;
    var right_pixels: usize = 0;
    var list_row_pixels: usize = 0;
    for (0..560) |y| {
        for (0..752) |x| {
            if (!std.meta.eql(logicalPixel(&surface, x, y), accent)) continue;
            if (x >= 256 and x < 496 and y >= 82 and y < 442) center_pixels += 1;
            if (x >= 96 and x < 320 and y >= 112 and y < 444) left_pixels += 1;
            if (x >= 432 and x < 656 and y >= 112 and y < 444) right_pixels += 1;
            const in_uncovered_row_band =
                (x >= 8 and x < 52) or
                (x >= 240 and x < 256) or
                (x >= 496 and x < 512) or
                (x >= 700 and x < 715);
            if (in_uncovered_row_band and y >= 110 and y < 180) list_row_pixels += 1;
        }
    }

    try std.testing.expect(center_pixels > 0);
    try std.testing.expect(left_pixels > 0);
    try std.testing.expect(right_pixels > 0);
    try std.testing.expectEqual(@as(usize, 0), list_row_pixels);
}

test "rom browser horizontal coverflow leaves missing art blank with a stale snapshot" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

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
        .current_theme_name = null,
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
    for (82..442) |y| {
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
    for (82..442) |y| {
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
        .current_theme_name = null,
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
                if (y >= 450 and pixel.r > 0xc0 and pixel.g > 0xc0 and pixel.b > 0xc0) metadata_min_y[sample] = @min(metadata_min_y[sample], y);
                if (y >= position_band_start and !std.meta.eql(pixel, background)) position_band_pixels[sample] += 1;
            }
        }
    }

    try std.testing.expectEqual(@as(usize, 82), accent_min_y[0]);
    try std.testing.expectEqual(@as(usize, 102), accent_min_y[1]);
    try std.testing.expect(metadata_min_y[0] < 560);
    try std.testing.expectEqual(metadata_min_y[0] + 20, metadata_min_y[1]);
    try std.testing.expectEqual(@as(usize, 0), position_band_pixels[0]);
    try std.testing.expectEqual(@as(usize, 0), position_band_pixels[1]);
}

/// Consumes ROM-browser payload, writes list and optional art through caller-owned launcher frame, and fills absent background pixels.
pub fn render(ctx: *Ctx, payload: *RomBrowseState) !void {
    const f = &frame_mod.frame;
    const state = payload;
    switch (ctx.view_mode) {
        .horizontal_coverflow => {
            if (state.roms.len > 0) {
                const coverflow_pos: f32 = if (f.fast_mode) @floatFromInt(state.selected) else ctx.current_pos;
                const art_cache = if (f.art_snap_valid) f.art_snap else null;
                if (f.art_plan == null) {
                    coverflow_mod.renderHorizontalCoverflow(
                        f.sfc,
                        f.layout,
                        state.roms,
                        coverflow_pos,
                        state.selected,
                        art_cache,
                        f.transition.list_x,
                        f.transition.coverflow_y,
                    );
                }
                const metadata_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
                renderHorizontalMetadata(ctx, state, metadata_pixels, f.transition.list_x, f.transition.coverflow_y);
            }
            return;
        },
        .list => {},
    }

    const list_x = f.transition.list_x;
    const panel_width = f.metrics.clip_right - f.metrics.clip_left;
    if (state.selected < state.roms.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(state.selected);
        const bar_y = f.metrics.selectionBarYAt(selection_position, state.scroll);
        const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
        try widgets.drawSelectedRow(f.zctx, f.metrics.clip_left + f.metrics.bar_margin_x + list_x, bar_y, panel_width - 2.0 * f.metrics.bar_margin_x, bar_h, f.metrics.bar_radius, selectedRowFill(ctx.theme));
    }

    var visible: usize = 0;
    while (visible < @min(ctx.max_visible, f.metrics.list_capacity) and state.scroll + visible < state.roms.len) : (visible += 1) {
        const idx = state.scroll + visible;
        const entry = state.roms[idx];
        const y: u32 = @intCast(f.metrics.rowTop(visible));
        const is_sel = idx == state.selected;

        const atl = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
        const marquee_offset: f64 = if (is_sel) blk: {
            const tw = atlas.measureText(atl, entry.display_name);
            break :blk marquee.computeMarqueeOffsetScaled(tw, panel_width - 2.0 * (f.metrics.bar_margin_x + f.metrics.bar_radius), ctx.marquee_start_ns, screen_mod.getMonotonicNs(), f.layout.scale);
        } else 0.0;

        const fg = if (is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        var cached_row = false;
        if (!is_sel and f.layout.scale == 2 and f.metrics.clip_left == 0 and f.metrics.row_pitch == frame_mod.LIST_PITCH and list_x == 0) {
            if (f.row_cache) |cache| {
                if (f.art_plan) |plan| {
                    const clip_width: u32 = @intFromFloat(panel_width);
                    const render_inputs: row_cache.RenderInputs = .{
                        .foreground = fg,
                        .width = f.screen_width,
                        .height = f.metrics.row_pitch,
                        .clip_left = 0,
                        .clip_right = clip_width,
                        .origin_x = @intFromFloat(f.metrics.bar_margin_x + f.metrics.bar_radius),
                        .origin_y = @intFromFloat(f.metrics.font_ascent_offset),
                        .selected = false,
                        .font_style = .regular,
                        .font_size = @intCast(f.metrics.body_font),
                    };
                    if (row_cache.Key.make(entry.display_name, render_inputs)) |key| {
                        switch (cache.lookup(key)) {
                            .hit => |source| {
                                cached_row = appendRowLayer(plan, source, y, f.screen_width, f.metrics.row_pitch);
                            },
                            .render => |cache_entry| {
                                const source = cache_entry.source;
                                if (canAppendRowLayer(plan, source)) {
                                    const source_bytes: []align(@alignOf(u32)) u8 = @alignCast(source.pixels);
                                    const source_pixels = std.mem.bytesAsSlice(u32, source_bytes);
                                    @memset(source_pixels, 0);
                                    atlas.drawTextClipped(
                                        atl,
                                        source_pixels,
                                        source.width,
                                        entry.display_name,
                                        @floatFromInt(render_inputs.origin_x),
                                        @floatFromInt(render_inputs.origin_y),
                                        fg,
                                        @floatFromInt(render_inputs.clip_left),
                                        @floatFromInt(render_inputs.clip_right),
                                    );
                                    cache.commit(cache_entry, key);
                                    cached_row = appendRowLayer(plan, source, y, f.screen_width, f.metrics.row_pitch);
                                }
                            },
                            .unavailable => {},
                        }
                    }
                }
            }
        }
        if (!cached_row) {
            atlas.drawTextClipped(atl, f.pixels, f.screen_width, entry.display_name, @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius - marquee_offset + list_x), @floatCast(@as(f64, @floatFromInt(y)) + f.metrics.font_ascent_offset), fg, @floatCast(f.metrics.clip_left + list_x), @floatCast(f.metrics.clip_right + list_x));
        }
    }
}

/// Builds the artwork plan for the active ROM-browse coverflow mode.
pub fn buildArtPlan(ctx: *Ctx, payload: *RomBrowseState, plan: *art_frame_plan.Plan) bool {
    const f = &frame_mod.frame;
    if (payload.roms.len == 0 or !f.art_snap_valid) return false;
    const coverflow_pos: f32 = if (f.fast_mode) @floatFromInt(payload.selected) else ctx.current_pos;
    return switch (ctx.view_mode) {
        .horizontal_coverflow => coverflow_mod.buildHorizontalCardPlan(
            payload.roms,
            f.layout,
            coverflow_pos,
            payload.selected,
            f.art_snap,
            f.transition.list_x,
            f.transition.coverflow_y,
            plan,
        ),
        .list => false,
    };
}

/// Renders ROM-browser breadcrumb from recents, console, or ROM state into caller-owned frame pixels.
pub fn renderRomBrowseBreadcrumb(ctx: *Ctx, payload: *RomBrowseState) !void {
    const f = &frame_mod.frame;
    const state = payload;

    var bread_buf: [64]u8 = undefined;
    const bread_text_gl = if (state.is_recents)
        std.fmt.bufPrint(&bread_buf, "{s} - RECENTS", .{device.config.device_display_name}) catch "MINI FLIP - RECENTS"
    else if (state.consoles.len > 0)
        std.fmt.bufPrint(&bread_buf, "{s} - {s}", .{ device.config.device_display_name, state.consoles[state.console_selected].system.tag }) catch "MINI FLIP"
    else if (state.roms.len > 0)
        std.fmt.bufPrint(&bread_buf, "{s} - {s}", .{ device.config.device_display_name, state.roms[state.selected].system.tag }) catch "MINI FLIP"
    else
        std.fmt.bufPrint(&bread_buf, "{s}", .{device.config.device_display_name}) catch "MINI FLIP";
    const breadcrumb_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
    atlas.drawText(atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font)), breadcrumb_pixels, f.screen_width, bread_text_gl, @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y + f.layout.px(2))) + f.transition.header_y), ctx.theme.foreground);
}
