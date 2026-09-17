//! Renders save-slot state into launcher frame.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const screen_mod = @import("screen");
const screenshot_cache_mod = @import("screenshot_cache");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const coverflow_mod = @import("coverflow");
const footer = @import("footer");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const SaveBrowserState = @FieldType(screen_mod.Screen, "save_browser");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

fn slotLabel(entry: screen_mod.SlotEntry, buf: *[16]u8) []const u8 {
    if (entry.is_restore) return "Restore";
    return std.fmt.bufPrint(buf, "{d:0>2}", .{entry.slot_number}) catch "??";
}

test "save-state selected row uses accent and readable text" {
    const theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), selectedRowFill(theme));
    try std.testing.expectEqual(@as(u32, 0xffffffff), selectedRowTextColour(theme));
}

test "save-state Restore row uses its named label" {
    var label_buf: [16]u8 = undefined;
    const label = slotLabel(.{ .slot_number = 0, .is_occupied = true, .is_restore = true }, &label_buf);
    try std.testing.expectEqualStrings("Restore", label);
}

fn frameSsPixels(slot_idx: usize) ?[]const u8 {
    const f = &frame_mod.frame;
    if (!f.ss_snap.callerMatches(f.ss_caller_tag, f.ss_caller_stem)) return null;
    return f.ss_snap.getPixels(slot_idx);
}

const CardBounds = struct {
    min_x: usize,
    max_x: usize,
};

fn screenshotCardBounds(pixels: []const z2d.pixel.ARGB) ?CardBounds {
    var bounds: ?CardBounds = null;
    for (pixels, 0..) |pixel, i| {
        if (pixel.r != 0xff or pixel.g != 0xff or pixel.b != 0xff or pixel.a != 0xff) continue;
        const x = i % 752;
        if (bounds) |*current| {
            current.min_x = @min(current.min_x, x);
            current.max_x = @max(current.max_x, x);
        } else {
            bounds = .{ .min_x = x, .max_x = x };
        }
    }
    return bounds;
}

test "save browser render draws valid coverflow cards during fast mode" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    zctx.translate(752.0, 560.0);
    zctx.rotate(std.math.pi);

    var cache = screenshot_cache_mod.ScreenshotCache.init(allocator);
    defer cache.deinit();
    cache.setCaller("GB", "first");
    const pixels = try allocator.alloc(u8, 412 * 307 * 4);
    @memset(pixels, 0xff);
    @field(cache, "entries")[0] = .{ .slot_index = 0, .pixels = pixels, .width = 412, .height = 307, .loaded = true };

    const slots = try allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 1, .is_occupied = true };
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
        .screen = .{ .save_browser = .{
            .caller = undefined,
            .selected_slot = 0,
            .scroll = 0,
            .slots = slots,
        } },
    });
    defer ctx.deinit();

    frame_mod.frame = undefined;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.ss_snap = &cache;
    frame_mod.frame.ss_snap_valid = true;
    frame_mod.frame.ss_caller_tag = "GB";
    frame_mod.frame.ss_caller_stem = "first";
    frame_mod.frame.fast_mode = true;
    frame_mod.frame.ss_snapshot_identity = .{};
    frame_mod.frame.ss_identity = .{ .request_id = 2 };

    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    frame_mod.frame.transition = .{};
    try render(&ctx, &ctx.screen.save_browser);
    const zero_bounds = screenshotCardBounds(surface.image_surface_argb.buf) orelse return error.ExpectedScreenshotCard;

    try std.testing.expect(surface.image_surface_argb.buf[200 * 752 + 100].r != 0);

    frame_mod.frame.transition = .{ .media_x = 8.0 };
    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    try render(&ctx, &ctx.screen.save_browser);
    const displaced_bounds = screenshotCardBounds(surface.image_surface_argb.buf) orelse return error.ExpectedScreenshotCard;
    try std.testing.expectEqual(@as(i32, @intCast(zero_bounds.min_x)) - 8, @as(i32, @intCast(displaced_bounds.min_x)));
    try std.testing.expectEqual(@as(i32, @intCast(zero_bounds.max_x)) - 8, @as(i32, @intCast(displaced_bounds.max_x)));

    frame_mod.frame.transition = .{};
    frame_mod.frame.fast_mode = false;
    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    try render(&ctx, &ctx.screen.save_browser);
    try std.testing.expectEqual(@as(u8, 0), surface.image_surface_argb.buf[200 * 752 + 100].r);
}

test "save browser render rejects invalid and caller-mismatched snapshots" {
    const allocator = std.testing.allocator;
    var surface = try z2d.Surface.init(.image_surface_argb, allocator, 752, 560);
    defer surface.deinit(allocator);
    var zctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer zctx.deinit();
    var cache = screenshot_cache_mod.ScreenshotCache.init(allocator);
    defer cache.deinit();
    cache.setCaller("GB", "first");
    const pixels = try allocator.alloc(u8, 412 * 307 * 4);
    @memset(pixels, 0xff);
    @field(cache, "entries")[0] = .{ .slot_index = 0, .pixels = pixels, .width = 412, .height = 307, .loaded = true };
    const slots = try allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 1, .is_occupied = true };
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
        .screen = .{ .save_browser = .{ .caller = undefined, .selected_slot = 0, .scroll = 0, .slots = slots } },
    });
    defer ctx.deinit();
    frame_mod.frame = undefined;
    frame_mod.frame.transition = .{};
    frame_mod.frame.zctx = &zctx;
    frame_mod.frame.sfc = &surface;
    frame_mod.frame.pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    frame_mod.frame.screen_width = 752;
    frame_mod.frame.line_height = 50;
    frame_mod.frame.ss_snap = &cache;
    frame_mod.frame.ss_caller_tag = "GB";
    frame_mod.frame.ss_caller_stem = "first";
    frame_mod.frame.fast_mode = true;
    frame_mod.frame.ss_snapshot_identity = .{};
    frame_mod.frame.ss_identity = .{};

    frame_mod.frame.ss_snap_valid = false;
    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    try render(&ctx, &ctx.screen.save_browser);
    try std.testing.expectEqual(@as(u8, 0), surface.image_surface_argb.buf[200 * 752 + 100].r);

    frame_mod.frame.ss_snap_valid = true;
    cache.setCaller("GBA", "other");
    @memset(surface.image_surface_argb.buf, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    try render(&ctx, &ctx.screen.save_browser);
    try std.testing.expectEqual(@as(u8, 0), surface.image_surface_argb.buf[200 * 752 + 100].r);
}

/// Consumes save-browser payload, draws visible slots through caller-owned launcher frame, and renders previews only when snapshot data is valid.
pub fn render(ctx: *Ctx, payload: *SaveBrowserState) !void {
    const f = &frame_mod.frame;
    const state = payload;
    const list_x = f.transition.list_x;

    const LEFT_PANEL_W: f64 = 300.0;
    for (0..@min(state.slots.len, ctx.max_visible)) |sb_visible| {
        const idx = sb_visible;
        const sb_entry = state.slots[idx];
        const sb_y: u32 = @intCast(55 + sb_visible * f.line_height);
        const sb_is_sel = idx == state.selected_slot;

        if (sb_is_sel) {
            const bar_y: u32 = frame_mod.selectionBarY(sb_y, f.line_height);
            const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
            try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X + list_x, @floatFromInt(bar_y), LEFT_PANEL_W, bar_h, frame_mod.BAR_RADIUS, selectedRowFill(ctx.theme));
        }

        const sb_fg = if (sb_is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        const sb_atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);

        var sb_label_buf: [16]u8 = undefined;
        const sb_label = slotLabel(sb_entry, &sb_label_buf);
        atlas.drawTextClipped(sb_atl, f.pixels, f.screen_width, sb_label, @floatCast(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS + list_x), @floatCast(@as(f64, @floatFromInt(sb_y)) + frame_mod.FONT_ASCENT_OFFSET), sb_fg, @floatCast(list_x), @floatCast(LEFT_PANEL_W + list_x));

        const sb_status = if (sb_entry.is_occupied) "Save" else "Empty";
        const status_w = atlas.measureText(sb_atl, sb_status);
        atlas.drawTextClipped(sb_atl, f.pixels, f.screen_width, sb_status, @floatCast(LEFT_PANEL_W - status_w - frame_mod.BAR_MARGIN_X - frame_mod.BAR_RADIUS + list_x), @floatCast(@as(f64, @floatFromInt(sb_y)) + frame_mod.FONT_ASCENT_OFFSET), sb_fg, @floatCast(list_x), @floatCast(LEFT_PANEL_W + list_x));
    }

    if (f.ss_snap_valid and (f.fast_mode or f.ss_snapshot_identity.eql(f.ss_identity))) {
        coverflow_mod.renderSaveBrowserCoverflow(f.sfc, state.slots, ctx.current_pos, state.selected_slot, frameSsPixels, f.transition.media_x);
    }
}

/// Renders save-browser breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderSaveBrowserBreadcrumb(ctx: *Ctx, payload: *SaveBrowserState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, 36.0);
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "SAVE STATES", @floatCast(footer.MARGIN_R), @floatCast(4.0 + f.transition.header_y), ctx.theme.foreground);
}
