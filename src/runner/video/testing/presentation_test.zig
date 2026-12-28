//! Exercises video presentation behavior and regression cases.

const fixtures = @import("fixtures.zig");
const OsdTile = fixtures.OsdTile;
const OverlaySpan = fixtures.OverlaySpan;
const RawCaptureStats = fixtures.RawCaptureStats;
const SETTINGS_CARD_X_LOGICAL = fixtures.SETTINGS_CARD_X_LOGICAL;
const SoftwareFrame = fixtures.SoftwareFrame;
const device = fixtures.device;
const framebuffer = fixtures.framebuffer;
const libretro = fixtures.libretro;
const osd = fixtures.osd;
const osd_state = fixtures.osd_state;
const rawCaptureStats = fixtures.rawCaptureStats;
const resetState = fixtures.resetState;
const scale_state = fixtures.scale_state;
const std = fixtures.std;
const subject = fixtures.subject;
const videoRefreshCallback = fixtures.videoRefreshCallback;
const video_state = fixtures.video_state;
const z2d = fixtures.z2d;

const FF_BADGE_X = subject.TestAccess.FF_BADGE_X;

const FF_BADGE_Y = subject.TestAccess.FF_BADGE_Y;

const FrameInput = subject.TestAccess.FrameInput;

const FrameGate = subject.TestAccess.FrameGate;

const finishFailedFrame = subject.TestAccess.finishFailedFrame;

const frameGateOpen = subject.TestAccess.frameGateOpen;

const handlePresentFailure = subject.TestAccess.handlePresentFailure;

const stageBegunCore = subject.TestAccess.stageBegunCore;

const stageCoreFrame = subject.TestAccess.stageCoreFrame;

const NUM_PAGES = subject.TestAccess.NUM_PAGES;

const NeonCoreInput = subject.TestAccess.NeonCoreInput;

const buf_size = subject.TestAccess.buf_size;

const builtin = subject.TestAccess.builtin;

const capturePendingHardwareFrame = subject.TestAccess.capturePendingHardwareFrame;

const claimScreenshotAtFrameBoundary = subject.TestAccess.claimScreenshotAtFrameBoundary;

const compositeAndSubmitSettingsFrame = subject.compositeAndSubmitSettingsFrame;

const dev_screenshot = subject.TestAccess.dev_screenshot;

const fb_mod = subject.TestAccess.fb_mod;

const ff = subject.TestAccess.ff;

const fillScanlineRows = subject.TestAccess.fillScanlineRows;

const formatFramePerformanceLog = subject.formatFramePerformanceLog;

const copyMappedPageToTightBuffer = subject.TestAccess.copyMappedPageToTightBuffer;

const linux = subject.TestAccess.linux;

const presenterStillActive = subject.TestAccess.presenterStillActive;

const presentSoftwareBuffer = subject.TestAccess.presentSoftwareBuffer;

const releaseMmaBuffers = subject.releaseMmaBuffers;

const renderCrtShutdown = subject.renderCrtShutdown;

const renderNeonBaseFrame = subject.TestAccess.renderNeonBaseFrame;

const restoreScreenshotClaim = subject.TestAccess.restoreScreenshotClaim;

const selectHardwareOrSoftwareFrame = subject.TestAccess.selectHardwareOrSoftwareFrame;

const stageNeonCoreFrame = subject.TestAccess.stageNeonCoreFrame;

const stopMmaWorker = subject.stopMmaWorker;

const tryBeginHardwareFrame = subject.TestAccess.tryBeginHardwareFrame;

const shutdown_lifecycle = @import("runner_shutdown_lifecycle");

test "development screenshot requests force one software composition" {
    resetState();
    defer resetState();
    defer dev_screenshot.complete();
    framebuffer.g_io = std.testing.io;
    framebuffer.fb_fd = -1;
    (&subject.TestAccess.flags.skip_frame).* = true;
    (&subject.TestAccess.flags.ff_suppress_present).* = true;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    dev_screenshot.request();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expect(dev_screenshot.pending());
}

test "hardware screenshot completes when the mapped page is unavailable" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    defer framebuffer.mmap_ptr = old_mmap_ptr;
    defer dev_screenshot.complete();

    framebuffer.mmap_ptr = null;
    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());

    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = buf_size,
        .hw_callback_page = 0,
        .hw_callback_capture_screenshot = true,
    };
    capturePendingHardwareFrame(@ptrCast(&job));

    try std.testing.expect(!dev_screenshot.pending());
}

test "displayed page reads back upright from the panel-order framebuffer" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    defer {
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
    }

    const width = device.config.screen_width;
    const height = device.config.screen_height;
    const row_bytes = width * device.config.bytes_per_pixel;
    const line_length = row_bytes + 16;
    const page_stride = line_length * height;
    const mapped = try std.testing.allocator.alignedAlloc(u8, .@"4", page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    @memset(mapped, 0xee);
    const page_offset = page_stride;
    // Physical first and last pixels of page 1.
    std.mem.writeInt(u32, mapped[page_offset..][0..4], 0xff030201, .little);
    std.mem.writeInt(u32, mapped[page_offset + (height - 1) * line_length + (width - 1) * 4 ..][0..4], 0xff060504, .little);
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;
    framebuffer.fb_line_length = @intCast(line_length);

    try std.testing.expect(copyMappedPageToTightBuffer(framebuffer, 1, framebuffer.anim_source[0..]));
    const logical = std.mem.bytesAsSlice(u32, framebuffer.anim_source[0..buf_size]);
    const first = device.panel_order.point(device.config.panel_orientation, 0, 0, width, height);
    const last = device.panel_order.point(device.config.panel_orientation, width - 1, height - 1, width, height);
    // The pixel at physical (0, 0) is the logical pixel that maps there.
    try std.testing.expectEqual(@as(u32, 0xff030201), logical[if (first.x == 0 and first.y == 0) 0 else (height - 1) * width + width - 1]);
    try std.testing.expectEqual(@as(u32, 0xff060504), logical[if (last.x == width - 1 and last.y == height - 1) (height - 1) * width + width - 1 else 0]);
}

test "screenshot is never read from a composing presenter's framebuffer page" {
    const Never = struct {
        fn recover(_: ?*const anyopaque, _: []u8) bool {
            return true;
        }
    };
    try std.testing.expect(subject.TestAccess.capturedFrameSurfaceFor(true, Never.recover, 0, null) == null);
}

test "screenshot is upright on rotated_90" {
    const screenshot_ops = @import("../video_screenshot.zig");
    // Every panel, a quarter turn included, captures the upright software page with logical
    // dimensions; a quarter-turn fb page would be height by width and is never read.
    const surface = screenshot_ops.softwareCaptureSurface(0);
    switch (surface) {
        .image_surface_argb => |image| {
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_width)), image.width);
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_height)), image.height);
            try std.testing.expectEqual(@intFromPtr(&framebuffer.pixel_bufs[0]), @intFromPtr(image.buf.ptr));
        },
        else => return error.TestUnexpectedResult,
    }
    // A composing presenter's frame exists only on the fb, so it never captures a hardware frame.
    try std.testing.expectEqual(!device.FramePresenter.composes_pages, screenshot_ops.hardwareMayCapture());
    const Never = struct {
        fn recover(_: ?*const anyopaque, _: []u8) bool {
            return true;
        }
    };
    try std.testing.expect(subject.TestAccess.capturedFrameSurfaceFor(true, Never.recover, 0, null) == null);
    // The page the capture reads is upright: a quarter-turn panel copy of it is a different image.
    const w = 4;
    const h = 2;
    const logical = [_]u32{ 1, 2, 3, 4, 5, 6, 7, 8 };
    var panel: [w * h]u32 = undefined;
    device.display.rotate.copy(.rotated_90, &logical, w, h, &panel, h);
    var back: [w * h]u32 = undefined;
    device.display.rotate.copyBack(.rotated_90, &panel, h, &back, w, h);
    try std.testing.expect(!std.mem.eql(u32, &logical, &panel));
    try std.testing.expectEqualSlices(u32, &logical, &back);
}

test "hardware screenshot rejects a mapped page shorter than one framebuffer page" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    defer {
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
    }

    const page_stride = buf_size - 1;
    const mapped = try std.testing.allocator.alloc(u8, page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;

    try std.testing.expect(!copyMappedPageToTightBuffer(framebuffer, 0, framebuffer.anim_source[0..]));
}

test "RGB565 presentation skips a stride that cannot fit the scaler ABI" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const pixel: u16 = 0;
    const oversized_stride = @as(usize, std.math.maxInt(u32)) + 1;

    videoRefreshCallback(&pixel, 1, 1, oversized_stride * 2);
}

test "frame gate excludes frames needing software composition" {
    const open = FrameGate{
        .active = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 640,
        .draw_h = 480,
        .safe_w = 640,
        .safe_h = 480,
    };
    try std.testing.expect(frameGateOpen(open));

    var inactive = open;
    inactive.active = false;
    try std.testing.expect(!frameGateOpen(inactive));

    var display_not_ready = open;
    display_not_ready.present_ready = false;
    try std.testing.expect(!frameGateOpen(display_not_ready));

    var scale_not_ready = open;
    scale_not_ready.scale_ready = false;
    try std.testing.expect(!frameGateOpen(scale_not_ready));

    var invalid_viewport = open;
    invalid_viewport.safe_w = invalid_viewport.draw_w + 1;
    try std.testing.expect(!frameGateOpen(invalid_viewport));

    var oversized = open;
    oversized.draw_w = device.config.screen_width + 1;
    oversized.safe_w = oversized.draw_w;
    try std.testing.expect(!frameGateOpen(oversized));
}
test "scanline rows follow upright staging on a rotated panel" {
    var rows = [_]u32{0} ** 4;
    const row_lut = [_]u32{ 0, 1, 2, 3 };

    fillScanlineRows(rows[0..], 4, 0, 4, &row_lut);

    try std.testing.expectEqualSlices(u32, &[_]u32{ 0, 1, 2, 3 }, &rows);
}

test "scanline rows follow panel orientation with an offset" {
    inline for ([_]device.PanelOrientation{ .upright, .rotated_180 }) |orientation| {
        var rows = [_]u32{9} ** 6;
        const row_lut = [_]u32{ 10, 11, 12, 13 };

        subject.TestAccess.fillScanlineRowsFor(orientation, rows[0..], 6, 1, 4, &row_lut);

        const expected = if (comptime device.panel_order.reversesRows(orientation)) [_]u32{ 0, 13, 12, 11, 10, 0 } else [_]u32{ 0, 10, 11, 12, 13, 0 };
        try std.testing.expectEqualSlices(u32, &expected, &rows);
    }
}

test "normal fallback renders CRT core pixels without UI layers" {
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    const old_overlay_spans = framebuffer.overlay_spans;
    const old_overlay_pixels = framebuffer.overlay_pixels;
    const old_effect = video_state.test_state.effect.active;
    const old_ff_active = ff.ff_active;
    defer osd.resetState();
    defer {
        subject.TestAccess.presenter_active.*.store(old_active, .release);
        framebuffer.overlay_spans = old_overlay_spans;
        framebuffer.overlay_pixels = old_overlay_pixels;
        video_state.test_state.effect.active = old_effect;
        ff.ff_active = old_ff_active;
    }

    subject.TestAccess.presenter_active.*.store(false, .release);
    const overlay_spans = [_]OverlaySpan{.{ .dst_offset = 0, .len = 1 }};
    const overlay_pixels = [_]u32{0xffaabbcc};
    framebuffer.overlay_spans = @constCast(&overlay_spans);
    framebuffer.overlay_pixels = @constCast(&overlay_pixels);
    osd.get().active_osd = .settings;
    video_state.test_state.effect.active = .crt;
    ff.ff_active = true;

    const source = [_]u32{
        0x00112233,
        0x00445566,
        0x00778899,
        0x00aabbcc,
    };
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source),
        .width = 2,
        .height = 2,
        .pitch = 2 * @sizeOf(u32),
        .bytes_per_pixel = @sizeOf(u32),
        .format = .xrgb8888,
    };
    const col_lut_rev = [_]u32{ 0, 1 };
    const row_lut = [_]u32{ 0, 1 };

    try std.testing.expect(renderNeonBaseFrame(0, frame, .{
        .x_offset = 1,
        .y_offset = 1,
        .draw_w = 2,
        .draw_h = 2,
        .col_lut = &col_lut_rev,
        .row_lut = &row_lut,
    }));

    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    // The software page is upright: viewport origin (1, 1).
    const top_left = @as(usize, device.config.screen_width) + 1;
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xff374859), pixels[top_left + 1]);
    try std.testing.expectEqual(@as(u32, 0xff1e2f40), pixels[top_left]);
    try std.testing.expectEqual(@as(u32, 0xff9daebf), pixels[top_left + device.config.screen_width + 1]);
    try std.testing.expectEqual(@as(u32, 0xff8495a6), pixels[top_left + device.config.screen_width]);
}

test "settings fallback composites the card over the retained background" {
    subject.clearRawSnapshot();
    defer subject.clearRawSnapshot();
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    const old_scale = scale_state.*;
    const old_snapshot_state = osd_state.raw_snapshot_state;
    const old_raw_core_w = osd_state.raw_core_w;
    const old_raw_core_h = osd_state.raw_core_h;
    const old_raw_core_format = osd_state.raw_core_format;
    const old_raw_core_pitch = osd_state.raw_core_pitch;
    const old_settings_tile = osd.settings_card_tile;
    const old_ff_active = ff.ff_active;
    const old_ff_tile = osd.ff_badge_tile;
    const old_db_enabled = framebuffer.db_enabled;
    defer osd.resetState();
    defer {
        subject.TestAccess.presenter_active.*.store(old_active, .release);
        scale_state.* = old_scale;
        osd_state.raw_snapshot_state = old_snapshot_state;
        osd_state.raw_core_w = old_raw_core_w;
        osd_state.raw_core_h = old_raw_core_h;
        osd_state.raw_core_format = old_raw_core_format;
        osd_state.raw_core_pitch = old_raw_core_pitch;
        osd.settings_card_tile = old_settings_tile;
        ff.ff_active = old_ff_active;
        osd.ff_badge_tile = old_ff_tile;
        framebuffer.db_enabled = old_db_enabled;
    }

    subject.TestAccess.presenter_active.*.store(false, .release);
    framebuffer.db_enabled = false;
    scale_state.scale_ready = true;
    scale_state.scale_draw_w = 1;
    scale_state.scale_draw_h = 1;
    scale_state.scale_x_off = 1;
    scale_state.scale_y_off = 1;
    scale_state.col_lut_rev[0] = 0;
    scale_state.row_lut[0] = 0;
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_w = 1;
    osd_state.raw_core_h = 1;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = @sizeOf(u32);
    const source_pixel: u32 = 0x00112233;
    @memcpy(osd_state.raw_core_buf[0..@sizeOf(u32)], std.mem.asBytes(&source_pixel));
    osd.get().active_osd = .settings;
    osd.get().anim_state = .held_visible;
    osd.get().anim_t = 1.0;
    @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0xff });
    osd.get().settings_card_tile_ready = true;
    ff.ff_active = true;
    @memset(&osd.ff_badge_tile, z2d.pixel.ARGB{ .b = 0x44, .g = 0x55, .r = 0x66, .a = 0xff });
    osd.get().ff_badge_tile_ready = true;
    osd.get().ff_badge_last_glyph = ff.ffBadgeGlyph(ff.ff_mode);

    compositeAndSubmitSettingsFrame();

    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    // The settings page is upright on every panel; the display turns it.
    const core_index = @as(usize, 1) * device.config.screen_width + 1;
    const card_index = @as(usize, osd.SETTINGS_CARD_Y_FINAL) * device.config.screen_width + SETTINGS_CARD_X_LOGICAL;
    const badge_index = @as(usize, FF_BADGE_Y) * device.config.screen_width + FF_BADGE_X;
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[core_index]);
    try std.testing.expectEqual(@as(u32, 0xffccbbaa), pixels[card_index]);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[badge_index]);

    const changed_pixel: u32 = 0x00998877;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&changed_pixel));
    @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0x80 });
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[core_index]);
    try std.testing.expectEqual(@as(u32, 0xff665d55), pixels[card_index]);

    osd.get().anim_t = 0;
    osd.get().anim_state = .appearing;
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[core_index]);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[card_index]);
}

test "frame gate accepts a native-resolution viewport" {
    const open = FrameGate{
        .active = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 746,
        .draw_h = 560,
        .safe_w = 746,
        .safe_h = 560,
    };

    try std.testing.expect(frameGateOpen(open));
}
var test_stage_calls: usize = 0;

fn countStageCall(destination: []u32, input: NeonCoreInput) bool {
    _ = destination;
    _ = input;
    test_stage_calls += 1;
    return true;
}

test "core staging runs only after a frame is begun" {
    const source_pixel: u32 = 0x00112233;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source_pixel),
        .width = 1,
        .height = 1,
        .pitch = 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    };
    const columns = [_]u32{0};
    const rows = [_]u32{0};
    const input = FrameInput{
        .frame = frame,
        .back = 0,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 1,
        .draw_h = 1,
        .safe_w = 1,
        .safe_h = 1,
        .col_lut = &columns,
        .row_lut = &rows,
    };
    const staged = subject.TestAccess.request_types.StagedImage{
        .width = device.config.screen_width,
        .height = device.config.screen_height,
        .stride_bytes = device.config.screen_width * 4,
    };
    const staging = try std.testing.allocator.alloc(u32, @as(usize, device.config.screen_width) * device.config.screen_height);
    defer std.testing.allocator.free(staging);
    const old_calls = test_stage_calls;
    defer test_stage_calls = old_calls;
    test_stage_calls = 0;

    try std.testing.expect(stageCoreFrame(staging, input, false, staged, countStageCall));
    try std.testing.expectEqual(@as(usize, 1), test_stage_calls);

    try std.testing.expect(!stageBegunCore(null, input, staged, countStageCall));
    try std.testing.expectEqual(@as(usize, 1), test_stage_calls);
}
test "unavailable hardware frame selects the NEON software fallback" {
    const saved_page = try std.testing.allocator.dupe(u8, framebuffer.pixel_bufs[0][0..]);
    defer {
        @memcpy(framebuffer.pixel_bufs[0][0..], saved_page);
        std.testing.allocator.free(saved_page);
    }

    const source_pixel: u32 = 0x00112233;
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&source_pixel),
        .width = 1,
        .height = 1,
        .pitch = @sizeOf(u32),
        .bytes_per_pixel = @sizeOf(u32),
        .format = .xrgb8888,
    };
    const columns = [_]u32{0};
    const rows = [_]u32{0};

    const selection = selectHardwareOrSoftwareFrame(null, 0, frame, .{
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 1,
        .draw_h = 1,
        .col_lut = &columns,
        .row_lut = &rows,
    });
    switch (selection) {
        .software => {},
        else => return error.ExpectedNeonSoftwareFallback,
    }

    const output = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    try std.testing.expectEqual(@as(u32, 0xff112233), output[0]);
    try std.testing.expectEqual(@as(u32, 0xff000000), output[(device.config.screen_height - 1) * device.config.screen_width + device.config.screen_width - 1]);
}

test "settings and live frames share staged core preparation" {
    const live_pixels = [_]u16{ 0xf800, 0x07e0, 0x001f, 0xffff };
    const retained_pixels = [_]u16{
        0xf800, 0x07e0, 0xdead,
        0x001f, 0xffff, 0xbeef,
    };
    const live_input = FrameInput{
        .frame = .{
            .bytes = @ptrCast(&live_pixels),
            .width = 2,
            .height = 2,
            .pitch = 2 * @sizeOf(u16),
            .bytes_per_pixel = 2,
            .format = .rgb565,
        },
        .back = 0,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 2,
        .draw_h = 2,
        .safe_w = 2,
        .safe_h = 2,
    };
    const retained_input = FrameInput{
        .frame = .{
            .bytes = @ptrCast(&retained_pixels),
            .width = 2,
            .height = 2,
            .pitch = 3 * @sizeOf(u16),
            .bytes_per_pixel = 2,
            .format = .rgb565,
        },
        .back = 1,
        .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 2,
        .draw_h = 2,
        .safe_w = 2,
        .safe_h = 2,
    };
    const staging_len = @as(usize, device.config.screen_width) * device.config.screen_height;
    const live_staging = try std.testing.allocator.alloc(u32, staging_len);
    defer std.testing.allocator.free(live_staging);
    const settings_staging = try std.testing.allocator.alloc(u32, staging_len);
    defer std.testing.allocator.free(settings_staging);
    @memset(live_staging, 0xdeadbeef);
    @memset(settings_staging, 0xdeadbeef);
    const col_lut_rev = [_]u32{ 0, 1 };
    const row_lut = [_]u32{ 0, 1 };
    try std.testing.expect(stageNeonCoreFrame(live_staging, .{
        .frame = live_input.frame,
        .format = live_input.format,
        .destination_stride = device.config.screen_width,
        .draw_w = live_input.draw_w,
        .draw_h = live_input.draw_h,
        .x_offset = live_input.x_offset,
        .y_offset = live_input.y_offset,
        .col_lut = &col_lut_rev,
        .row_lut = &row_lut,
    }));
    try std.testing.expect(stageNeonCoreFrame(settings_staging, .{
        .frame = retained_input.frame,
        .format = retained_input.format,
        .destination_stride = device.config.screen_width,
        .draw_w = retained_input.draw_w,
        .draw_h = retained_input.draw_h,
        .x_offset = retained_input.x_offset,
        .y_offset = retained_input.y_offset,
        .col_lut = &col_lut_rev,
        .row_lut = &row_lut,
    }));
    try std.testing.expectEqual(@as(u32, 0xff000000), live_staging[staging_len - 1]);
    try std.testing.expectEqual(@as(u32, 0xff000000), settings_staging[staging_len - 1]);
    try std.testing.expectEqualSlices(u32, live_staging, settings_staging);
}

test "screenshot ownership is claimed once at the frame boundary" {
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();

    try std.testing.expect(claimScreenshotAtFrameBoundary());
    try std.testing.expect(!claimScreenshotAtFrameBoundary());
    dev_screenshot.restoreClaim();
    try std.testing.expect(dev_screenshot.pending());
}

test "job replacement restores its screenshot claim" {
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());

    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = buf_size,
        .hw_callback_capture_screenshot = true,
    };
    restoreScreenshotClaim(&job);

    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!job.hw_callback_capture_screenshot);
}

test "frame boundary rejects a presenter disabled while waiting" {
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    defer subject.TestAccess.presenter_active.*.store(old_active, .release);

    subject.TestAccess.presenter_active.*.store(true, .release);
    try std.testing.expect(presenterStillActive());
    subject.TestAccess.presenter_active.*.store(false, .release);
    try std.testing.expect(!presenterStillActive());
}

/// Checks that `physical`, rows of `line_length` bytes, holds the upright `logical` page in panel order.
fn expectPanelOrderRow(logical: []const u8, logical_row: usize, physical: []const u8, line_length: usize) !void {
    const width = device.config.screen_width;
    const height = device.config.screen_height;
    for (0..width) |x| {
        const p = device.panel_order.point(device.config.panel_orientation, @intCast(x), @intCast(logical_row), width, height);
        const want = std.mem.readInt(u32, logical[(logical_row * width + x) * 4 ..][0..4], .little);
        const got = std.mem.readInt(u32, physical[@as(usize, p.y) * line_length + @as(usize, p.x) * 4 ..][0..4], .little);
        try std.testing.expectEqual(want, got);
    }
}

test "failed hardware submission presents the recovered frame" {
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    const old_fb_fd = framebuffer.fb_fd;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    const old_yres = framebuffer.db_var_info.yres;
    const old_yres_virtual = framebuffer.db_var_info.yres_virtual;
    const old_db_page = framebuffer.db_page;
    defer {
        subject.TestAccess.presenter_active.*.store(old_active, .release);
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info.yres = old_yres;
        framebuffer.db_var_info.yres_virtual = old_yres_virtual;
        framebuffer.db_page = old_db_page;
    }

    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    const staged = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(staged);
    @memset(mapped, 0x5a);
    @memset(staged, 0x3c);
    staged[0] = 0x33;
    staged[1] = 0x22;
    staged[2] = 0x11;
    staged[3] = 0xff;
    framebuffer.fb_fd = 0;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = mapped.len;
    framebuffer.fb_line_length = device.config.screen_width * device.config.bytes_per_pixel;
    framebuffer.db_var_info.yres = device.config.screen_height;
    framebuffer.db_var_info.yres_virtual = device.config.screen_height;
    framebuffer.db_page = 1;
    subject.TestAccess.presenter_active.*.store(true, .release);
    @memcpy(framebuffer.pixel_bufs[1][0..], staged);
    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .hw_callback_page = 1,
    };

    try std.testing.expect(finishFailedFrame(&failed_job, true));

    // The worker only records the failure; display state stays untouched until the main thread settles.
    try std.testing.expect(!subject.TestAccess.presenter_active.*.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), framebuffer.db_page);
    try std.testing.expectEqual(@as(u8, 0x5a), mapped[0]);
    subject.TestAccess.settleDeferredPresentFailure();
    try std.testing.expectEqual(@as(u32, 0), framebuffer.db_page);
    try std.testing.expectEqualSlices(u8, staged, framebuffer.pixel_bufs[1][0..]);
    // The recovered page is upright; presenting it turns it once for the panel.
    for (0..device.config.screen_height) |row| try expectPanelOrderRow(staged, row, mapped, device.config.screen_width * 4);
}
const SettleFixture = struct {
    old_active: bool,
    old_fb_fd: i32,
    old_mmap_ptr: ?[*]u8,
    old_mmap_size: usize,
    old_mmap_page_stride: usize,
    old_line_length: u32,
    old_yres: u32,
    old_yres_virtual: u32,
    old_db_page: u32,
    old_db_enabled: bool,
    mapped: []u8,

    fn begin() !SettleFixture {
        const self = SettleFixture{
            .old_active = subject.TestAccess.presenter_active.*.load(.acquire),
            .old_fb_fd = framebuffer.fb_fd,
            .old_mmap_ptr = framebuffer.mmap_ptr,
            .old_mmap_size = framebuffer.mmap_size,
            .old_mmap_page_stride = framebuffer.mmap_page_stride,
            .old_line_length = framebuffer.fb_line_length,
            .old_yres = framebuffer.db_var_info.yres,
            .old_yres_virtual = framebuffer.db_var_info.yres_virtual,
            .old_db_page = framebuffer.db_page,
            .old_db_enabled = framebuffer.db_enabled,
            .mapped = try std.testing.allocator.alloc(u8, buf_size),
        };
        @memset(self.mapped, 0x5a);
        framebuffer.fb_fd = 0;
        framebuffer.mmap_ptr = self.mapped.ptr;
        framebuffer.mmap_size = self.mapped.len;
        framebuffer.mmap_page_stride = self.mapped.len;
        framebuffer.fb_line_length = device.config.screen_width * device.config.bytes_per_pixel;
        framebuffer.db_var_info.yres = device.config.screen_height;
        framebuffer.db_var_info.yres_virtual = device.config.screen_height;
        framebuffer.db_page = 1;
        subject.TestAccess.presenter_active.*.store(true, .release);
        dev_screenshot.complete();
        return self;
    }

    fn end(self: SettleFixture) void {
        subject.TestAccess.settleDeferredPresentFailure();
        dev_screenshot.complete();
        dev_screenshot.completeClaim();
        subject.TestAccess.presenter_active.*.store(self.old_active, .release);
        framebuffer.fb_fd = self.old_fb_fd;
        framebuffer.mmap_ptr = self.old_mmap_ptr;
        framebuffer.mmap_size = self.old_mmap_size;
        framebuffer.mmap_page_stride = self.old_mmap_page_stride;
        framebuffer.fb_line_length = self.old_line_length;
        framebuffer.db_var_info.yres = self.old_yres;
        framebuffer.db_var_info.yres_virtual = self.old_yres_virtual;
        framebuffer.db_page = self.old_db_page;
        framebuffer.db_enabled = self.old_db_enabled;
        std.testing.allocator.free(self.mapped);
    }
};

/// Proves no screenshot claim is held by requesting once more and claiming it.
fn expectNoHeldClaim() !void {
    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());
    dev_screenshot.completeClaim();
}

test "settle presents a recorded failure exactly once" {
    const fixture = try SettleFixture.begin();
    defer fixture.end();
    @memset(framebuffer.pixel_bufs[1][0..], 0x11);
    var failed_job = fb_mod.BlitJob{ .ptr = &framebuffer.pixel_bufs[1], .len = buf_size, .hw_callback_page = 1 };
    try std.testing.expect(finishFailedFrame(&failed_job, true));
    try std.testing.expectEqual(@as(u8, 0x5a), fixture.mapped[0]);
    try std.testing.expectEqual(@as(u32, 1), framebuffer.db_page);

    subject.TestAccess.settleDeferredPresentFailure();
    try std.testing.expectEqual(@as(u8, 0x11), fixture.mapped[0]);
    try std.testing.expectEqual(@as(u32, 0), framebuffer.db_page);

    @memset(fixture.mapped, 0x5a);
    framebuffer.db_page = 1;
    subject.TestAccess.settleDeferredPresentFailure();
    try std.testing.expectEqual(@as(u8, 0x5a), fixture.mapped[0]);
    try std.testing.expectEqual(@as(u32, 1), framebuffer.db_page);
}

test "settle restores and consumes the screenshot claim once" {
    const fixture = try SettleFixture.begin();
    defer fixture.end();
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());
    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .hw_callback_page = 1,
        .hw_callback_capture_screenshot = true,
    };
    try std.testing.expect(finishFailedFrame(&failed_job, true));
    try std.testing.expect(!failed_job.hw_callback_capture_screenshot);
    // The claim stays held until the main thread settles.
    try std.testing.expect(!claimScreenshotAtFrameBoundary());

    subject.TestAccess.settleDeferredPresentFailure();
    // Capture either completed or restored the request; the claim is never left held.
    if (dev_screenshot.pending()) {
        try std.testing.expect(claimScreenshotAtFrameBoundary());
        dev_screenshot.completeClaim();
    }
    try expectNoHeldClaim();
}

test "racing failures merge to the newest page and keep the screenshot flag" {
    const fixture = try SettleFixture.begin();
    defer fixture.end();
    @memset(framebuffer.pixel_bufs[1][0..], 0x11);
    @memset(framebuffer.pixel_bufs[2][0..], 0x22);
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());
    var first = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .hw_callback_page = 1,
        .hw_callback_capture_screenshot = true,
    };
    var second = fb_mod.BlitJob{ .ptr = &framebuffer.pixel_bufs[2], .len = buf_size, .hw_callback_page = 2 };
    try std.testing.expect(finishFailedFrame(&first, true));
    try std.testing.expect(finishFailedFrame(&second, true));

    subject.TestAccess.settleDeferredPresentFailure();
    try std.testing.expectEqual(@as(u8, 0x22), fixture.mapped[0]);
    // The OR'd flag made settle handle the claim, so none remains held.
    if (dev_screenshot.pending()) {
        try std.testing.expect(claimScreenshotAtFrameBoundary());
        dev_screenshot.completeClaim();
    }
    try expectNoHeldClaim();
}

test "teardown settles a pending failure and leaves no held claim" {
    const fixture = try SettleFixture.begin();
    defer fixture.end();
    framebuffer.db_enabled = true;
    @memset(framebuffer.pixel_bufs[1][0..], 0x33);
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());
    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .hw_callback_page = 1,
        .hw_callback_capture_screenshot = true,
    };
    try std.testing.expect(finishFailedFrame(&failed_job, true));

    subject.TestAccess.stopMmaWorker();
    try std.testing.expect(!framebuffer.db_enabled);
    try std.testing.expectEqual(@as(u8, 0x33), fixture.mapped[0]);
    if (dev_screenshot.pending()) {
        try std.testing.expect(claimScreenshotAtFrameBoundary());
        dev_screenshot.completeClaim();
    }
    try expectNoHeldClaim();
    // The record is gone, so a later settle must not present again.
    @memset(fixture.mapped, 0x5a);
    subject.TestAccess.settleDeferredPresentFailure();
    try std.testing.expectEqual(@as(u8, 0x5a), fixture.mapped[0]);
}

test "failed frame recovery restores its claimed screenshot request" {
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    defer subject.TestAccess.presenter_active.*.store(old_active, .release);
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());

    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .hw_callback_page = 1,
        .hw_callback_capture_screenshot = true,
    };
    try std.testing.expect(!finishFailedFrame(&failed_job, false));

    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!failed_job.hw_callback_capture_screenshot);
}

test "a failed submission without staged pixels restores its screenshot claim" {
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    defer subject.TestAccess.presenter_active.*.store(old_active, .release);
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimScreenshotAtFrameBoundary());
    subject.TestAccess.presenter_active.*.store(true, .release);

    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .hw_callback_page = 1,
        .hw_callback_capture_screenshot = true,
    };
    handlePresentFailure(@ptrCast(&failed_job));

    try std.testing.expect(!subject.TestAccess.presenter_active.*.load(.acquire));
    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!failed_job.hw_callback_capture_screenshot);
}
test "settings fallback rejects a retained span larger than its buffer" {
    const old_scale = scale_state.*;
    const old_snapshot_state = osd_state.raw_snapshot_state;
    const old_raw_core_w = osd_state.raw_core_w;
    const old_raw_core_h = osd_state.raw_core_h;
    const old_raw_core_format = osd_state.raw_core_format;
    const old_raw_core_pitch = osd_state.raw_core_pitch;
    defer {
        scale_state.* = old_scale;
        osd_state.raw_snapshot_state = old_snapshot_state;
        osd_state.raw_core_w = old_raw_core_w;
        osd_state.raw_core_h = old_raw_core_h;
        osd_state.raw_core_format = old_raw_core_format;
        osd_state.raw_core_pitch = old_raw_core_pitch;
    }

    @memset(&framebuffer.pixel_bufs[0], 0xa5);
    scale_state.scale_ready = true;
    scale_state.scale_draw_w = 1;
    scale_state.scale_draw_h = 1;
    scale_state.scale_x_off = 0;
    scale_state.scale_y_off = 0;
    scale_state.col_lut_rev[0] = 0;
    scale_state.row_lut[0] = 0;
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_w = 1;
    osd_state.raw_core_h = 2;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = osd_state.raw_core_buf.len;

    compositeAndSubmitSettingsFrame();

    try std.testing.expectEqual(@as(u8, 0xa5), framebuffer.pixel_bufs[0][0]);
}

test "direct software presentation preserves padded framebuffer rows and accepts descriptor zero" {
    const old_fb_fd = framebuffer.fb_fd;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    const old_yres = framebuffer.db_var_info.yres;
    const old_yres_virtual = framebuffer.db_var_info.yres_virtual;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info.yres = old_yres;
        framebuffer.db_var_info.yres_virtual = old_yres_virtual;
    }

    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = row_bytes + 8;
    const mapped = try std.testing.allocator.alloc(u8, line_length * device.config.screen_height);
    defer std.testing.allocator.free(mapped);
    @memset(mapped, 0xa5);
    @memset(&framebuffer.pixel_bufs[0], 0);
    framebuffer.pixel_bufs[0][0] = 0x01;
    framebuffer.pixel_bufs[0][1] = 0x02;
    framebuffer.pixel_bufs[0][2] = 0x03;
    framebuffer.pixel_bufs[0][3] = 0xff;
    const last_source = (device.config.screen_height - 1) * row_bytes;
    framebuffer.pixel_bufs[0][last_source + 0] = 0x04;
    framebuffer.pixel_bufs[0][last_source + 1] = 0x05;
    framebuffer.pixel_bufs[0][last_source + 2] = 0x06;
    framebuffer.pixel_bufs[0][last_source + 3] = 0xff;
    framebuffer.fb_fd = 0;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = mapped.len;
    framebuffer.fb_line_length = @intCast(line_length);
    framebuffer.db_var_info.yres = device.config.screen_height;
    framebuffer.db_var_info.yres_virtual = device.config.screen_height;

    presentSoftwareBuffer(0);

    const last_mapped = (device.config.screen_height - 1) * line_length;
    try expectPanelOrderRow(framebuffer.pixel_bufs[0][0..], 0, mapped, line_length);
    try expectPanelOrderRow(framebuffer.pixel_bufs[0][0..], device.config.screen_height - 1, mapped, line_length);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xa5} ** 8), mapped[row_bytes..][0..8]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xa5} ** 8), mapped[last_mapped + row_bytes ..][0..8]);

    if (comptime builtin.os.tag == .linux) {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var file = try tmp.dir.createFile(std.testing.io, "fb", .{ .read = true });
        defer file.close(std.testing.io);
        try file.setLength(std.testing.io, line_length * device.config.screen_height);
        framebuffer.fb_fd = @intCast(file.handle);
        framebuffer.mmap_ptr = null;
        presentSoftwareBuffer(0);

        const written = try std.testing.allocator.alloc(u8, line_length * device.config.screen_height);
        defer std.testing.allocator.free(written);
        const read_result = linux.pread(framebuffer.fb_fd, written.ptr, written.len, 0);
        try std.testing.expectEqual(@as(isize, @intCast(written.len)), @as(isize, @bitCast(read_result)));
        try expectPanelOrderRow(framebuffer.pixel_bufs[0][0..], 0, written, line_length);
        try expectPanelOrderRow(framebuffer.pixel_bufs[0][0..], device.config.screen_height - 1, written, line_length);
    }
}

test "reset clears scaler timing counters" {
    const old_scale_ns_total = (&subject.TestAccess.perf.scale_ns_total).*;
    const old_scale_frames = (&subject.TestAccess.perf.scale_frames).*;
    defer {
        (&subject.TestAccess.perf.scale_ns_total).* = old_scale_ns_total;
        (&subject.TestAccess.perf.scale_frames).* = old_scale_frames;
    }

    (&subject.TestAccess.perf.scale_ns_total).* = 123;
    (&subject.TestAccess.perf.scale_frames).* = 7;
    resetState();

    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.scale_ns_total).*);
    try std.testing.expectEqual(@as(u32, 0), (&subject.TestAccess.perf.scale_frames).*);
}

test "reset clears raw capture and submission timing counters" {
    const old_raw_capture_ns_total = (&subject.TestAccess.perf.raw_capture_ns_total).*;
    const old_submission_ns_total = (&subject.TestAccess.perf.submission_ns_total).*;
    defer {
        (&subject.TestAccess.perf.raw_capture_ns_total).* = old_raw_capture_ns_total;
        (&subject.TestAccess.perf.submission_ns_total).* = old_submission_ns_total;
    }

    (&subject.TestAccess.perf.raw_capture_ns_total).* = 1;
    (&subject.TestAccess.perf.submission_ns_total).* = 2;
    resetState();

    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_count).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.submission_ns_total).*);
}

test "reset clears raw snapshot counters" {
    const old_raw_capture_count = (&subject.TestAccess.perf.raw_capture_count).*;
    const old_raw_capture_ns_total = (&subject.TestAccess.perf.raw_capture_ns_total).*;
    const old_raw_capture_lifetime = subject.TestAccess.raw_capture_lifetime.*;
    defer {
        (&subject.TestAccess.perf.raw_capture_count).* = old_raw_capture_count;
        (&subject.TestAccess.perf.raw_capture_ns_total).* = old_raw_capture_ns_total;
        subject.TestAccess.raw_capture_lifetime.* = old_raw_capture_lifetime;
    }

    (&subject.TestAccess.perf.raw_capture_count).* = 3;
    (&subject.TestAccess.perf.raw_capture_ns_total).* = 7;
    subject.TestAccess.raw_capture_lifetime.* = .{ .count = 8, .total_ns = 20 };
    resetState();

    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_count).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_ns_total).*);
    try std.testing.expectEqual(RawCaptureStats{ .count = 0, .total_ns = 0 }, rawCaptureStats());
}

test "stage timing is disabled by default without extra callback clocks" {
    const old_blit_stage_timing_enabled = (&subject.TestAccess.perf.blit_stage_timing_enabled).*;
    const old_test_now_ns = subject.TestAccess.test_now_ns.*;
    const old_test_now_ns_calls = subject.TestAccess.test_now_ns_calls.*;
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_pixel_format = libretro.env_state.pixel_format;
    const old_skip_frame = (&subject.TestAccess.flags.skip_frame).*;
    const old_ff_suppress_present = (&subject.TestAccess.flags.ff_suppress_present).*;
    const old_ff_active = ff.ff_active;
    defer osd.resetState();
    defer {
        (&subject.TestAccess.perf.blit_stage_timing_enabled).* = old_blit_stage_timing_enabled;
        subject.TestAccess.test_now_ns.* = old_test_now_ns;
        subject.TestAccess.test_now_ns_calls.* = old_test_now_ns_calls;
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.mmap_ptr = old_mmap_ptr;
        libretro.env_state.pixel_format = old_pixel_format;
        (&subject.TestAccess.flags.skip_frame).* = old_skip_frame;
        (&subject.TestAccess.flags.ff_suppress_present).* = old_ff_suppress_present;
        ff.ff_active = old_ff_active;
    }

    try std.testing.expect(!(&subject.TestAccess.perf.blit_stage_timing_enabled).*);
    subject.TestAccess.test_now_ns.* = 0;
    subject.TestAccess.test_now_ns_calls.* = 0;
    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.mmap_ptr = mapped.ptr;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    (&subject.TestAccess.flags.skip_frame).* = false;
    (&subject.TestAccess.flags.ff_suppress_present).* = false;
    ff.ff_active = false;
    osd.get().active_osd = .none;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u32, 2), subject.TestAccess.test_now_ns_calls.*);
}

test "enabled stage timing accumulates every callback stage" {
    const timestamps = [_]u64{ 0, 10, 20, 30, 50, 60, 90, 100, 140, 150, 200, 210, 270, 280 };
    const old_blit_stage_timing_enabled = (&subject.TestAccess.perf.blit_stage_timing_enabled).*;
    const old_test_now_ns = subject.TestAccess.test_now_ns.*;
    const old_test_now_ns_calls = subject.TestAccess.test_now_ns_calls.*;
    const old_test_now_ns_sequence = subject.TestAccess.test_now_ns_sequence.*;
    const old_test_now_ns_sequence_index = subject.TestAccess.test_now_ns_sequence_index.*;
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_pixel_format = libretro.env_state.pixel_format;
    const old_skip_frame = (&subject.TestAccess.flags.skip_frame).*;
    const old_ff_suppress_present = (&subject.TestAccess.flags.ff_suppress_present).*;
    const old_ff_active = ff.ff_active;
    const old_blit_ns_total = (&subject.TestAccess.perf.blit_ns_total).*;
    const old_blit_frames = (&subject.TestAccess.perf.blit_frames).*;
    const old_scale_ns_total = (&subject.TestAccess.perf.scale_ns_total).*;
    const old_scale_frames = (&subject.TestAccess.perf.scale_frames).*;
    const old_raw_capture_ns_total = (&subject.TestAccess.perf.raw_capture_ns_total).*;
    const old_submission_ns_total = (&subject.TestAccess.perf.submission_ns_total).*;
    defer osd.resetState();
    defer {
        (&subject.TestAccess.perf.blit_stage_timing_enabled).* = old_blit_stage_timing_enabled;
        subject.TestAccess.test_now_ns.* = old_test_now_ns;
        subject.TestAccess.test_now_ns_calls.* = old_test_now_ns_calls;
        subject.TestAccess.test_now_ns_sequence.* = old_test_now_ns_sequence;
        subject.TestAccess.test_now_ns_sequence_index.* = old_test_now_ns_sequence_index;
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.mmap_ptr = old_mmap_ptr;
        libretro.env_state.pixel_format = old_pixel_format;
        (&subject.TestAccess.flags.skip_frame).* = old_skip_frame;
        (&subject.TestAccess.flags.ff_suppress_present).* = old_ff_suppress_present;
        ff.ff_active = old_ff_active;
        (&subject.TestAccess.perf.blit_ns_total).* = old_blit_ns_total;
        (&subject.TestAccess.perf.blit_frames).* = old_blit_frames;
        (&subject.TestAccess.perf.scale_ns_total).* = old_scale_ns_total;
        (&subject.TestAccess.perf.scale_frames).* = old_scale_frames;
        (&subject.TestAccess.perf.raw_capture_ns_total).* = old_raw_capture_ns_total;
        (&subject.TestAccess.perf.submission_ns_total).* = old_submission_ns_total;
    }

    (&subject.TestAccess.perf.blit_stage_timing_enabled).* = true;
    subject.TestAccess.test_now_ns.* = null;
    subject.TestAccess.test_now_ns_calls.* = 0;
    subject.TestAccess.test_now_ns_sequence.* = &timestamps;
    subject.TestAccess.test_now_ns_sequence_index.* = 0;
    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.mmap_ptr = mapped.ptr;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    (&subject.TestAccess.flags.skip_frame).* = false;
    (&subject.TestAccess.flags.ff_suppress_present).* = false;
    ff.ff_active = false;
    osd.get().active_osd = .none;
    (&subject.TestAccess.perf.blit_ns_total).* = 0;
    (&subject.TestAccess.perf.blit_frames).* = 0;
    (&subject.TestAccess.perf.scale_ns_total).* = 0;
    (&subject.TestAccess.perf.scale_frames).* = 0;
    (&subject.TestAccess.perf.raw_capture_ns_total).* = 0;
    (&subject.TestAccess.perf.submission_ns_total).* = 0;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u64, 10), (&subject.TestAccess.perf.blit_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.scale_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_count).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.submission_ns_total).*);
    try std.testing.expectEqual(@as(u32, 1), (&subject.TestAccess.perf.blit_frames).*);
    try std.testing.expectEqual(@as(u32, 0), (&subject.TestAccess.perf.scale_frames).*);
    try std.testing.expectEqual(@as(u32, 2), subject.TestAccess.test_now_ns_calls.*);
}

test "profiled frame log appends retained timing averages" {
    var buffer: [512]u8 = undefined;
    const line = formatFramePerformanceLog(&buffer, .{
        .avg_us = 1,
        .max_us = 2,
        .budget_us = 3,
        .over_budget = 4,
        .skip_frames = 5,
        .blit_avg_us = 6,
        .scale_avg_us = 7,
        .pan_avg_us = 8,
        .pan_frames = 9,
        .period_avg_us = 10,
        .profile_enabled = true,
        .raw_captures = 17,
        .raw_capture_avg_us = 11,
        .submission_avg_us = 12,
    });

    try std.testing.expectEqualStrings("frame: avg_us=1 max_us=2 budget_us=3 over_budget=4/600 skip_frames=5/600 blit_avg_us=6 scale_avg_us=7 pan_avg_us=8 pan_frames=9 period_avg_us=10 raw_captures=17 raw_capture_avg_us=11 submission_avg_us=12 gpu_avg_us=0 flip_avg_us=0 lease_avg_us=0", line);
}

test "unprofiled frame log reports raw capture counters" {
    var buffer: [512]u8 = undefined;
    const line = formatFramePerformanceLog(&buffer, .{
        .avg_us = 1,
        .max_us = 2,
        .budget_us = 3,
        .over_budget = 4,
        .skip_frames = 5,
        .blit_avg_us = 6,
        .scale_avg_us = 7,
        .pan_avg_us = 8,
        .pan_frames = 9,
        .period_avg_us = 10,
        .profile_enabled = false,
        .raw_captures = 0,
        .raw_capture_avg_us = 0,
    });

    try std.testing.expect(std.mem.endsWith(u8, line, "raw_captures=0 raw_capture_avg_us=0 gpu_avg_us=0 flip_avg_us=0 lease_avg_us=0"));
}

test "frame performance log reports gpu flip and lease averages" {
    var buffer: [512]u8 = undefined;
    const fields: subject.FramePerformanceLog = .{
        .avg_us = 1,
        .max_us = 2,
        .budget_us = 3,
        .over_budget = 4,
        .skip_frames = 5,
        .blit_avg_us = 6,
        .scale_avg_us = 7,
        .pan_avg_us = 8,
        .pan_frames = 9,
        .period_avg_us = 10,
        .profile_enabled = false,
        .gpu_avg_us = 9200,
        .flip_avg_us = 8600,
        .lease_avg_us = 5000,
    };
    const line = formatFramePerformanceLog(&buffer, fields);
    try std.testing.expect(std.mem.endsWith(u8, line, "gpu_avg_us=9200 flip_avg_us=8600 lease_avg_us=5000"));
    var profiled = fields;
    profiled.profile_enabled = true;
    const profiled_line = formatFramePerformanceLog(&buffer, profiled);
    try std.testing.expect(std.mem.endsWith(u8, profiled_line, "gpu_avg_us=9200 flip_avg_us=8600 lease_avg_us=5000"));
}

test "settings software fallback consumes pending development screenshots" {
    const old_io = framebuffer.g_io;
    const old_allocator = framebuffer.g_allocator;
    defer osd.resetState();
    defer {
        framebuffer.g_io = old_io;
        framebuffer.g_allocator = old_allocator;
    }

    resetState();
    ff.resetState();
    defer {
        resetState();
        ff.resetState();
        dev_screenshot.complete();
    }

    framebuffer.g_io = std.testing.io;
    framebuffer.g_allocator = std.testing.allocator;
    osd.get().active_osd = .settings;
    osd.get().anim_state = .held_visible;
    osd.get().anim_t = 1.0;
    if (!osd.get().settings_card_tile_ready) {
        @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0x10, .g = 0x20, .r = 0x30, .a = 0xff });
        osd.get().settings_card_tile_ready = true;
    }

    dev_screenshot.request();
    compositeAndSubmitSettingsFrame();

    try std.testing.expect(dev_screenshot.pending());
}

test "signal shutdown records video lifecycle and preserves the CRT direct path" {
    const Event = enum { stop_worker, core_teardown, save_core_frame, render_crt_shutdown, release_buffers };
    const Spy = struct {
        var events: [8]Event = undefined;
        var event_count: usize = 0;
        var video_refresh_calls: usize = 0;
        var hardware_frame_calls: usize = 0;

        /// Clears recorded shutdown events and presentation call counts.
        pub fn reset() void {
            event_count = 0;
            video_refresh_calls = 0;
            hardware_frame_calls = 0;
        }

        /// Appends one observed lifecycle event.
        pub fn record(event: Event) void {
            events[event_count] = event;
            event_count += 1;
        }

        /// Records shutdown stopping or drains the test worker before capture.
        pub fn stopMmaWorker() void {
            record(.stop_worker);
        }

        /// Observes save-state capture at the shutdown boundary.
        pub fn saveSaveStateFrame(_: [:0]const u8) void {
            record(.save_core_frame);
        }

        /// Leaves screenshot removal inert for this lifecycle test.
        pub fn removeScreenshot(_: [:0]const u8) void {}

        /// Records or suppresses CRT rendering for this lifecycle test.
        pub fn renderCrtShutdown() void {
            record(.render_crt_shutdown);
        }

        /// Records or suppresses buffer release for this lifecycle test.
        pub fn releaseMmaBuffers() void {
            record(.release_buffers);
        }

        /// Counts unexpected callback presentation during shutdown.
        pub fn videoRefreshCallback() void {
            video_refresh_calls += 1;
        }

        /// Counts unexpected hardware plan construction during shutdown.
        pub fn tryBeginHardwareFrame() void {
            hardware_frame_calls += 1;
        }
    };
    const Middle = struct {
        /// Performs the scripted core teardown step.
        pub fn run(_: *@This()) void {
            Spy.record(.core_teardown);
        }

        /// Reports that the scripted core state is already saved.
        pub fn stateSaved(_: *const @This()) bool {
            return true;
        }
    };

    Spy.reset();
    var middle = Middle{};
    shutdown_lifecycle.runShutdownVideoLifecycle(Spy, false, true, "shutdown.screenshot", &middle);

    try std.testing.expectEqual(@as(usize, 5), Spy.event_count);
    try std.testing.expectEqualSlices(Event, &[_]Event{
        .stop_worker,
        .core_teardown,
        .save_core_frame,
        .render_crt_shutdown,
        .release_buffers,
    }, Spy.events[0..Spy.event_count]);
    try std.testing.expectEqual(@as(usize, 0), Spy.video_refresh_calls);
    try std.testing.expectEqual(@as(usize, 0), Spy.hardware_frame_calls);
}

test "shutdown screenshot boundary observes drained worker output" {
    const Worker = struct {
        var blit: fb_mod.BlitThread = .{};
        var first_started = std.atomic.Value(bool).init(false);
        var first_release = std.atomic.Value(bool).init(false);
        var queued_submits: u32 = 0;
        var frame_save_saw_queued_frame: bool = false;

        fn firstPlan(_: *anyopaque, _: u64) callconv(.c) i32 {
            first_started.store(true, .release);
            while (!first_release.load(.acquire)) std.atomic.spinLoopHint();
            return 0;
        }

        fn queuedPlan(_: *anyopaque, _: u64) callconv(.c) i32 {
            queued_submits += 1;
            return 0;
        }

        /// Records shutdown stopping or drains the test worker before capture.
        pub fn stopMmaWorker() void {
            first_release.store(true, .release);
            blit.stop();
        }

        /// Observes save-state capture at the shutdown boundary.
        pub fn saveSaveStateFrame(_: [:0]const u8) void {
            frame_save_saw_queued_frame = queued_submits == 1;
        }
        /// Leaves screenshot removal inert for this lifecycle test.
        pub fn removeScreenshot(_: [:0]const u8) void {}

        /// Records or suppresses CRT rendering for this lifecycle test.
        pub fn renderCrtShutdown() void {}
        /// Records or suppresses buffer release for this lifecycle test.
        pub fn releaseMmaBuffers() void {}
    };
    const Middle = struct {
        /// Performs the scripted core teardown step.
        pub fn run(_: *@This()) void {}

        /// Reports that the scripted core state is already saved.
        pub fn stateSaved(_: *const @This()) bool {
            return true;
        }
    };

    Worker.first_started.store(false, .release);
    Worker.first_release.store(false, .release);
    Worker.queued_submits = 0;
    Worker.frame_save_saw_queued_frame = false;
    defer {
        Worker.first_release.store(true, .release);
        Worker.blit.stop();
    }

    var info: fb_mod.FbVarScreenInfo = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = 1;
    try std.testing.expect(Worker.blit.start(-1, info, std.testing.io));
    Worker.blit.submit(0, .{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = 1,
        .hw_submit_plan = Worker.firstPlan,
        .hw_context = @ptrCast(&Worker.first_started),
    });
    while (!Worker.first_started.load(.acquire)) std.atomic.spinLoopHint();
    Worker.blit.submit(1, .{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = 1,
        .hw_submit_plan = Worker.queuedPlan,
        .hw_context = @ptrCast(&Worker.queued_submits),
    });

    var middle = Middle{};
    shutdown_lifecycle.runShutdownVideoLifecycle(Worker, true, false, "shutdown.screenshot", &middle);

    try std.testing.expect(Worker.frame_save_saw_queued_frame);
}

test "CRT shutdown source prefers the displayed mapped page" {
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_db_page = framebuffer.db_page;
    const old_active_pages = framebuffer.active_pages;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    const old_var_info = framebuffer.db_var_info;
    const old_now_ns = subject.TestAccess.test_now_ns.*;
    const old_now_ns_sequence = subject.TestAccess.test_now_ns_sequence.*;
    const old_now_ns_sequence_index = subject.TestAccess.test_now_ns_sequence_index.*;
    defer {
        subject.TestAccess.presenter_active.*.store(old_active, .release);
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.db_page = old_db_page;
        framebuffer.active_pages = old_active_pages;
        framebuffer.mmap_ptr = old_mmap_ptr;
        framebuffer.mmap_size = old_mmap_size;
        framebuffer.mmap_page_stride = old_mmap_page_stride;
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info = old_var_info;
        subject.TestAccess.test_now_ns.* = old_now_ns;
        subject.TestAccess.test_now_ns_sequence.* = old_now_ns_sequence;
        subject.TestAccess.test_now_ns_sequence_index.* = old_now_ns_sequence_index;
    }

    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = row_bytes + 8;
    const page_stride = line_length * device.config.screen_height + 32;
    const mapped = try std.testing.allocator.alloc(u8, page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    @memset(mapped, 0xa5);
    @memset(&framebuffer.pixel_bufs[1], 0x11);

    const displayed_page_offset = page_stride;
    const displayed_first = displayed_page_offset;
    const displayed_last = displayed_page_offset + (device.config.screen_height - 1) * line_length;
    mapped[displayed_first + 0] = 0x10;
    mapped[displayed_first + 1] = 0x20;
    mapped[displayed_first + 2] = 0x30;
    mapped[displayed_first + 3] = 0xff;
    mapped[displayed_last + 0] = 0x40;
    mapped[displayed_last + 1] = 0x50;
    mapped[displayed_last + 2] = 0x60;
    mapped[displayed_last + 3] = 0xff;

    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.db_page = 1;
    framebuffer.active_pages = NUM_PAGES;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;
    framebuffer.fb_line_length = @intCast(line_length);
    framebuffer.db_var_info.yres = device.config.screen_height;
    framebuffer.db_var_info.yres_virtual = device.config.screen_height;
    subject.TestAccess.presenter_active.*.store(false, .release);
    subject.TestAccess.test_now_ns_sequence.* = &[_]u64{ 0, 300_000_000, 300_000_000, 500_000_000 };
    subject.TestAccess.test_now_ns_sequence_index.* = 0;

    renderCrtShutdown();

    // The animation source is the displayed page read back upright.
    try expectPanelOrderRow(framebuffer.anim_source[0..], 0, mapped[displayed_page_offset..], line_length);
    try expectPanelOrderRow(framebuffer.anim_source[0..], device.config.screen_height - 1, mapped[displayed_page_offset..], line_length);
}

test "hardware bilinear staging preserves native pixels without calling the CPU scaler" {
    const pixels = [_]u32{ 0x00112233, 0x00445566 };
    var staging: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    const input = FrameInput{ .frame = .{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 }, .back = 0, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .x_offset = 0, .y_offset = 0, .draw_w = 3, .draw_h = 1, .safe_w = 3, .safe_h = 1, .filter = .bilinear };
    const staged = subject.TestAccess.request_types.StagedImage{ .width = 2, .height = 1, .stride_bytes = device.config.screen_width * 4 };
    try std.testing.expect(stageCoreFrame(&staging, input, false, staged, rejectCpuScaling));
    try std.testing.expectEqualSlices(u32, &.{ 0xff112233, 0xff445566 }, staging[0..2]);
}

test "hardware sharp bilinear stages integer pixels without calling the CPU scaler" {
    const pixels = [_]u32{ 0x00112233, 0x00445566 };
    var staging: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    const input = FrameInput{ .frame = .{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 }, .back = 0, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .x_offset = 0, .y_offset = 0, .draw_w = 5, .draw_h = 1, .safe_w = 5, .safe_h = 1, .filter = .sharp_bilinear };
    const staged = subject.TestAccess.request_types.StagedImage{ .width = 4, .height = 1, .stride_bytes = device.config.screen_width * 4 };
    try std.testing.expect(stageCoreFrame(&staging, input, false, staged, rejectCpuScaling));
    try std.testing.expectEqualSlices(u32, &.{ 0xff112233, 0xff112233, 0xff445566, 0xff445566 }, staging[0..4]);
}

fn rejectCpuScaling(_: []u32, _: NeonCoreInput) bool {
    return false;
}

test "settings background reuses composed pixels until display settings change" {
    resetState();
    defer resetState();
    defer osd.resetState();
    osd.get().active_osd = .none;
    subject.TestAccess.presenter_active.*.store(false, .release);
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_w = 1;
    osd_state.raw_core_h = 1;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = 4;
    var color: u32 = 0x00112233;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&color));
    compositeAndSubmitSettingsFrame();
    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    const center = pixels.len / 2 + device.config.screen_width / 2;
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[center]);

    color = 0x00445566;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&color));
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[center]);

    color = 0x00778899;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&color));
    subject.setDisplayEffect(.lcd);
    subject.setDisplayEffect(.off);
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff778899), pixels[center]);

    color = 0x00aabbcc;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&color));
    subject.setDsLayout(.single_screen);
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xffaabbcc), pixels[center]);

    color = 0x00010203;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&color));
    subject.reloadOverlay(std.testing.allocator, "");
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff010203), pixels[center]);

    color = 0x00040506;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&color));
    subject.setScaleParams(.stretch, null, .{ .base_width = 1, .base_height = 1, .max_width = 1, .max_height = 1, .aspect_ratio = 0 });
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff040506), pixels[center]);

    color = 0x00102030;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&color));
    subject.toggleDsScreens();
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff102030), pixels[center]);

    subject.clearRawSnapshot();
    subject.requestRawSnapshot();
    color = 0x00070809;
    try std.testing.expect(subject.TestAccess.captureRawCoreFrame(.{
        .bytes = std.mem.asBytes(&color).ptr,
        .width = 1,
        .height = 1,
        .pitch = 4,
        .bytes_per_pixel = 4,
        .format = .xrgb8888,
    }));
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff070809), pixels[center]);
}

fn requestInput(filter: osd.ScalingFilter, format: SoftwareFrame) FrameInput {
    return .{
        .frame = format,
        .back = 2,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .x_offset = 11,
        .y_offset = 13,
        .draw_w = 300,
        .draw_h = 200,
        .safe_w = 290,
        .safe_h = 190,
        .filter = filter,
    };
}

const request_pixel: u32 = 0;
const request_xrgb = SoftwareFrame{ .bytes = @ptrCast(&request_pixel), .width = 160, .height = 144, .pitch = 640, .bytes_per_pixel = 4, .format = .xrgb8888 };
const request_rgb565 = SoftwareFrame{ .bytes = @ptrCast(&request_pixel), .width = 160, .height = 144, .pitch = 320, .bytes_per_pixel = 2, .format = .rgb565 };

fn testOverlay() subject.TestAccess.request_types.OverlayRects {
    return .{ .rects = undefined, .len = 0 };
}

test "core request maps frame, viewport, page, and layers" {
    const types = subject.TestAccess.request_types;
    const tile = OsdTile{ .pixels = &.{}, .width = 80, .height = 40, .logical_x = 5, .logical_y = 7 };
    const staged = types.StagedImage{ .width = 160, .height = 144, .stride_bytes = 640 };

    const request = subject.TestAccess.coreFrameRequest(requestInput(.nearest, request_rgb565), staged, .none, testOverlay(), tile, true);
    const core = request.content.core;
    try std.testing.expectEqual(@as(u32, 160), core.source_width);
    try std.testing.expectEqual(@as(u32, 144), core.source_height);
    try std.testing.expectEqual(types.PixelFormat.rgb565, core.source_format);
    try std.testing.expectEqual(staged, core.staged);
    try std.testing.expectEqual(@as(u32, 11), core.viewport.x_offset);
    try std.testing.expectEqual(@as(u32, 13), core.viewport.y_offset);
    try std.testing.expectEqual(@as(u32, 300), core.viewport.draw_width);
    try std.testing.expectEqual(@as(u32, 200), core.viewport.draw_height);
    try std.testing.expectEqual(@as(u32, 290), core.viewport.safe_width);
    try std.testing.expectEqual(@as(u32, 190), core.viewport.safe_height);
    try std.testing.expectEqual(@as(u32, 2), request.page);
    try std.testing.expect(request.overlay != null);
    try std.testing.expectEqual(types.Rect{ .x = 5, .y = 7, .width = 80, .height = 40 }, request.osd.?);
    try std.testing.expectEqual(subject.TestAccess.badgeRect(), request.badge.?);

    const bare = subject.TestAccess.coreFrameRequest(requestInput(.nearest, request_xrgb), staged, .none, null, null, false);
    try std.testing.expect(bare.overlay == null);
    try std.testing.expect(bare.osd == null);
    try std.testing.expect(bare.badge == null);
    try std.testing.expectEqual(types.PixelFormat.xrgb8888, bare.content.core.source_format);
}

test "core request selects who scales the staged pixels" {
    const types = subject.TestAccess.request_types;
    const staged = types.StagedImage{ .width = 1, .height = 1, .stride_bytes = 16 };
    const nearest = subject.TestAccess.coreFrameRequest(requestInput(.nearest, request_xrgb), staged, .none, null, null, false);
    try std.testing.expectEqual(types.Staging.cpu_scaled, nearest.content.core.staging);
    for ([_]osd.ScalingFilter{ .bilinear, .sharp_bilinear }) |filter| {
        const request = subject.TestAccess.coreFrameRequest(requestInput(filter, request_xrgb), staged, .none, null, null, false);
        try std.testing.expectEqual(types.Staging.device_scaled, request.content.core.staging);
    }
}

test "nearest crt requests narrow device-scaled staging" {
    const types = subject.TestAccess.request_types;
    const pixel: u32 = 0;
    const wide = SoftwareFrame{ .bytes = @ptrCast(&pixel), .width = 292, .height = 224, .pitch = 1168, .bytes_per_pixel = 4, .format = .xrgb8888 };
    var input = requestInput(.nearest, wide);
    input.draw_w = 640;
    input.draw_h = 560;
    const staged = types.StagedImage{ .width = 292, .height = 560, .stride_bytes = 292 * 4 };

    const plain = subject.TestAccess.coreDimensions(input).?;
    try std.testing.expectEqual(device.config.screen_width, plain.width);
    try std.testing.expectEqual(device.config.screen_height, plain.height);
    try std.testing.expectEqual(types.Staging.cpu_scaled, subject.TestAccess.coreFrameRequest(input, staged, .none, null, null, false).content.core.staging);

    input.crt = true;
    const narrow = subject.TestAccess.coreDimensions(input).?;
    try std.testing.expectEqual(@as(u32, 292), narrow.width);
    try std.testing.expectEqual(@as(u32, 560), narrow.height);
    try std.testing.expectEqual(types.Staging.device_scaled, subject.TestAccess.coreFrameRequest(input, staged, .none, null, null, false).content.core.staging);

    input.filter = .bilinear;
    const bilinear = subject.TestAccess.coreDimensions(input).?;
    try std.testing.expectEqual(@as(u32, 292), bilinear.width);
    try std.testing.expectEqual(@as(u32, 224), bilinear.height);
}

test "crt core request needs no scanline mask" {
    var input = requestInput(.nearest, request_xrgb);
    input.safe_h = 4;
    input.draw_h = 4;
    try std.testing.expect(subject.TestAccess.effectRequest(.crt, input).? == .none);
}

test "effect request maps each display effect and its inputs" {
    const columns = [_]u32{ 3, 2, 1 };
    const rows = [_]u32{ 9, 8 };
    var input = requestInput(.nearest, request_xrgb);
    // The LCD mask lives in destination space, so it takes the panel-order columns.
    input.col_lut_rev = &columns;
    input.row_lut = &rows;
    input.safe_h = 4;
    input.draw_h = 4;

    try std.testing.expect(subject.TestAccess.effectRequest(.off, input).? == .none);

    const lcd = subject.TestAccess.effectRequest(.lcd, input).?.lcd;
    try std.testing.expectEqualSlices(u32, &columns, lcd.source_columns);
    try std.testing.expectEqualSlices(u32, &rows, lcd.source_rows);

    try std.testing.expect(subject.TestAccess.effectRequest(.crt, input).? == .none);

    input.safe_h = 0;
    try std.testing.expect(subject.TestAccess.effectRequest(.crt, input).? == .none);
}

test "source format and badge placement map to request values" {
    const types = subject.TestAccess.request_types;
    try std.testing.expectEqual(types.PixelFormat.rgb565, subject.TestAccess.sourceFormat(request_rgb565));
    try std.testing.expectEqual(types.PixelFormat.xrgb8888, subject.TestAccess.sourceFormat(request_xrgb));
    const badge = subject.TestAccess.badgeRect();
    try std.testing.expectEqual(subject.TestAccess.FF_BADGE_X, badge.x);
    try std.testing.expectEqual(subject.TestAccess.FF_BADGE_Y, badge.y);
    try std.testing.expectEqual(@as(u32, osd.FF_BADGE_W), badge.width);
    try std.testing.expectEqual(@as(u32, osd.BADGE_H), badge.height);
}

test "settings and transition requests show a display image" {
    const types = subject.TestAccess.request_types;
    const tile = OsdTile{ .pixels = &.{}, .width = 30, .height = 20, .logical_x = 1, .logical_y = 2 };

    const settings = subject.TestAccess.settingsFrameRequest(1, tile);
    try std.testing.expect(settings.content == .display_image);
    try std.testing.expectEqual(@as(u32, 1), settings.page);
    try std.testing.expectEqual(types.Rect{ .x = 1, .y = 2, .width = 30, .height = 20 }, settings.osd.?);
    try std.testing.expect(settings.overlay == null and settings.badge == null);
    try std.testing.expect(subject.TestAccess.settingsFrameRequest(0, null).osd == null);

    const transition = subject.TestAccess.transitionFrameRequest();
    try std.testing.expect(transition.content == .display_image);
    try std.testing.expectEqual(@as(u32, 0), transition.page);
    try std.testing.expect(transition.overlay == null and transition.osd == null and transition.badge == null);
}

test "dual-screen request maps placement, order, inset, and coverage" {
    const types = subject.TestAccess.request_types;
    const tile = OsdTile{ .pixels = &.{}, .width = 30, .height = 20, .logical_x = 1, .logical_y = 2 };
    const rect = types.Rect{ .x = 8, .y = 4, .width = 600, .height = 400 };

    const request = subject.TestAccess.dualScreenRequest(rect, true, false, true, 2, testOverlay(), tile);
    const dual = request.content.dual_screen;
    try std.testing.expectEqual(rect, dual.placement);
    try std.testing.expectEqual(types.StagedImage{ .width = 256, .height = 192, .stride_bytes = 1024 }, dual.screen);
    try std.testing.expect(dual.swapped and !dual.inset and dual.full_display);
    try std.testing.expectEqual(@as(u32, 2), request.page);
    try std.testing.expect(request.overlay != null);
    try std.testing.expect(request.osd != null);
    try std.testing.expect(request.badge == null);

    const other = subject.TestAccess.dualScreenRequest(rect, false, true, false, 0, null, null).content.dual_screen;
    try std.testing.expect(!other.swapped and other.inset and !other.full_display);
}

test "a submission is applied to the worker job unchanged" {
    var token: u32 = 0;
    const Hooks = struct {
        fn run(_: *anyopaque, _: u64) callconv(.c) i32 {
            return 0;
        }
        fn complete(_: *anyopaque) callconv(.c) void {}
    };
    var job = fb_mod.BlitJob{ .ptr = &framebuffer.pixel_bufs[0], .len = buf_size };

    subject.TestAccess.applySubmission(&job, .{ .run = Hooks.run, .token = 77, .context = @ptrCast(&token), .complete = Hooks.complete });

    try std.testing.expect(job.hw_submit_plan == &Hooks.run);
    try std.testing.expectEqual(@as(u64, 77), job.hw_dst_padd);
    try std.testing.expectEqual(@as(?*anyopaque, @ptrCast(&token)), job.hw_context);
    try std.testing.expect(job.hw_on_complete_ctx == &Hooks.complete);
}

test "applySubmission carries the self-presenting flag" {
    var token: u32 = 0;
    const Hooks = struct {
        fn run(_: *anyopaque, _: u64) callconv(.c) i32 {
            return 0;
        }
        fn complete(_: *anyopaque) callconv(.c) void {}
    };
    var job = fb_mod.BlitJob{ .ptr = &framebuffer.pixel_bufs[0], .len = buf_size };
    subject.TestAccess.applySubmission(&job, .{ .run = Hooks.run, .token = 0, .context = @ptrCast(&token), .complete = Hooks.complete });
    try std.testing.expect(!job.hw_presents);
    subject.TestAccess.applySubmission(&job, .{ .run = Hooks.run, .token = 0, .context = @ptrCast(&token), .complete = Hooks.complete, .presents = true });
    try std.testing.expect(job.hw_presents);
}

const RebuiltFrame = struct {
    fn fill(_: ?*const anyopaque, page: []u8) bool {
        const pixels = std.mem.bytesAsSlice(u32, page);
        @memset(pixels, 0xff123456);
        return true;
    }
    fn fail(_: ?*const anyopaque, _: []u8) bool {
        return false;
    }
};

test "screenshot on a presenter without composed pages captures the rebuilt frame" {
    const surface = subject.TestAccess.capturedFrameSurfaceFor(false, RebuiltFrame.fill, 1, null) orelse return error.TestUnexpectedResult;
    const image = surface.image_surface_argb;
    try std.testing.expectEqual(@as(u8, 0x12), image.buf[0].r);
    try std.testing.expectEqual(@as(u8, 0x34), image.buf[0].g);
    try std.testing.expectEqual(@as(u8, 0x56), image.buf[0].b);
}

test "screenshot on a presenter without composed pages fails when the frame cannot be rebuilt" {
    try std.testing.expect(subject.TestAccess.capturedFrameSurfaceFor(false, RebuiltFrame.fail, 1, null) == null);
}

test "the shutdown source on a presenter without composed pages is the rebuilt shown frame" {
    const Shown = struct {
        fn fill(page: []u8) bool {
            @memset(std.mem.bytesAsSlice(u32, page), 0xff654321);
            return true;
        }
        fn none(_: []u8) bool {
            return false;
        }
    };
    try std.testing.expect(subject.TestAccess.copyDisplayedFrameToAnimSourceFor(false, Shown.fill));
    try std.testing.expectEqual(@as(u32, 0xff654321), std.mem.readInt(u32, framebuffer.anim_source[0..4], .little));
    try std.testing.expect(!subject.TestAccess.copyDisplayedFrameToAnimSourceFor(false, Shown.none));
}

test "overlay offsets follow each orientation" {
    const preview = @import("../video_preview.zig");
    inline for ([_]device.PanelOrientation{ .upright, .rotated_180 }) |orientation| {
        const rotated = orientation == .rotated_180;
        try std.testing.expectEqual(
            @as(usize, if (rotated) 1 * 10 + 7 else 2 * 10 + 2),
            preview.overlayOffset(orientation, 2, 2, 10, 4),
        );
    }
}

test "volume notification outside a game session shows the shared osd" {
    const previous = fixtures.video_state.tryCurrent();
    fixtures.video_state.unbind();
    defer if (previous) |state| fixtures.video_state.bind(state);
    defer osd.resetState();

    fixtures.subject.notifyVolumeChange(40);
    try fixtures.std.testing.expectEqual(osd.OsdType.volume, osd.get().active_osd);
}

const dev_recording = @import("dev_recording");
const dev_screenshot_mod = @import("dev_screenshot");

const RecordingFixture = struct {
    tmp: std.testing.TmpDir,
    root_buf: [std.fs.max_path_bytes]u8 = undefined,
    root: []const u8 = "",

    fn init(self: *RecordingFixture) !void {
        self.tmp = std.testing.tmpDir(.{});
        const n = try self.tmp.dir.realPath(std.testing.io, &self.root_buf);
        const suffix = try std.fmt.bufPrint(self.root_buf[n..], "/recordings", .{});
        self.root = self.root_buf[0 .. n + suffix.len];
        dev_recording.TestAccess.reset();
        dev_recording.TestAccess.setRoot(self.root);
        dev_recording.TestAccess.setBootIdPath("/nonexistent/boot_id");
        resetState();
        framebuffer.g_io = std.testing.io;
        framebuffer.fb_fd = -1;
        libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
        dev_recording.toggle(std.testing.io);
        try std.testing.expect(dev_recording.active());
    }

    fn deinit(self: *RecordingFixture) void {
        dev_recording.TestAccess.reset();
        resetState();
        self.tmp.cleanup();
    }

    fn frameCount(self: *RecordingFixture) !usize {
        var dir = try self.tmp.dir.openDir(std.testing.io, "recordings/take-0001", .{ .iterate = true });
        defer dir.close(std.testing.io);
        var it = dir.iterate();
        var count: usize = 0;
        while (try it.next(std.testing.io)) |entry| {
            if (std.mem.startsWith(u8, entry.name, "frame-")) count += 1;
        }
        return count;
    }

    fn readFrame(self: *RecordingFixture, comptime index: []const u8, allocator: std.mem.Allocator) ![]u8 {
        return self.tmp.dir.readFileAlloc(std.testing.io, "recordings/take-0001/frame-" ++ index ++ ".raw", allocator, .limited(4 << 20));
    }
};

test "recording writes one full frame per core frame" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const source: u32 = 0x00FF0000;

    videoRefreshCallback(&source, 1, 1, 4);
    videoRefreshCallback(&source, 1, 1, 4);
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expectEqual(@as(usize, 3), try f.frameCount());
    const bytes = try f.readFrame("000000", std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqual(@as(usize, device.config.screen_width * device.config.screen_height * 2), bytes.len);
}

test "recording repeats the previous frame for a duplicate core frame" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const source: u32 = 0x0000FF00;

    videoRefreshCallback(&source, 1, 1, 4);
    videoRefreshCallback(null, 1, 1, 4);

    try std.testing.expectEqual(@as(usize, 2), try f.frameCount());
    const first = try f.readFrame("000000", std.testing.allocator);
    defer std.testing.allocator.free(first);
    const second = try f.readFrame("000001", std.testing.allocator);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualSlices(u8, first, second);
}

test "recording still writes skipped and fast-forward suppressed frames" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const source: u32 = 0x000000FF;

    (&subject.TestAccess.flags.skip_frame).* = true;
    videoRefreshCallback(&source, 1, 1, 4);
    (&subject.TestAccess.flags.skip_frame).* = false;
    (&subject.TestAccess.flags.ff_suppress_present).* = true;
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expectEqual(@as(usize, 2), try f.frameCount());
}

test "recording segment carries the core frame rate and a logical orientation" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const source: u32 = 0x00123456;

    video_state.setCoreFps(50.0);
    videoRefreshCallback(&source, 1, 1, 4);

    var buf: [4096]u8 = undefined;
    const json = try f.tmp.dir.readFile(std.testing.io, "recordings/take-0001/take.json", &buf);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"producer\":\"runner_core\",\"fps\":50,") != null);
    // Recorded pages are upright logical frames on every panel.
    try std.testing.expect(std.mem.indexOf(u8, json, "\"orientation\":\"logical\"") != null);
}

test "recording repeats the previous frame when a core frame cannot be composed" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const source: u32 = 0x00ABCDEF;

    videoRefreshCallback(&source, 1, 1, 4);
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const pixel: u16 = 0;
    const oversized_stride = @as(usize, std.math.maxInt(u32)) + 1;
    videoRefreshCallback(&pixel, 1, 1, oversized_stride * 2);

    try std.testing.expectEqual(@as(usize, 2), try f.frameCount());
    const first = try f.readFrame("000000", std.testing.allocator);
    defer std.testing.allocator.free(first);
    const second = try f.readFrame("000001", std.testing.allocator);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualSlices(u8, first, second);
}

test "recording a menu frame opens a 60 fps runner_menu segment and the core reopens runner_core" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const source: u32 = 0x00112233;
    video_state.setCoreFps(50.0);

    videoRefreshCallback(&source, 1, 1, 4);
    const ui = try std.testing.allocator.alloc(u32, device.config.screen_width * device.config.screen_height);
    defer std.testing.allocator.free(ui);
    @memset(ui, 0x00445566);
    _ = subject.presentUiFrame(ui);
    _ = subject.presentUiFrame(ui);
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expectEqual(@as(usize, 4), try f.frameCount());
    var buf: [4096]u8 = undefined;
    const json = try f.tmp.dir.readFile(std.testing.io, "recordings/take-0001/take.json", &buf);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"start\":0,\"producer\":\"runner_core\",\"fps\":50,") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"start\":1,\"producer\":\"runner_menu\",\"fps\":60,") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"start\":3,\"producer\":\"runner_core\",\"fps\":50,") != null);
}

test "recording the settings card writes a runner_menu frame on every submit" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const source: u32 = 0x00778899;

    videoRefreshCallback(&source, 1, 1, 4);
    subject.compositeAndSubmitSettingsFrame();

    try std.testing.expectEqual(@as(usize, 2), try f.frameCount());
    var buf: [4096]u8 = undefined;
    const json = try f.tmp.dir.readFile(std.testing.io, "recordings/take-0001/take.json", &buf);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"producer\":\"runner_menu\",\"fps\":60,") != null);
}

test "menu record clock steps one fixed frame per menu frame" {
    const clock = subject.TestAccess.video_clock;
    const saved = clock.test_clock;
    clock.test_clock = .{};
    defer clock.test_clock = saved;
    defer clock.stepMenuRecordClock(false);
    clock.stepMenuRecordClock(true);
    const first = clock.nowNs();
    clock.stepMenuRecordClock(true);
    clock.stepMenuRecordClock(true);
    try std.testing.expectEqual(first + 2 * clock.FRAME_NS, clock.nowNs());
    clock.stepMenuRecordClock(false);
    try std.testing.expect(clock.nowNs() >= first);
}

test "recording writes a native DS frame even when it would be skipped" {
    var f: RecordingFixture = undefined;
    try f.init();
    defer f.deinit();
    const top = try std.testing.allocator.alloc(u32, 256 * 192);
    defer std.testing.allocator.free(top);
    const bottom = try std.testing.allocator.alloc(u32, 256 * 192);
    defer std.testing.allocator.free(bottom);
    @memset(top, 0x00FF0000);
    @memset(bottom, 0x0000FF00);
    const native: libretro.DsNativeFrame = .{ .version = 1, .top = top.ptr, .bottom = bottom.ptr };

    (&subject.TestAccess.flags.skip_frame).* = true;
    _ = subject.presentNativeDs(&native);
    (&subject.TestAccess.flags.skip_frame).* = false;
    (&subject.TestAccess.flags.ff_suppress_present).* = true;
    _ = subject.presentNativeDs(&native);
    (&subject.TestAccess.flags.ff_suppress_present).* = false;

    try std.testing.expectEqual(@as(usize, 2), try f.frameCount());
}

test "fast-forward badge stays on a 640-wide screen and keeps its Flip and Brick place" {
    const badgeX = subject.TestAccess.badgeX;
    try std.testing.expect(badgeX(640) + osd.FF_BADGE_W <= 640);
    try std.testing.expectEqual(@as(u32, 664), badgeX(752));
    try std.testing.expectEqual(@as(u32, 664), badgeX(1024));
}

/// The Cheats composite before the shared card present: copy the backdrop, then blend the
/// premultiplied tile onto the centre, upright.
fn oldCheatsComposite(canvas: []u32, backdrop: []const u32, tile: []const u32, tw: u32, th: u32) void {
    @memcpy(canvas, backdrop);
    const sw: usize = device.config.screen_width;
    const sh: usize = device.config.screen_height;
    if (tw > sw or th > sh) return;
    const ox = (sw - tw) / 2;
    const oy = (sh - th) / 2;
    for (0..th) |y| for (0..tw) |x| {
        const src = tile[y * tw + x];
        const a = src >> 24;
        if (a == 0) continue;
        const lx = ox + x;
        const ly = oy + y;
        const index = ly * sw + lx;
        canvas[index] = if (a == 255) src else blk: {
            var out: u32 = 0xff000000;
            inline for ([_]u5{ 0, 8, 16 }) |shift| {
                const s = (src >> shift) & 0xff;
                const d = (canvas[index] >> shift) & 0xff;
                out |= @as(u32, @min(255, s + d * (255 - a) / 255)) << shift;
            }
            break :blk out;
        };
    };
}

fn fillCardFixture(backdrop: []u32, tile: []u32) void {
    for (backdrop, 0..) |*p, i| p.* = 0xff000000 | @as(u32, @truncate(i *% 2654435761));
    for (tile, 0..) |*p, i| {
        const a: u32 = switch (i % 4) {
            0 => 0,
            1 => 255,
            2 => 0x80,
            else => @as(u32, @truncate(i % 251)),
        };
        // Premultiplied: every channel at most alpha.
        const c: u32 = if (a == 0) 0 else @as(u32, @truncate(i)) % (a + 1);
        p.* = (a << 24) | (c << 16) | ((a - c) << 8) | (c / 2);
    }
}

fn centredCard(pixels: []const u32, tw: u32, th: u32) OsdTile {
    return .{
        .pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(pixels)),
        .width = tw,
        .height = th,
        .logical_x = (device.config.screen_width - tw) / 2,
        .logical_y = (device.config.screen_height - th) / 2,
    };
}

test "card frame CPU fallback matches the old cheats composite" {
    const allocator = std.testing.allocator;
    const screen = @as(usize, device.config.screen_width) * device.config.screen_height;
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    const old_db_enabled = framebuffer.db_enabled;
    defer {
        subject.TestAccess.presenter_active.*.store(old_active, .release);
        framebuffer.db_enabled = old_db_enabled;
    }
    subject.TestAccess.presenter_active.*.store(false, .release);
    framebuffer.db_enabled = false;

    const tw: u32 = 301;
    const th: u32 = 207;
    const backdrop = try allocator.alloc(u32, screen);
    defer allocator.free(backdrop);
    const tile = try allocator.alloc(u32, @as(usize, tw) * th);
    defer allocator.free(tile);
    const expected = try allocator.alloc(u32, screen);
    defer allocator.free(expected);
    fillCardFixture(backdrop, tile);

    // Pages stay upright; the display turns them for the panel.
    oldCheatsComposite(expected, backdrop, tile, tw, th);
    subject.presentCardFrame(std.mem.sliceAsBytes(backdrop), 0, .{ .tile = centredCard(tile, tw, th), .premultiplied = tile });
    const page = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    try std.testing.expectEqualSlices(u32, expected, page[0..screen]);
}

test "card frame falls back to the CPU without a presenter at any card height" {
    const allocator = std.testing.allocator;
    const screen = @as(usize, device.config.screen_width) * device.config.screen_height;
    const old_active = subject.TestAccess.presenter_active.*.load(.acquire);
    const old_db_enabled = framebuffer.db_enabled;
    defer {
        subject.TestAccess.presenter_active.*.store(old_active, .release);
        framebuffer.db_enabled = old_db_enabled;
    }
    // The host presenter never begins a frame, so even a 469-row card (taller than Brick's layer) composes on the CPU.
    subject.TestAccess.presenter_active.*.store(true, .release);
    framebuffer.db_enabled = false;

    const tw: u32 = 400;
    const th: u32 = 469;
    const backdrop = try allocator.alloc(u32, screen);
    defer allocator.free(backdrop);
    const tile = try allocator.alloc(u32, @as(usize, tw) * th);
    defer allocator.free(tile);
    const expected = try allocator.alloc(u32, screen);
    defer allocator.free(expected);
    fillCardFixture(backdrop, tile);
    oldCheatsComposite(expected, backdrop, tile, tw, th);

    subject.presentCardFrame(std.mem.sliceAsBytes(backdrop), 0, .{ .tile = centredCard(tile, tw, th), .premultiplied = tile });
    const page = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    try std.testing.expectEqualSlices(u32, expected, page[0..screen]);
}

test "vector unpremultiply matches the per-pixel version for every alpha and channel" {
    const allocator = std.testing.allocator;
    // Every (alpha, channel <= alpha) pair, in each channel position, plus an odd tail.
    const count: usize = 256 * 256 + 3;
    const source = try allocator.alloc(u32, count);
    defer allocator.free(source);
    for (source, 0..) |*p, i| {
        const a: u32 = @intCast((i / 256) % 256);
        const c: u32 = @min(@as(u32, @intCast(i % 256)), a);
        p.* = (a << 24) | (c << 16) | ((a - c) << 8) | (c / 2);
    }
    const expected = try allocator.alloc(u32, count);
    defer allocator.free(expected);
    const actual = try allocator.alloc(u32, count);
    defer allocator.free(actual);
    subject.TestAccess.unpremultiplyCardScalar(expected, source);
    var len: usize = 0;
    while (len < 12) : (len += 1) {
        subject.TestAccess.unpremultiplyCard(actual[0..len], source[0..len]);
        try std.testing.expectEqualSlices(u32, expected[0..len], actual[0..len]);
    }
    subject.TestAccess.unpremultiplyCard(actual, source);
    try std.testing.expectEqualSlices(u32, expected, actual);

    // Mixed alphas within each group of eight take the per-pixel path.
    var prng = std.Random.DefaultPrng.init(3);
    for (source) |*p| {
        const a = prng.random().int(u8);
        const c = prng.random().uintAtMost(u8, a);
        p.* = (@as(u32, a) << 24) | (@as(u32, c) << 8) | c;
    }
    subject.TestAccess.unpremultiplyCardScalar(expected, source);
    subject.TestAccess.unpremultiplyCard(actual, source);
    try std.testing.expectEqualSlices(u32, expected, actual);
}

test "straight-alpha layer copy matches the premultiplied card over an opaque backdrop" {
    var premultiplied = [_]u32{ 0x00000000, 0xff123456, 0x80402010, 0x40404040, 0x01010000, 0xc0806040 };
    var straight: [premultiplied.len]u32 = undefined;
    subject.TestAccess.unpremultiplyCard(&straight, &premultiplied);
    const backdrop: u32 = 0xff9a7b5c;
    for (premultiplied, straight) |p, s| {
        const a = p >> 24;
        try std.testing.expectEqual(a, s >> 24);
        inline for ([_]u5{ 0, 8, 16 }) |shift| {
            const d = (backdrop >> shift) & 0xff;
            const old: u32 = @min(255, ((p >> shift) & 0xff) + d * (255 - a) / 255);
            const hardware = (((s >> shift) & 0xff) * a + d * (255 - a)) / 255;
            try std.testing.expect(@abs(@as(i32, @intCast(old)) - @as(i32, @intCast(hardware))) <= 1);
        }
    }
}

test "an active volume OSD does not force a UI frame" {
    osd.triggerOsd(.volume, 5, 0, 1_000_000_000, 0);
    defer osd.resetState();
    try std.testing.expect(osd.osdShouldRender());
    try std.testing.expect(!subject.uiPresentRequired());
}
