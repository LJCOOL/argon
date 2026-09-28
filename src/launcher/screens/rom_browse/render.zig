//! Renders ROM-browser state into launcher frame.

const std = @import("std");
const z2d = @import("z2d");
const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const row_cache = @import("row_cache");
const art_placeholder = @import("art_placeholder");
const device = @import("device");
const screen_mod = @import("screen");
const browse = @import("browse");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const marquee = @import("marquee");
const coverflow_mod = @import("coverflow");
const footer = @import("footer");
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

fn copyLogicalRegion(
    destination: []z2d.pixel.ARGB,
    source: []const z2d.pixel.ARGB,
    target: atlas.PixelTarget,
    source_x: u32,
    source_y: u32,
    destination_x: u32,
    destination_y: u32,
    width: u32,
    height: u32,
) void {
    const screen_width = device.config.screen_width;
    const screen_height = device.config.screen_height;
    const screen_width_usize: usize = screen_width;
    const height_usize: usize = height;
    const width_usize: usize = width;
    const pixel_count = screen_width_usize * @as(usize, screen_height);
    if (destination.len < pixel_count or source.len < pixel_count or
        source_x > screen_width or width > screen_width - source_x or
        destination_x > screen_width or width > screen_width - destination_x or
        source_y > screen_height or height > screen_height - source_y or
        destination_y > screen_height or height > screen_height - destination_y or
        width > screen_width) return;

    if (target == .hardware) {
        for (0..height_usize) |row| {
            const source_start = (@as(usize, source_y) + row) * screen_width_usize + @as(usize, source_x);
            const destination_start = (@as(usize, destination_y) + row) * screen_width_usize + @as(usize, destination_x);
            @memcpy(
                destination[destination_start .. destination_start + width_usize],
                source[source_start .. source_start + width_usize],
            );
        }
        return;
    }

    const physical_origin = atlas.sourceRectOrigin(.software, screen_width, screen_height, @intCast(destination_x), @intCast(destination_y), width, height);
    for (0..height_usize) |row| {
        const source_start = (@as(usize, source_y) + row) * screen_width_usize + @as(usize, source_x);
        const destination_row = @as(usize, @intCast(physical_origin.y)) + height_usize - 1 - row;
        const destination_start = destination_row * screen_width_usize + @as(usize, @intCast(physical_origin.x));
        const destination_pixels = destination[destination_start .. destination_start + width_usize];
        @memcpy(destination_pixels, source[source_start .. source_start + width_usize]);
        std.mem.reverse(z2d.pixel.ARGB, destination_pixels);
    }
}

fn fillLogicalRegion(
    destination: []z2d.pixel.ARGB,
    target: atlas.PixelTarget,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    pixel: z2d.pixel.ARGB,
) void {
    const screen_width = device.config.screen_width;
    const screen_height = device.config.screen_height;
    const screen_width_usize: usize = screen_width;
    const height_usize: usize = height;
    const width_usize: usize = width;
    const pixel_count = screen_width_usize * @as(usize, screen_height);
    if (destination.len < pixel_count or x > screen_width or width > screen_width - x or
        y > screen_height or height > screen_height - y) return;

    const physical_origin = atlas.sourceRectOrigin(target, screen_width, screen_height, @intCast(x), @intCast(y), width, height);
    for (0..height_usize) |row| {
        const destination_start = (@as(usize, @intCast(physical_origin.y)) + row) * screen_width_usize + @as(usize, @intCast(physical_origin.x));
        @memset(destination[destination_start .. destination_start + width_usize], pixel);
    }
}

fn renderHorizontalMetadata(ctx: *const Ctx, state: *const RomBrowseState, pixels: []u32, transition_x: f64, transition_y: f64) void {
    const f = &frame_mod.frame;
    const selected = @min(state.selected, state.roms.len - 1);
    const title_atlas = atlas.getAtlas(.bold, 32.0);
    const title_width = @as(f64, atlas.measureText(title_atlas, state.roms[selected].display_name));
    const screen_width = @as(f64, @floatFromInt(f.screen_width));
    const title_viewport = screen_width - 2.0 * HORIZONTAL_TEXT_MARGIN;
    const title_offset = marquee.computeMarqueeOffset(title_width, title_viewport, ctx.marquee_start_ns, screen_mod.getMonotonicNs());
    const title_x = (screen_width - title_width) / 2.0 + transition_x - title_offset;
    atlas.drawTextClipped(
        title_atlas,
        pixels,
        f.screen_width,
        state.roms[selected].display_name,
        @floatCast(title_x),
        HORIZONTAL_TITLE_Y + 12.0 + @as(f32, @floatCast(transition_y)),
        ctx.theme.foreground,
        @floatCast(transition_x),
        @floatCast(screen_width + transition_x),
    );
}

test "ROM selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

test "rom browser clips long list text to translated artwork panel" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("This is an intentionally overlong ROM title that must stay inside the moving artwork list panel and must not spill beyond its translated boundary"),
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
        .view_mode = .vertical_art,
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
        try std.testing.expect(min_x >= @as(usize, @intFromFloat(@max(0.0, frame_mod.BAR_MARGIN_X + list_x))));
        try std.testing.expect(max_x <= @as(usize, @intFromFloat(452.0 + list_x)));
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
        .screen_width = 752,
        .line_height = frame_mod.LIST_PITCH,
        .art_snap = &art_snapshot,
        .art_snap_valid = false,
        .fast_mode = false,
        .art_settle_grace = false,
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

    @memset(surface.image_surface_argb.buf, ui.argbFromU32(ctx.theme.background));
    frame_mod.frame.transition = .{ .list_x = -500.0 };
    try render(&ctx, &ctx.screen.rom_browse);
}

test "rom browser renders title placeholders after missing artwork is confirmed" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("Placeholder Game"),
        .file_path = @constCast("/roms/placeholder.gb"),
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
        .view_mode = .vertical_art,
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
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.art_snap = &cache;
    frame_mod.frame.fast_mode = false;
    frame_mod.frame.art_settle_grace = false;
    frame_mod.frame.art_snap_valid = true;
    frame_mod.frame.art_identity = .{ .request_id = 1, .caller_id = 2, .selected = 0, .neighborhood_id = 3 };
    frame_mod.frame.art_snapshot_identity = frame_mod.frame.art_identity;

    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    var border_pixels: usize = 0;
    var title_pixels: usize = 0;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        const x = i % 752;
        const y = i / 752;
        if (x < 30 or x >= 270 or y < 100 or y >= 460) continue;
        if (pixel.r == 0x44 and pixel.g == 0x77 and pixel.b == 0xaa) border_pixels += 1;
        if (x >= 50 and x < 250 and y >= 180 and y < 380 and pixel.r > 0x80 and pixel.g > 0x80 and pixel.b > 0x80) title_pixels += 1;
    }

    try std.testing.expect(border_pixels > 0);
    try std.testing.expect(title_pixels > 0);
}

fn logicalPixel(surface: *const z2d.Surface, x: usize, y: usize) z2d.pixel.ARGB {
    const physical = atlas.sourcePixelPosition(.software, 752, 560, @intCast(x), @intCast(y));
    return surface.image_surface_argb.buf[@as(usize, @intCast(physical.y)) * 752 + @as(usize, @intCast(physical.x))];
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

    frame_mod.frame = undefined;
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
    frame_mod.frame.art_settle_grace = false;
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

test "rom browser horizontal coverflow keeps confirmed placeholders with a stale snapshot" {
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
    frame_mod.frame.art_settle_grace = false;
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
    try std.testing.expect(border_pixels > 0);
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
    frame_mod.frame = undefined;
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
    frame_mod.frame.art_settle_grace = false;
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

test "rom browser suppresses placeholders until artwork snapshot is current" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("Art Game"),
        .file_path = @constCast("/roms/art-game.gb"),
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
        .view_mode = .vertical_art,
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
    frame_mod.frame.art_settle_grace = false;
    frame_mod.frame.art_identity = .{ .request_id = 2, .caller_id = 9, .selected = 0, .neighborhood_id = 4 };
    frame_mod.frame.art_snapshot_identity = .{ .request_id = 1, .caller_id = 9, .selected = 0, .neighborhood_id = 3 };

    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    var border_pixels: usize = 0;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        const x = i % 752;
        const y = i / 752;
        if (x < 30 or x >= 270 or y < 100 or y >= 460) continue;
        if (pixel.r == 0x44 and pixel.g == 0x77 and pixel.b == 0xaa) border_pixels += 1;
    }

    try std.testing.expectEqual(@as(usize, 0), border_pixels);

    frame_mod.frame.art_snap_valid = false;
    frame_mod.frame.art_snapshot_identity = frame_mod.frame.art_identity;
    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    border_pixels = 0;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        const x = i % 752;
        const y = i / 752;
        if (x < 30 or x >= 270 or y < 100 or y >= 460) continue;
        if (pixel.r == 0x44 and pixel.g == 0x77 and pixel.b == 0xaa) border_pixels += 1;
    }

    try std.testing.expectEqual(@as(usize, 0), border_pixels);
}

test "rom browser keeps known placeholders visible while selecting adjacent ROM" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First Placeholder"), .file_path = @constCast("/roms/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Second Placeholder"), .file_path = @constCast("/roms/second.gb"), .system = undefined, .is_bundle = false },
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
        .view_mode = .vertical_art,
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
    const paths = [_][]const u8{ "/roms/first.gb", "/roms/second.gb" };
    for (paths, 0..) |path, i| {
        const entry = &cache.entries[i];
        entry.* = .{
            .rom_index = i,
            .width = 0,
            .height = 0,
            .loaded = true,
            .path = std.mem.zeroes([512:0]u8),
            .path_valid = true,
        };
        @memcpy(entry.path[0..path.len], path);
    }

    frame_mod.frame = undefined;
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
    frame_mod.frame.art_settle_grace = false;
    frame_mod.frame.art_identity = .{ .request_id = 2, .caller_id = 9, .selected = 1, .neighborhood_id = 4 };
    frame_mod.frame.art_snapshot_identity = .{ .request_id = 1, .caller_id = 9, .selected = 0, .neighborhood_id = 3 };

    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    var border_pixels: usize = 0;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        const x = i % 752;
        const y = i / 752;
        if (x < 30 or x >= 270 or y < 100 or y >= 460) continue;
        if (pixel.r == 0x44 and pixel.g == 0x77 and pixel.b == 0xaa) border_pixels += 1;
    }

    try std.testing.expect(border_pixels > 0);
}

test "rom browser keeps placeholders visible while fast-scroll artwork settles" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("Settling Game"),
        .file_path = @constCast("/roms/settling-game.gb"),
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
        .view_mode = .vertical_art,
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
    frame_mod.frame.art_identity = .{ .request_id = 2, .caller_id = 9, .selected = 0, .neighborhood_id = 4 };
    frame_mod.frame.art_snapshot_identity = .{ .request_id = 1, .caller_id = 9, .selected = 0, .neighborhood_id = 3 };

    frame_mod.frame.fast_mode = true;
    frame_mod.frame.art_settle_grace = false;
    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    var fast_border_pixels: usize = 0;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        const x = i % 752;
        const y = i / 752;
        if (x < 30 or x >= 270 or y < 100 or y >= 460) continue;
        if (pixel.r == 0x44 and pixel.g == 0x77 and pixel.b == 0xaa) fast_border_pixels += 1;
    }

    frame_mod.frame.fast_mode = false;
    frame_mod.frame.art_settle_grace = true;
    @memset(surface.image_surface_argb.buf, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 0xff });
    try render(&ctx, &ctx.screen.rom_browse);

    var settled_border_pixels: usize = 0;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        const x = i % 752;
        const y = i / 752;
        if (x < 30 or x >= 270 or y < 100 or y >= 460) continue;
        if (pixel.r == 0x44 and pixel.g == 0x77 and pixel.b == 0xaa) settled_border_pixels += 1;
    }

    try std.testing.expect(fast_border_pixels > 0);
    try std.testing.expect(settled_border_pixels > 0);
}

test "rom browser fast mode preserves the global screenshot background" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("First ROM"),
        .file_path = @constCast("/roms/first.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0xff123456, .foreground = 0xffabcdef },
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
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

    const stale_bg = try allocator.alloc(z2d.pixel.ARGB, 752 * 560);
    defer allocator.free(stale_bg);
    @memset(stale_bg, .{ .r = 0xee, .g = 0x11, .b = 0x22, .a = 0xff });
    ctx.bg_pixels = stale_bg;

    frame_mod.frame = undefined;
    frame_mod.frame.art_plan = null;
    frame_mod.frame.foreground_pixels = null;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.fast_mode = true;
    frame_mod.frame.art_settle_grace = false;
    frame_mod.frame.art_snap_valid = false;

    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    try render(&ctx, &ctx.screen.rom_browse);

    try std.testing.expectEqual(@as(u8, 0xee), surface.image_surface_argb.buf[200 * 752 + 285].r);
    try std.testing.expectEqual(@as(u8, 0x11), surface.image_surface_argb.buf[200 * 752 + 285].g);
    try std.testing.expectEqual(@as(u8, 0x22), surface.image_surface_argb.buf[200 * 752 + 285].b);
}

test "rom browser keeps cards visible with a lagging artwork snapshot" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{.{
        .display_name = @constCast("First ROM"),
        .file_path = @constCast("/roms/first.gb"),
        .system = undefined,
        .is_bundle = false,
    }};
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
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
    @memset(pixels, 0xff);
    cache.entries[0] = .{
        .rom_index = 0,
        .source = try testArtSource(allocator, pixels, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H),
        .width = art_mod.CARD_SEL_W,
        .height = art_mod.CARD_SEL_H,
        .loaded = true,
        .path = std.mem.zeroes([512:0]u8),
        .path_valid = true,
    };
    @memcpy(cache.entries[0].path[0..14], "/roms/first.gb");

    frame_mod.frame = undefined;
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
    frame_mod.frame.art_settle_grace = false;
    frame_mod.frame.art_identity = .{ .request_id = 2, .caller_id = 9, .selected = 0, .neighborhood_id = 4 };
    frame_mod.frame.art_snapshot_identity = .{ .request_id = 1, .caller_id = 9, .selected = 0, .neighborhood_id = 4 };

    for ([_]bool{ true, false }) |fast_mode| {
        frame_mod.frame.fast_mode = fast_mode;
        @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
        try render(&ctx, &ctx.screen.rom_browse);

        var card_pixels: usize = 0;
        for (surface.image_surface_argb.buf, 0..) |pixel, i| {
            const x = i % 752;
            if (x >= 30 and x < 270 and pixel.r == 0xff) card_pixels += 1;
        }
        try std.testing.expect(card_pixels > 0);
    }
}

test "rom browser freezes coverflow during fast mode and animates otherwise" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();

    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("First ROM"), .file_path = @constCast("/roms/first.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Second ROM"), .file_path = @constCast("/roms/second.gb"), .system = undefined, .is_bundle = false },
        .{ .display_name = @constCast("Third ROM"), .file_path = @constCast("/roms/third.gb"), .system = undefined, .is_bundle = false },
    };
    var ctx = Ctx.init(.{
        .allocator = allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{ .background = 0, .foreground = 0, .accent = 0 },
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .vertical_art,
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

    var cache = art_mod.ArtCache.init(allocator);
    defer cache.deinit();
    const art_paths = [_][]const u8{
        "/roms/first.gb",
        "/roms/second.gb",
        "/roms/third.gb",
        "/roms/fourth.gb",
        "/roms/fifth.gb",
        "/roms/sixth.gb",
        "/roms/seventh.gb",
    };
    for (&cache.entries, 0..) |*entry, art_idx| {
        const pixels = try allocator.alloc(u8, art_mod.CARD_SEL_W * art_mod.CARD_SEL_H * 4);
        const argb = @as([*]z2d.pixel.ARGB, @ptrCast(@alignCast(pixels.ptr)))[0 .. pixels.len / @sizeOf(z2d.pixel.ARGB)];
        const shade: u8 = @intCast(0x11 + art_idx * 0x11);
        @memset(argb, .{ .r = shade, .g = shade, .b = shade, .a = 0xff });
        entry.* = .{
            .rom_index = art_idx,
            .source = try testArtSource(allocator, pixels, art_mod.CARD_SEL_W, art_mod.CARD_SEL_H),
            .width = art_mod.CARD_SEL_W,
            .height = art_mod.CARD_SEL_H,
            .loaded = true,
            .path = std.mem.zeroes([512:0]u8),
            .path_valid = true,
        };
        @memcpy(entry.path[0..art_paths[art_idx].len], art_paths[art_idx]);
    }

    frame_mod.frame = undefined;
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
    frame_mod.frame.art_settle_grace = false;
    frame_mod.frame.art_identity = .{};
    frame_mod.frame.art_snapshot_identity = .{};
    ctx.current_pos = 1.25;

    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    frame_mod.frame.fast_mode = true;
    try render(&ctx, &ctx.screen.rom_browse);
    var fast_top: ?usize = null;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        if (i % 752 != 250) continue;
        if (pixel.r == 0x22) {
            fast_top = i / 752;
            break;
        }
    }

    ctx.current_pos = 1.75;
    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    var fast_later_top: ?usize = null;
    try render(&ctx, &ctx.screen.rom_browse);
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        if (i % 752 != 250) continue;
        if (pixel.r == 0x22) {
            fast_later_top = i / 752;
            break;
        }
    }

    ctx.current_pos = 1.25;
    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    frame_mod.frame.fast_mode = false;
    try render(&ctx, &ctx.screen.rom_browse);
    var normal_top: ?usize = null;
    for (surface.image_surface_argb.buf, 0..) |pixel, i| {
        if (i % 752 != 250) continue;
        if (pixel.r == 0x22) {
            normal_top = i / 752;
            break;
        }
    }

    try std.testing.expect(fast_top != null);
    try std.testing.expect(fast_later_top != null);
    try std.testing.expect(normal_top != null);
    try std.testing.expectEqual(@as(usize, 100), fast_top.?);
    try std.testing.expectEqual(@as(usize, 100), fast_later_top.?);
    try std.testing.expectEqual(@as(usize, 194), normal_top.?);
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
                const allow_placeholders = f.art_snap_valid and
                    (f.fast_mode or f.art_settle_grace or f.art_snapshot_identity.eql(f.art_identity));
                if (f.art_plan == null) {
                    coverflow_mod.renderHorizontalCoverflow(
                        f.sfc,
                        f.pixels,
                        f.screen_width,
                        state.roms,
                        coverflow_pos,
                        state.selected,
                        art_cache,
                        .{
                            .background = ctx.theme.background,
                            .foreground = ctx.theme.foreground,
                            .accent = ctx.theme.accent,
                        },
                        allow_placeholders,
                        f.transition.list_x,
                        f.transition.coverflow_y,
                    );
                }
                const metadata_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
                renderHorizontalMetadata(ctx, state, metadata_pixels, f.transition.list_x, f.transition.coverflow_y);
            }
            return;
        },
        .list, .vertical_art => {},
    }

    const list_x = f.transition.list_x;
    const panel_width: f64 = if (ctx.view_mode == .vertical_art) 452.0 else @as(f64, @floatFromInt(device.config.screen_width));
    var visible: usize = 0;
    while (visible < ctx.max_visible and state.scroll + visible < state.roms.len) : (visible += 1) {
        const idx = state.scroll + visible;
        const entry = state.roms[idx];
        const y: u32 = @intCast(55 + visible * f.line_height);
        const is_sel = idx == state.selected;

        if (is_sel) {
            const bar_y: u32 = frame_mod.selectionBarY(y, f.line_height);
            const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
            try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X + list_x, @floatFromInt(bar_y), panel_width - frame_mod.BAR_MARGIN_X, bar_h, frame_mod.BAR_RADIUS, selectedRowFill(ctx.theme));
        }

        const atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);
        const marquee_offset: f64 = if (is_sel) blk: {
            const tw = atlas.measureText(atl, entry.display_name);
            break :blk marquee.computeMarqueeOffset(tw, panel_width - 2.0 * (frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS), ctx.marquee_start_ns, screen_mod.getMonotonicNs());
        } else 0.0;

        const fg = if (is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        var cached_row = false;
        if (!is_sel and ctx.view_mode == .list and f.line_height == frame_mod.LIST_PITCH and f.transition.list_x == 0) {
            if (f.row_cache) |cache| {
                if (f.art_plan) |plan| {
                    const clip_width: u32 = @intFromFloat(panel_width);
                    const render_inputs: row_cache.RenderInputs = .{
                        .foreground = fg,
                        .width = f.screen_width,
                        .height = f.line_height,
                        .clip_left = 0,
                        .clip_right = clip_width,
                        .origin_x = @intFromFloat(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS),
                        .origin_y = @intFromFloat(frame_mod.FONT_ASCENT_OFFSET),
                        .selected = false,
                        .font_style = .regular,
                        .font_size = @intFromFloat(frame_mod.FONT_SIZE),
                    };
                    if (row_cache.Key.make(entry.display_name, render_inputs)) |key| {
                        switch (cache.lookup(key)) {
                            .hit => |source| {
                                cached_row = appendRowLayer(plan, source, y, f.screen_width, f.line_height);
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
                                    cached_row = appendRowLayer(plan, source, y, f.screen_width, f.line_height);
                                }
                            },
                            .unavailable => {},
                        }
                    }
                }
            }
        }
        if (!cached_row) {
            atlas.drawTextClipped(atl, f.pixels, f.screen_width, entry.display_name, @floatCast(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS - marquee_offset + list_x), @floatCast(@as(f64, @floatFromInt(y)) + frame_mod.FONT_ASCENT_OFFSET), fg, @floatCast(list_x), @floatCast(panel_width + list_x));
        }
    }

    if (ctx.view_mode == .vertical_art) {
        const right_w_i = device.config.screen_width - @as(u32, @intFromFloat(panel_width));
        const panel_x: u32 = device.config.screen_width - right_w_i;
        const target = atlas.pixelTarget();
        if (ctx.bg_pixels) |px| {
            copyLogicalRegion(f.sfc.image_surface_argb.buf, px, target, panel_x, 0, panel_x, 0, right_w_i, device.config.screen_height);
        } else {
            const bg_fill: z2d.pixel.ARGB = .{
                .b = @truncate(ctx.theme.background),
                .g = @truncate(ctx.theme.background >> 8),
                .r = @truncate(ctx.theme.background >> 16),
                .a = @truncate(ctx.theme.background >> 24),
            };
            fillLogicalRegion(f.sfc.image_surface_argb.buf, target, panel_x, 0, right_w_i, device.config.screen_height, bg_fill);
        }
    }

    if (ctx.view_mode == .vertical_art and state.roms.len > 0 and f.art_plan == null) {
        const coverflow_pos: f32 = if (f.fast_mode) @floatFromInt(state.selected) else ctx.current_pos;
        const art_cache = if (f.art_snap_valid) f.art_snap else null;
        const allow_placeholders = f.art_snap_valid and
            (f.fast_mode or f.art_settle_grace or f.art_snapshot_identity.eql(f.art_identity));
        coverflow_mod.renderVerticalCoverPanel(
            f.sfc,
            f.pixels,
            f.screen_width,
            state.roms,
            coverflow_pos,
            state.selected,
            art_cache,
            .{
                .background = ctx.theme.background,
                .foreground = ctx.theme.foreground,
                .accent = ctx.theme.accent,
            },
            allow_placeholders,
            f.transition.media_x,
        );
    }
}

/// Builds the artwork plan for the active ROM-browse coverflow mode.
pub fn buildArtPlan(ctx: *Ctx, payload: *RomBrowseState, plan: *art_frame_plan.Plan) bool {
    const f = &frame_mod.frame;
    if (payload.roms.len == 0 or !f.art_snap_valid) return false;
    const coverflow_pos: f32 = if (f.fast_mode) @floatFromInt(payload.selected) else ctx.current_pos;
    const allow_placeholders = f.fast_mode or f.art_settle_grace or f.art_snapshot_identity.eql(f.art_identity);
    const placeholder_style: art_placeholder.Style = .{
        .background = ctx.theme.background,
        .foreground = ctx.theme.foreground,
        .accent = ctx.theme.accent,
    };
    return switch (ctx.view_mode) {
        .horizontal_coverflow => coverflow_mod.buildHorizontalCardPlan(
            payload.roms,
            coverflow_pos,
            payload.selected,
            f.art_snap,
            placeholder_style,
            allow_placeholders,
            f.transition.list_x,
            f.transition.coverflow_y,
            plan,
        ),
        .vertical_art => coverflow_mod.buildVerticalCardPlan(
            payload.roms,
            coverflow_pos,
            payload.selected,
            f.art_snap,
            placeholder_style,
            allow_placeholders,
            f.transition.media_x,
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
    atlas.drawText(atlas.getAtlas(.bold, 36.0), breadcrumb_pixels, f.screen_width, bread_text_gl, @floatCast(footer.MARGIN_R), @floatCast(4.0 + f.transition.header_y), ctx.theme.foreground);
}
