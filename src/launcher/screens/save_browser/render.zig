//! Renders save-slot state into launcher frame.

const std = @import("std");
const z2d = @import("z2d");
const screen_mod = @import("screen");
const screenshot_cache_mod = @import("screenshot_cache");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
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
    if (!f.ss_snap_valid) return null;
    const same_screenshot_source = f.ss_snapshot_identity.caller_id == f.ss_identity.caller_id and
        f.ss_snapshot_identity.save_generation == f.ss_identity.save_generation;
    if (!f.fast_mode and !same_screenshot_source) return null;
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

    try std.testing.expect(surface.image_surface_argb.buf[200 * 752 + 300].r != 0);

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
    if (state.slots.len == 0) return;
    const selected = @min(state.selected_slot, state.slots.len - 1);
    const selected_f: f32 = @floatFromInt(selected);
    const coverflow_pos = if (f.fast_mode or @abs(ctx.current_pos - selected_f) > 1.0) selected_f else ctx.current_pos;
    coverflow_mod.renderSaveBrowserCoverflow(
        f.sfc,
        state.slots,
        coverflow_pos,
        selected,
        frameSsPixels,
        .{ .background = ctx.theme.background, .foreground = ctx.theme.foreground, .accent = ctx.theme.accent },
        f.transition.media_x,
        f.transition.coverflow_y,
    );

    const entry = state.slots[selected];
    var label_buf: [16]u8 = undefined;
    const label = slotLabel(entry, &label_buf);
    const metadata_atl = atlas.getAtlas(.bold, 24.0);
    const status = if (entry.is_occupied) "SAVE STATE" else "EMPTY SLOT";
    const metadata_width = atlas.measureText(metadata_atl, label);
    const status_width = atlas.measureText(metadata_atl, status);
    const metadata_y = @as(f64, @floatCast(coverflow_mod.SS_H_SEL_Y)) + @as(f64, @floatFromInt(coverflow_mod.SS_CARD_H)) + 28.0 + f.transition.coverflow_y;
    atlas.drawText(metadata_atl, f.pixels, f.screen_width, label, @floatCast((@as(f64, @floatFromInt(f.screen_width)) - metadata_width) / 2.0), @floatCast(metadata_y), ctx.theme.foreground);
    atlas.drawText(metadata_atl, f.pixels, f.screen_width, status, @floatCast((@as(f64, @floatFromInt(f.screen_width)) - status_width) / 2.0), @floatCast(metadata_y + 32.0), ctx.theme.accent);
}

/// Draws the selected save screenshot over launcher chrome during launch and return zooms.
pub fn renderTransition(ctx: *Ctx, payload: *SaveBrowserState) void {
    const f = &frame_mod.frame;
    if (f.transition.save_state_zoom <= 0.0) return;
    if (payload.slots.len == 0) return;
    const selected = @min(payload.selected_slot, payload.slots.len - 1);
    coverflow_mod.renderSaveStateZoom(
        f.sfc,
        payload.slots,
        selected,
        frameSsPixels,
        .{ .background = ctx.theme.background, .foreground = ctx.theme.foreground, .accent = ctx.theme.accent },
        f.transition.save_state_zoom,
    );
}

/// Renders save-browser breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderSaveBrowserBreadcrumb(ctx: *Ctx, payload: *SaveBrowserState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, 36.0);
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "SAVE STATES", @floatCast(footer.MARGIN_R), @floatCast(4.0 + f.transition.header_y), ctx.theme.foreground);
}
