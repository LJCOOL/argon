//! Tests Flip frame request acceptance, plan building, and software recovery.

const std = @import("std");
const device = @import("device");
const display_effect = @import("display_effect");
const flip_gfx = @import("flip_gfx");

const presenter = flip_gfx.frame_presenter;
const types = device.frame_request;
const FrameRequest = types.FrameRequest;

const screen_width = device.config.screen_width;
const screen_height = device.config.screen_height;
const full_page_bytes = @as(usize, screen_width) * screen_height * 4;

const clear_source = flip_gfx.PlanSource{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 };

fn stagedSource(width: u32, height: u32, stride_bytes: u32) flip_gfx.PlanSource {
    return .{ .kind = .staging, .padd = 0, .width = width, .height = height, .stride_bytes = stride_bytes, .used_bytes = stride_bytes * height };
}

fn fullStagedSource() flip_gfx.PlanSource {
    return stagedSource(screen_width, screen_height, screen_width * 4);
}

fn overlaySource() flip_gfx.PlanSource {
    return .{ .kind = .overlay, .padd = 0, .width = screen_width, .height = screen_height, .stride_bytes = screen_width * 4, .used_bytes = screen_width * screen_height * 4 };
}

fn fullOverlay() types.OverlayRects {
    var rects = types.OverlayRects{ .rects = undefined, .len = 1 };
    rects.rects[0] = .{ .x = 0, .y = 0, .width = screen_width, .height = screen_height };
    return rects;
}

fn tileSource(rect: types.Rect) flip_gfx.PlanSource {
    return .{ .kind = .osd, .padd = 0, .width = rect.width, .height = rect.height, .stride_bytes = 3008, .used_bytes = rect.height * 3008 };
}

fn badgeSource(rect: types.Rect) flip_gfx.PlanSource {
    return .{ .kind = .badge, .padd = 0, .width = rect.width, .height = rect.height, .stride_bytes = 320, .used_bytes = rect.height * 320 };
}

fn viewport(x_offset: u32, y_offset: u32, width: u32, height: u32) types.Viewport {
    return .{ .x_offset = x_offset, .y_offset = y_offset, .draw_width = width, .draw_height = height, .safe_width = width, .safe_height = height };
}

fn coreFrame(source_width: u32, source_height: u32, format: types.PixelFormat) types.CoreFrame {
    return .{
        .source_width = source_width,
        .source_height = source_height,
        .source_format = format,
        .staged = .{ .width = screen_width, .height = screen_height, .stride_bytes = screen_width * 4 },
        .staging = .cpu_scaled,
        .viewport = viewport(12, 20, 640, 480),
        .effect = .none,
    };
}

fn coreRequest(core: types.CoreFrame) FrameRequest {
    return .{ .content = .{ .core = core } };
}

fn sourcesFor(core: flip_gfx.PlanSource) presenter.Sources {
    return .{ .clear = clear_source, .core = core };
}

test "requests need every resource their content and layers use" {
    const available = presenter.Availability{ .clear_source = true, .overlay_layer = true, .osd_layer = true, .badge_layer = true };
    var request = coreRequest(coreFrame(320, 240, .xrgb8888));
    try std.testing.expect(presenter.accepts(&request, available));

    var overlay = request;
    overlay.overlay = fullOverlay();
    try std.testing.expect(presenter.accepts(&overlay, available));
    var without_overlay = available;
    without_overlay.overlay_layer = false;
    try std.testing.expect(!presenter.accepts(&overlay, without_overlay));

    var tile = request;
    tile.osd = .{ .x = 0, .y = 0, .width = 80, .height = 40 };
    try std.testing.expect(presenter.accepts(&tile, available));
    var without_osd = available;
    without_osd.osd_layer = false;
    try std.testing.expect(!presenter.accepts(&tile, without_osd));

    var badge = request;
    badge.badge = .{ .x = 664, .y = 8, .width = 64, .height = 32 };
    try std.testing.expect(presenter.accepts(&badge, available));
    var without_badge = available;
    without_badge.badge_layer = false;
    try std.testing.expect(!presenter.accepts(&badge, without_badge));

    var without_clear = available;
    without_clear.clear_source = false;
    try std.testing.expect(!presenter.accepts(&request, without_clear));
}

test "effect requests need their mask resources" {
    const available = presenter.Availability{ .clear_source = true };
    const coverage = [_]u8{0} ** 4;
    const columns = [_]u32{0};
    const rows = [_]u32{0};

    var scanlines = coreRequest(coreFrame(320, 240, .xrgb8888));
    scanlines.content.core.effect = .{ .crt = .{ .beam_coverage = &coverage } };
    var no_scanline_mask = available;
    no_scanline_mask.scanline_mask = false;
    try std.testing.expect(!presenter.accepts(&scanlines, no_scanline_mask));
    try std.testing.expect(presenter.accepts(&scanlines, available));

    var lcd = coreRequest(coreFrame(320, 240, .xrgb8888));
    lcd.content.core.effect = .{ .lcd = .{ .source_columns = &columns, .source_rows = &rows } };
    var no_lcd_mask = available;
    no_lcd_mask.lcd_mask = false;
    try std.testing.expect(!presenter.accepts(&lcd, no_lcd_mask));
    try std.testing.expect(presenter.accepts(&lcd, available));
}

test "core source dimensions must fit the shared staging surface" {
    const available = presenter.Availability{ .clear_source = true };
    var request = coreRequest(coreFrame(screen_width, screen_height, .xrgb8888));
    try std.testing.expect(presenter.accepts(&request, available));

    request.content.core.source_height = screen_height + 1;
    try std.testing.expect(!presenter.accepts(&request, available));

    request.content.core.source_height = screen_height;
    request.content.core.source_width = screen_width + 1;
    try std.testing.expect(!presenter.accepts(&request, available));
}

test "acceptance does not depend on the core pixel format" {
    const available = presenter.Availability{ .clear_source = true, .overlay_layer = true, .osd_layer = true, .badge_layer = true };
    for ([_]types.PixelFormat{ .rgb565, .xrgb8888 }) |format| {
        var core = coreFrame(320, 240, format);
        core.viewport = viewport(3, 0, 746, 560);
        const request = coreRequest(core);
        try std.testing.expect(presenter.accepts(&request, available));
    }
}

test "display images and dual screens need a clear source only when partial" {
    const none = presenter.Availability{};
    const image = FrameRequest{ .content = .display_image };
    try std.testing.expect(presenter.accepts(&image, none));

    const placement = types.Rect{ .x = 0, .y = 0, .width = screen_width, .height = screen_height };
    const screen = types.StagedImage{ .width = 256, .height = 192, .stride_bytes = 1024 };
    const full = FrameRequest{ .content = .{ .dual_screen = .{ .placement = placement, .screen = screen, .swapped = false, .inset = true, .full_display = true } } };
    const partial = FrameRequest{ .content = .{ .dual_screen = .{ .placement = placement, .screen = screen, .swapped = false, .inset = true, .full_display = false } } };
    try std.testing.expect(presenter.accepts(&full, none));
    try std.testing.expect(!presenter.accepts(&partial, none));
    try std.testing.expect(presenter.accepts(&partial, .{ .clear_source = true }));
}

test "xrgb composed primary submits a pre-scaled staging frame 1:1" {
    var frame: presenter.Frame = .{};
    const request = coreRequest(coreFrame(320, 240, .xrgb8888));
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, request.content.core, sourcesFor(fullStagedSource())));

    const primary = frame.plan.ops[0].primary;
    try std.testing.expectEqual(@as(u32, screen_width), primary.source.width);
    try std.testing.expectEqual(@as(u32, screen_height), primary.source.height);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_y);
    try std.testing.expectEqual(@as(u32, screen_width), primary.dst_w);
    try std.testing.expectEqual(@as(u32, screen_height), primary.dst_h);
    try std.testing.expect(primary.rotation == .none);
}

test "core plans use the staged ARGB source for RGB565 input" {
    var frame: presenter.Frame = .{};
    const request = coreRequest(coreFrame(320, 240, .rgb565));
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, request.content.core, sourcesFor(fullStagedSource())));

    const primary = frame.plan.ops[0].primary;
    try std.testing.expectEqual(flip_gfx.PlanFormat.argb8888, primary.format);
    try std.testing.expectEqual(@as(u32, screen_width * 4), primary.source.stride_bytes);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_y);
    try std.testing.expectEqual(@as(u32, screen_width), primary.dst_w);
    try std.testing.expectEqual(@as(u32, screen_height), primary.dst_h);
    try std.testing.expect(primary.rotation == .none);
}

test "equivalent live and retained requests share one plan shape" {
    var live: presenter.Frame = .{};
    var retained: presenter.Frame = .{};
    var core = coreFrame(2, 2, .rgb565);
    core.viewport = viewport(0, 0, 2, 2);
    var live_request = coreRequest(core);
    var retained_request = coreRequest(core);
    live_request.page = 0;
    retained_request.page = 1;

    try std.testing.expect(presenter.buildCorePlan(&live, &live_request, core, sourcesFor(fullStagedSource())));
    try std.testing.expect(presenter.buildCorePlan(&retained, &retained_request, core, sourcesFor(fullStagedSource())));

    try std.testing.expectEqual(@as(u8, 1), live.plan.op_count);
    try std.testing.expectEqual(live.plan.op_count, retained.plan.op_count);
    try std.testing.expectEqual(flip_gfx.PlanFormat.argb8888, live.plan.ops[0].primary.format);
    try std.testing.expectEqual(live.plan.ops[0].primary.format, retained.plan.ops[0].primary.format);
}

test "plans reject an empty visible viewport" {
    var frame: presenter.Frame = .{};
    var core = coreFrame(1, 1, .xrgb8888);
    core.viewport = viewport(0, 0, 1, 1);
    const accepted = coreRequest(core);
    try std.testing.expect(presenter.buildCorePlan(&frame, &accepted, core, sourcesFor(fullStagedSource())));

    core.viewport.safe_width = 0;
    const rejected = coreRequest(core);
    try std.testing.expect(!presenter.buildCorePlan(&frame, &rejected, core, sourcesFor(fullStagedSource())));
}

test "native bilinear plans resize native pixels into the viewport" {
    var frame: presenter.Frame = .{};
    var core = coreFrame(320, 240, .xrgb8888);
    core.staging = .device_scaled;
    core.staged = .{ .width = 320, .height = 240, .stride_bytes = screen_width * 4 };
    const request = coreRequest(core);
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, sourcesFor(stagedSource(320, 240, screen_width * 4))));

    const primary = frame.plan.ops[4].primary;
    try std.testing.expectEqual(@as(u32, 320), primary.source.width);
    try std.testing.expectEqual(@as(u32, 240), primary.source.height);
    try std.testing.expectEqual(@as(u32, 100), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 60), primary.dst_y);
    try std.testing.expectEqual(@as(u32, 640), primary.dst_w);
    try std.testing.expectEqual(@as(u32, 480), primary.dst_h);
    try std.testing.expect(primary.rotation == .rotate_180);
}

test "native plans reject a clipped viewport" {
    var frame: presenter.Frame = .{};
    var core = coreFrame(320, 240, .xrgb8888);
    core.staging = .device_scaled;
    core.viewport.safe_width = 600;
    const request = coreRequest(core);
    try std.testing.expect(!presenter.buildCorePlan(&frame, &request, core, sourcesFor(stagedSource(320, 240, screen_width * 4))));
}

test "frame plan orders clear effects overlay OSD and badge" {
    const tile = types.Rect{ .x = 100, .y = 200, .width = 80, .height = 40 };
    const badge = types.Rect{ .x = 664, .y = 8, .width = 64, .height = 32 };
    const coverage = [_]u8{0x40} ** 480;
    var core = coreFrame(320, 240, .xrgb8888);
    core.effect = .{ .crt = .{ .beam_coverage = &coverage } };
    var request = coreRequest(core);
    request.overlay = fullOverlay();
    request.osd = tile;
    request.badge = badge;
    var frame: presenter.Frame = .{};

    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .effect = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 240, .stride_bytes = 16, .used_bytes = 3840 },
        .overlay = overlaySource(),
        .osd = tileSource(tile),
        .badge = badgeSource(badge),
    }));

    const plan = &frame.plan;
    try std.testing.expectEqual(flip_gfx.SourceKind.staging, plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(flip_gfx.SourceKind.overlay, plan.ops[2].blend.source.kind);
    try std.testing.expectEqual(@as(u32, screen_width - tile.x - tile.width), plan.ops[3].blend.dst_x);
    try std.testing.expectEqual(@as(u32, screen_height - tile.y - tile.height), plan.ops[3].blend.dst_y);
    try std.testing.expectEqual(flip_gfx.SourceKind.badge, plan.ops[4].blend.source.kind);
    try std.testing.expectEqual(@as(u8, 5), plan.op_count);
    try std.testing.expect(frame.crt_coverage != null);
}

test "off-screen OSD keeps a core-only plan" {
    var core = coreFrame(320, 240, .xrgb8888);
    core.viewport = viewport(0, 0, screen_width, screen_height);
    var request = coreRequest(core);
    request.osd = .{ .x = 0, .y = screen_height, .width = screen_width, .height = 96 };
    var frame: presenter.Frame = .{};

    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
    }));
    try std.testing.expectEqual(@as(u8, 1), frame.plan.op_count);
}

test "partially visible OSD clips its tile at the screen bottom" {
    var core = coreFrame(320, 240, .xrgb8888);
    core.viewport = viewport(0, 0, screen_width, screen_height);
    const tile = types.Rect{ .x = 0, .y = 513, .width = screen_width, .height = screen_height - 513 };
    var request = coreRequest(core);
    request.osd = tile;
    var frame: presenter.Frame = .{};

    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .osd = tileSource(tile),
    }));

    try std.testing.expectEqual(@as(u8, 2), frame.plan.op_count);
    try std.testing.expectEqual(flip_gfx.SourceKind.osd, frame.plan.ops[1].blend.source.kind);
    try std.testing.expectEqual(tile.height, frame.plan.ops[1].blend.source.height);
    try std.testing.expectEqual(tile.height * 3008, frame.plan.ops[1].blend.source.used_bytes);
    try std.testing.expectEqual(tile.width, frame.plan.ops[1].blend.dst_w);
    try std.testing.expectEqual(tile.height, frame.plan.ops[1].blend.dst_h);
    try std.testing.expectEqual(@as(u32, 0), frame.plan.ops[1].blend.dst_y);
}

test "dismissed OSD omits a tile" {
    var core = coreFrame(320, 240, .xrgb8888);
    core.viewport = viewport(0, 0, 752, 560);
    const request = coreRequest(core);
    var frame: presenter.Frame = .{};

    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
    }));
    try std.testing.expectEqual(@as(u8, 1), frame.plan.op_count);
}

test "settings card tile builds a centered animated card plan" {
    const tile = types.Rect{ .x = 226, .y = 380, .width = 300, .height = 120 };
    var core = coreFrame(320, 240, .xrgb8888);
    core.viewport = viewport(56, 40, 640, 480);
    var request = coreRequest(core);
    request.osd = tile;
    var frame: presenter.Frame = .{};

    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .osd = tileSource(tile),
    }));

    try std.testing.expectEqual(@as(u8, 2), frame.plan.op_count);
    try std.testing.expectEqual(tile.width, frame.plan.ops[1].blend.dst_w);
    try std.testing.expectEqual(tile.height, frame.plan.ops[1].blend.dst_h);
    try std.testing.expectEqual(@as(u32, screen_width - tile.x - tile.width), frame.plan.ops[1].blend.dst_x);
    try std.testing.expectEqual(@as(u32, screen_height - tile.y - tile.height), frame.plan.ops[1].blend.dst_y);
}

test "display image plans skip the clear and keep the OSD tile" {
    const tile = types.Rect{ .x = 226, .y = 380, .width = 300, .height = 120 };
    var request = FrameRequest{ .content = .display_image };
    request.osd = tile;
    var frame: presenter.Frame = .{};

    try std.testing.expect(presenter.buildDisplayImagePlan(&frame, &request, .{
        .core = fullStagedSource(),
        .osd = tileSource(tile),
    }));

    try std.testing.expect(!frame.plan.clear_required);
    try std.testing.expectEqual(@as(u8, 2), frame.plan.op_count);
    try std.testing.expect(frame.plan.ops[0].primary.rotation == .none);
    try std.testing.expectEqual(@as(u32, screen_width), frame.plan.ops[0].primary.dst_w);
    try std.testing.expectEqual(flip_gfx.SourceKind.osd, frame.plan.ops[1].blend.source.kind);
}

test "dual-screen plans place the main screen and a swapped inset" {
    const placement = types.Rect{ .x = 8, .y = 4, .width = 600, .height = 400 };
    const screen = types.StagedImage{ .width = 256, .height = 192, .stride_bytes = 1024 };
    const top = stagedSource(256, 192, 1024);
    var frame: presenter.Frame = .{};
    var request = FrameRequest{ .content = .{ .dual_screen = .{ .placement = placement, .screen = screen, .swapped = true, .inset = true, .full_display = false } } };
    request.overlay = fullOverlay();

    try std.testing.expect(presenter.buildDualScreenPlan(&frame, &request, request.content.dual_screen, .{
        .clear = clear_source,
        .core = top,
        .overlay = overlaySource(),
    }));

    try std.testing.expect(frame.plan.clear_required);
    try std.testing.expectEqual(@as(u8, 4), frame.plan.op_count);
    try std.testing.expectEqual(flip_gfx.SourceKind.clear, frame.plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(@as(u64, 1024 * 192), frame.plan.ops[1].primary.source.padd);
    try std.testing.expectEqual(@as(u64, 0), frame.plan.ops[2].blend.source.padd);
    try std.testing.expectEqual(@as(u32, 300), frame.plan.ops[2].blend.dst_w);
    try std.testing.expectEqual(@as(u32, 200), frame.plan.ops[2].blend.dst_h);
    try std.testing.expectEqual(flip_gfx.SourceKind.overlay, frame.plan.ops[3].blend.source.kind);

    var full = FrameRequest{ .content = .{ .dual_screen = .{ .placement = .{ .x = 0, .y = 0, .width = screen_width, .height = screen_height }, .screen = screen, .swapped = false, .inset = false, .full_display = true } } };
    full.overlay = null;
    try std.testing.expect(presenter.buildDualScreenPlan(&frame, &full, full.content.dual_screen, .{ .core = top }));
    try std.testing.expect(!frame.plan.clear_required);
    try std.testing.expectEqual(@as(u8, 1), frame.plan.op_count);
}

test "panel rectangles use the rotated physical viewport" {
    const full = presenter.panelRect(3, 0, 746, 560);
    try std.testing.expectEqual(@as(u32, 3), full.x);
    try std.testing.expectEqual(@as(u32, 0), full.y);

    const centered = presenter.panelRect(10, 20, 100, 200);
    try std.testing.expectEqual(@as(u32, 642), centered.x);
    try std.testing.expectEqual(@as(u32, 340), centered.y);
}

test "RGB565 LCD mask uses fitted viewport dimensions" {
    const mask = presenter.lcdMaskRect(10, 20, 640, 480);

    try std.testing.expectEqual(@as(u32, 102), mask.dst_x);
    try std.testing.expectEqual(@as(u32, 60), mask.dst_y);
    try std.testing.expectEqual(@as(u32, 640), mask.dst_w);
    try std.testing.expectEqual(@as(u32, 480), mask.dst_h);
}

test "display layout rejects padded stride and incompatible height" {
    const packed_line_length = screen_width * device.config.bytes_per_pixel;
    try std.testing.expect(presenter.layoutCompatible(packed_line_length, screen_height));
    try std.testing.expect(!presenter.layoutCompatible(packed_line_length + device.config.bytes_per_pixel, screen_height));
    try std.testing.expect(!presenter.layoutCompatible(packed_line_length, screen_height - 1));
}

test "an unbound display is not ready" {
    try std.testing.expect(!presenter.displayReady());
}

test "a submission carries the frame, its page token, and release" {
    var frame: presenter.Frame = .{ .page = 2 };

    const submission = presenter.submission(&frame);

    try std.testing.expectEqual(@as(*anyopaque, @ptrCast(&frame)), submission.context);
    try std.testing.expectEqual(flip_gfx.pagePhysicalAddress(0, 2, 0, 0), submission.token);
    try std.testing.expect(submission.run == &flip_gfx.submitFramePlan);
    try std.testing.expect(submission.complete == &flip_gfx.releaseFrameLease);
}

fn recoveryPage() ![]u8 {
    const page = try std.testing.allocator.alloc(u8, full_page_bytes);
    @memset(page, 0x5a);
    return page;
}

test "recovery copies the staged frame into the page" {
    const page = try recoveryPage();
    defer std.testing.allocator.free(page);
    const staged = try std.testing.allocator.alloc(u8, full_page_bytes);
    defer std.testing.allocator.free(staged);
    @memset(staged, 0x3c);
    staged[0] = 0x33;
    staged[1] = 0x22;
    staged[2] = 0x11;
    staged[3] = 0xff;

    try std.testing.expect(presenter.recoverFrom(null, page, staged, screen_width * @sizeOf(u32)));

    try std.testing.expectEqualSlices(u8, staged, page);
}

test "full-display dual-screen recovery copies the staged frame" {
    const page = try recoveryPage();
    defer std.testing.allocator.free(page);
    const staged = try std.testing.allocator.alloc(u8, full_page_bytes);
    defer std.testing.allocator.free(staged);
    for (staged, 0..) |*byte, i| byte.* = @truncate(i *% 7);

    const screen = types.StagedImage{ .width = 4, .height = 4, .stride_bytes = 16 };
    const placement = types.Rect{ .x = 0, .y = 0, .width = screen_width, .height = screen_height };
    const request = FrameRequest{ .content = .{ .dual_screen = .{ .placement = placement, .screen = screen, .swapped = true, .inset = true, .full_display = true } } };
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildDualScreenPlan(&frame, &request, request.content.dual_screen, .{ .core = stagedSource(4, 4, 16) }));

    try std.testing.expect(presenter.recoverFrom(&frame, page, staged, screen_width * @sizeOf(u32)));
    try std.testing.expectEqualSlices(u8, staged, page);
}

test "recovery rejects an undersized staged frame" {
    const page = try recoveryPage();
    defer std.testing.allocator.free(page);
    const undersized = [_]u8{0};

    try std.testing.expect(!presenter.recoverFrom(null, page, &undersized, @sizeOf(u32)));
}

test "native bilinear recovery rescales staged pixels into the page" {
    const page = try recoveryPage();
    defer std.testing.allocator.free(page);
    const pixels = [_]u32{ 0xff000000, 0xffffffff, 0, 0 };
    var core = coreFrame(2, 1, .xrgb8888);
    core.staging = .device_scaled;
    core.viewport = viewport(0, 0, 3, 1);
    core.staged = .{ .width = 2, .height = 1, .stride_bytes = 16 };
    const request = coreRequest(core);
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, sourcesFor(stagedSource(2, 1, 16))));

    try std.testing.expect(presenter.recoverFrom(&frame, page, std.mem.sliceAsBytes(&pixels), 16));

    const actual = std.mem.bytesAsSlice(u32, page);
    for ([_]u32{ 0xffffffff, 0xff808080, 0xff000000 }, actual[actual.len - 3 ..]) |expected, pixel| {
        try std.testing.expectEqual(expected, pixel);
    }
}

test "crt core request accepts without a scanline mask" {
    var available = presenter.Availability{ .clear_source = true };
    available.scanline_mask = false;
    var request = coreRequest(coreFrame(320, 240, .xrgb8888));
    request.content.core.effect = .none;
    try std.testing.expect(presenter.accepts(&request, available));
}

test "crt fallback recovery dims once" {
    const page = try recoveryPage();
    defer std.testing.allocator.free(page);
    const staged = try std.testing.allocator.alloc(u32, screen_width * screen_height);
    defer std.testing.allocator.free(staged);
    for (staged, 0..) |*pixel, i| pixel.* = 0xff000000 | @as(u32, @intCast(i & 0xffffff));
    var core = coreFrame(1, 1, .xrgb8888);
    core.staging = .cpu_scaled;
    core.viewport = viewport(0, 0, 3, 4);
    core.effect = .none;
    core.staged = .{ .width = screen_width, .height = screen_height, .stride_bytes = screen_width * 4 };
    const request = coreRequest(core);
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(screen_width, screen_height, screen_width * 4),
    }));
    try std.testing.expect(frame.crt_coverage == null);
    try std.testing.expect(presenter.recoverFrom(&frame, page, std.mem.sliceAsBytes(staged), screen_width * 4));
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(staged), page[0 .. staged.len * 4]);
}

test "recovery retains captured CRT beam gaps" {
    const page = try recoveryPage();
    defer std.testing.allocator.free(page);
    const staged = try std.testing.allocator.alloc(u32, screen_width * screen_height);
    defer std.testing.allocator.free(staged);
    @memset(staged, 0xffffffff);

    var cache: display_effect.CrtBeamCache(screen_height) = .{};
    const beam = cache.prepare(1, 4, 4).?;
    for ([_]types.Staging{ .cpu_scaled, .device_scaled }) |staging| {
        var core = coreFrame(1, 1, .xrgb8888);
        core.staging = staging;
        core.viewport = viewport(0, 0, 3, 4);
        core.effect = .{ .crt = .{ .beam_coverage = beam } };
        const native = staging == .device_scaled;
        const source_width: u32 = if (native) 1 else screen_width;
        const source_height: u32 = if (native) 1 else screen_height;
        const stride: u32 = if (native) 16 else screen_width * 4;
        core.staged = .{ .width = source_width, .height = source_height, .stride_bytes = stride };
        const request = coreRequest(core);
        var frame: presenter.Frame = .{};
        try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
            .clear = clear_source,
            .core = stagedSource(source_width, source_height, stride),
            .effect = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 4, .stride_bytes = 16, .used_bytes = 64 },
        }));

        try std.testing.expect(presenter.recoverFrom(&frame, page, std.mem.sliceAsBytes(staged), stride));

        const output = std.mem.bytesAsSlice(u32, page);
        try std.testing.expectEqual(@as(u32, 0xffededed), output[output.len - 1]);
        try std.testing.expectEqual(@as(u32, 0xfffdfdfd), output[output.len - 1 - screen_width]);
    }
}

test "scanline mask key tracks format and viewport offset" {
    const base = coreFrame(320, 240, .xrgb8888);
    try std.testing.expect(std.meta.eql(presenter.scanlineMaskKey(base), presenter.scanlineMaskKey(coreFrame(320, 240, .xrgb8888))));
    try std.testing.expect(!std.meta.eql(presenter.scanlineMaskKey(base), presenter.scanlineMaskKey(coreFrame(320, 240, .rgb565))));
    var shifted = base;
    shifted.viewport.y_offset += 1;
    try std.testing.expect(!std.meta.eql(presenter.scanlineMaskKey(base), presenter.scanlineMaskKey(shifted)));
}

test "lcd mask key changes with source size and rotation" {
    const base = coreFrame(320, 240, .xrgb8888);
    try std.testing.expect(std.meta.eql(presenter.lcdMaskKey(base), presenter.lcdMaskKey(coreFrame(320, 240, .xrgb8888))));
    try std.testing.expect(!std.meta.eql(presenter.lcdMaskKey(base), presenter.lcdMaskKey(coreFrame(321, 240, .xrgb8888))));
    try std.testing.expect(presenter.lcdMaskKey(base).rotation != presenter.lcdMaskKey(coreFrame(320, 240, .rgb565)).rotation);
    var shifted = base;
    shifted.viewport.x_offset += 1;
    try std.testing.expect(!std.meta.eql(presenter.lcdMaskKey(base), presenter.lcdMaskKey(shifted)));
}

fn expectRect(expected: types.Rect, actual: types.Rect) !void {
    try std.testing.expectEqual(expected.x, actual.x);
    try std.testing.expectEqual(expected.y, actual.y);
    try std.testing.expectEqual(expected.width, actual.width);
    try std.testing.expectEqual(expected.height, actual.height);
}

test "border rects surround a pillarboxed viewport" {
    const borders = presenter.borderRects(.{ .x = 56, .y = 0 }, screen_width - 112, screen_height);
    try std.testing.expectEqual(@as(u8, 2), borders.len);
    try expectRect(.{ .x = 0, .y = 0, .width = 56, .height = screen_height }, borders.rects[0]);
    try expectRect(.{ .x = screen_width - 56, .y = 0, .width = 56, .height = screen_height }, borders.rects[1]);
}

test "border rects surround a letterboxed viewport" {
    const borders = presenter.borderRects(.{ .x = 0, .y = 40 }, screen_width, screen_height - 80);
    try std.testing.expectEqual(@as(u8, 2), borders.len);
    try expectRect(.{ .x = 0, .y = 0, .width = screen_width, .height = 40 }, borders.rects[0]);
    try expectRect(.{ .x = 0, .y = screen_height - 40, .width = screen_width, .height = 40 }, borders.rects[1]);
}

test "a full-screen viewport has no border rects" {
    const borders = presenter.borderRects(.{ .x = 0, .y = 0 }, screen_width, screen_height);
    try std.testing.expectEqual(@as(u8, 0), borders.len);
}

fn pillarboxedNative() types.CoreFrame {
    var core = coreFrame(320, 240, .xrgb8888);
    core.staging = .device_scaled;
    core.viewport = viewport(56, 0, screen_width - 112, screen_height);
    return core;
}

test "core plans clear only the borders" {
    const tile = types.Rect{ .x = 100, .y = 200, .width = 80, .height = 40 };
    const badge = types.Rect{ .x = 664, .y = 8, .width = 64, .height = 32 };
    const coverage = [_]u8{0x40} ** screen_height;
    var core = pillarboxedNative();
    core.effect = .{ .crt = .{ .beam_coverage = &coverage } };
    var request = coreRequest(core);
    request.overlay = fullOverlay();
    request.osd = tile;
    request.badge = badge;
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .effect = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 240, .stride_bytes = 16, .used_bytes = 3840 },
        .overlay = overlaySource(),
        .osd = tileSource(tile),
        .badge = badgeSource(badge),
    }));

    const destination = presenter.panelRect(56, 0, core.viewport.safe_width, core.viewport.safe_height);
    const borders = presenter.borderRects(destination, core.viewport.safe_width, core.viewport.safe_height);
    try std.testing.expectEqual(@as(u8, 2), borders.len);
    const plan = &frame.plan;
    for (0..borders.len) |i| {
        const op = plan.ops[i].primary;
        try std.testing.expectEqual(flip_gfx.SourceKind.clear, op.source.kind);
        try expectRect(borders.rects[i], .{ .x = op.dst_x, .y = op.dst_y, .width = op.dst_w, .height = op.dst_h });
    }
    try std.testing.expectEqual(flip_gfx.SourceKind.staging, plan.ops[2].primary.source.kind);
    try std.testing.expectEqual(flip_gfx.SourceKind.scanline, plan.ops[3].blend.source.kind);
    try std.testing.expectEqual(flip_gfx.SourceKind.overlay, plan.ops[4].blend.source.kind);
    try std.testing.expectEqual(flip_gfx.SourceKind.osd, plan.ops[5].blend.source.kind);
    try std.testing.expectEqual(flip_gfx.SourceKind.badge, plan.ops[6].blend.source.kind);
    try std.testing.expectEqual(@as(u8, 7), plan.op_count);
}

test "border clears repeat every frame after an OSD tile is dismissed" {
    const tile = types.Rect{ .x = 0, .y = 0, .width = 80, .height = 40 };
    const core = pillarboxedNative();
    var with_osd = coreRequest(core);
    with_osd.osd = tile;
    const without_osd = coreRequest(core);
    const sources = presenter.Sources{ .clear = clear_source, .core = stagedSource(320, 240, 1280), .osd = tileSource(tile) };
    var first: presenter.Frame = .{};
    var second: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&first, &with_osd, core, sources));
    try std.testing.expect(presenter.buildCorePlan(&second, &without_osd, core, sources));
    for ([_]*presenter.Frame{ &first, &second }) |frame| {
        try std.testing.expectEqual(flip_gfx.SourceKind.clear, frame.plan.ops[0].primary.source.kind);
        try std.testing.expectEqual(flip_gfx.SourceKind.clear, frame.plan.ops[1].primary.source.kind);
    }
}

test "overlay blends use one op per rect with offset sources" {
    var core = coreFrame(320, 240, .xrgb8888);
    core.viewport = viewport(0, 0, screen_width, screen_height);
    var request = coreRequest(core);
    var rects = types.OverlayRects{ .rects = undefined, .len = 2 };
    rects.rects[0] = .{ .x = 0, .y = 0, .width = screen_width, .height = 40 };
    rects.rects[1] = .{ .x = 8, .y = 100, .width = 64, .height = 20 };
    request.overlay = rects;
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .overlay = overlaySource(),
    }));

    const plan = &frame.plan;
    try std.testing.expectEqual(@as(u8, 3), plan.op_count);
    const first = plan.ops[1].blend;
    try std.testing.expectEqual(@as(u64, 0), first.source.padd);
    try std.testing.expectEqual(@as(u32, 40), first.dst_h);
    const second = plan.ops[2].blend;
    try std.testing.expectEqual(@as(u64, 100 * screen_width * 4 + 8 * 4), second.source.padd);
    try std.testing.expectEqual(@as(u32, 8), second.dst_x);
    try std.testing.expectEqual(@as(u32, 100), second.dst_y);
    try std.testing.expectEqual(@as(u32, 64), second.source.width);
    try std.testing.expectEqual(@as(u32, 20), second.source.height);
}

test "an overlay with no rects appends no blend" {
    var core = coreFrame(320, 240, .xrgb8888);
    core.viewport = viewport(0, 0, screen_width, screen_height);
    var request = coreRequest(core);
    request.overlay = .{ .rects = undefined, .len = 0 };
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .overlay = overlaySource(),
    }));
    try std.testing.expectEqual(@as(u8, 1), frame.plan.op_count);
}

test "worst-case layered plan fits the operation capacity" {
    const tile = types.Rect{ .x = 100, .y = 200, .width = 80, .height = 40 };
    const badge = types.Rect{ .x = 664, .y = 8, .width = 64, .height = 32 };
    const coverage = [_]u8{0x40} ** screen_height;
    var core = coreFrame(320, 240, .xrgb8888);
    core.staging = .device_scaled;
    core.viewport = viewport(56, 40, 640, 480);
    core.effect = .{ .crt = .{ .beam_coverage = &coverage } };
    var request = coreRequest(core);
    var rects = types.OverlayRects{ .rects = undefined, .len = 5 };
    for (&rects.rects, 0..) |*rect, i| rect.* = .{ .x = 0, .y = @intCast(i * 8), .width = 64, .height = 8 };
    request.overlay = rects;
    request.osd = tile;
    request.badge = badge;
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .effect = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 240, .stride_bytes = 16, .used_bytes = 3840 },
        .overlay = overlaySource(),
        .osd = tileSource(tile),
        .badge = badgeSource(badge),
    }));
    try std.testing.expectEqual(@as(u8, 13), frame.plan.op_count);
}

test "overlay rect used bytes cover the true extent not whole rows" {
    const coverage = [_]u8{0x40} ** 480;
    var core = coreFrame(320, 240, .xrgb8888);
    core.effect = .{ .crt = .{ .beam_coverage = &coverage } };
    var request = coreRequest(core);
    var rects = types.OverlayRects{ .rects = undefined, .len = 1 };
    rects.rects[0] = .{ .x = 56, .y = 559, .width = 640, .height = 1 };
    request.overlay = rects;
    var frame: presenter.Frame = .{};
    try std.testing.expect(presenter.buildCorePlan(&frame, &request, core, .{
        .clear = clear_source,
        .core = stagedSource(320, 240, 1280),
        .effect = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 240, .stride_bytes = 16, .used_bytes = 3840 },
        .overlay = overlaySource(),
    }));
    const blend = frame.plan.ops[frame.plan.op_count - 1].blend;
    try std.testing.expectEqual(@as(u32, 640 * 4), blend.source.used_bytes);
}
