//! Exercises video presentation behavior and regression cases.

const fixtures = @import("fixtures.zig");
const OverlaySpan = fixtures.OverlaySpan;
const RawCaptureStats = fixtures.RawCaptureStats;
const SETTINGS_CARD_X_LOGICAL = fixtures.SETTINGS_CARD_X_LOGICAL;
const SoftwareFrame = fixtures.SoftwareFrame;
const buildMiGfxFramePlan = fixtures.buildMiGfxFramePlan;
const device = fixtures.device;
const framebuffer = fixtures.framebuffer;
const libretro = fixtures.libretro;
const mi_gfx = fixtures.mi_gfx;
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

const MiGfxFrameInfo = subject.TestAccess.MiGfxFrameInfo;

const MiGfxFrameInput = subject.TestAccess.MiGfxFrameInput;

const MiGfxPlanResources = subject.TestAccess.MiGfxPlanResources;

const NUM_PAGES = subject.TestAccess.NUM_PAGES;

const NeonCoreInput = subject.TestAccess.NeonCoreInput;

const buf_size = subject.TestAccess.buf_size;

const buildMiGfxPlanThenStageCore = subject.TestAccess.buildMiGfxPlanThenStageCore;

const builtin = subject.TestAccess.builtin;

const capturePendingMiGfxFrame = subject.TestAccess.capturePendingMiGfxFrame;

const claimMiGfxScreenshotAtPlanBoundary = subject.TestAccess.claimMiGfxScreenshotAtPlanBoundary;

const compositeAndSubmitSettingsFrame = subject.compositeAndSubmitSettingsFrame;

const dev_screenshot = subject.TestAccess.dev_screenshot;

const fb_mod = subject.TestAccess.fb_mod;

const ff = subject.TestAccess.ff;

const fillMiGfxScanlineRows = subject.TestAccess.fillMiGfxScanlineRows;

const formatFramePerformanceLog = subject.formatFramePerformanceLog;

const hardwareCaptureSurface = subject.TestAccess.hardwareCaptureSurface;

const linux = subject.TestAccess.linux;

const miGfxDestinationRect = subject.TestAccess.miGfxDestinationRect;

const miGfxFrameEligible = subject.TestAccess.miGfxFrameEligible;

const miGfxLeaseStillActive = subject.TestAccess.miGfxLeaseStillActive;

const miGfxRgb565LcdMaskRequest = subject.TestAccess.miGfxRgb565LcdMaskRequest;

const miGfxShutdownDestinationReady = subject.TestAccess.miGfxShutdownDestinationReady;

const presentMiGfxFailureFallback = subject.TestAccess.presentMiGfxFailureFallback;

const presentSoftwareBuffer = subject.TestAccess.presentSoftwareBuffer;

const releaseMmaBuffers = subject.releaseMmaBuffers;

const renderCrtShutdown = subject.renderCrtShutdown;

const renderNeonBaseFrame = subject.TestAccess.renderNeonBaseFrame;

const restoreMiGfxScreenshotClaim = subject.TestAccess.restoreMiGfxScreenshotClaim;

const selectMiGfxPlanOrRenderNeonFallback = subject.TestAccess.selectMiGfxPlanOrRenderNeonFallback;

const stageNeonCoreFrame = subject.TestAccess.stageNeonCoreFrame;

const stopMmaWorker = subject.stopMmaWorker;

const tryBuildMiGfxFramePlan = subject.TestAccess.tryBuildMiGfxFramePlan;

const shutdown_lifecycle = @import("../../shutdown_lifecycle.zig");

test "development screenshot requests force one software composition" {
    resetState();
    defer resetState();
    defer dev_screenshot.complete();
    framebuffer.g_io = std.testing.io;
    framebuffer.fb_fd = -1;
    (&subject.skip_frame).* = true;
    (&subject.ff_suppress_present).* = true;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    dev_screenshot.request();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expect(dev_screenshot.pending());
}

test "MI_GFX hardware screenshot completes when the mapped page is unavailable" {
    const old_mmap_ptr = framebuffer.mmap_ptr;
    defer framebuffer.mmap_ptr = old_mmap_ptr;
    defer dev_screenshot.complete();

    framebuffer.mmap_ptr = null;
    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());

    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = buf_size,
        .gfx_callback_page = 0,
        .gfx_callback_capture_screenshot = true,
    };
    capturePendingMiGfxFrame(@ptrCast(&job));

    try std.testing.expect(!dev_screenshot.pending());
}

test "hardware screenshot uses the mapped framebuffer page" {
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

    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = row_bytes + 8;
    const page_stride = line_length * device.config.screen_height;
    const mapped = try std.testing.allocator.alloc(u8, page_stride * NUM_PAGES);
    defer std.testing.allocator.free(mapped);
    @memset(mapped, 0xee);
    const page_offset = page_stride;
    const last_row_offset = page_offset + (device.config.screen_height - 1) * line_length;
    mapped[page_offset + 0] = 0x01;
    mapped[page_offset + 1] = 0x02;
    mapped[page_offset + 2] = 0x03;
    mapped[page_offset + 3] = 0xff;
    @memset(mapped[page_offset + row_bytes .. page_offset + line_length], 0xdd);
    mapped[last_row_offset + 0] = 0x04;
    mapped[last_row_offset + 1] = 0x05;
    mapped[last_row_offset + 2] = 0x06;
    mapped[last_row_offset + 3] = 0xff;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.mmap_page_stride = page_stride;
    framebuffer.fb_line_length = @intCast(line_length);

    const surface = hardwareCaptureSurface(1) orelse return error.SkipZigTest;
    switch (surface) {
        .image_surface_argb => |image| {
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_width)), image.width);
            try std.testing.expectEqual(@as(i32, @intCast(device.config.screen_height)), image.height);
            try std.testing.expectEqual(@as(u8, 0x01), image.buf[0].b);
            try std.testing.expectEqual(@as(u8, 0x02), image.buf[0].g);
            try std.testing.expectEqual(@as(u8, 0x03), image.buf[0].r);
            try std.testing.expectEqual(@as(u8, 0xff), image.buf[0].a);
            const last_row_pixel = (device.config.screen_height - 1) * device.config.screen_width;
            try std.testing.expectEqual(@as(u8, 0x04), image.buf[last_row_pixel].b);
            try std.testing.expectEqual(@as(u8, 0x05), image.buf[last_row_pixel].g);
            try std.testing.expectEqual(@as(u8, 0x06), image.buf[last_row_pixel].r);
            try std.testing.expectEqual(@as(u8, 0xff), image.buf[last_row_pixel].a);
            try std.testing.expectEqual(@as(u8, 0x04), framebuffer.anim_source[(device.config.screen_height - 1) * row_bytes]);
        },
        else => return error.SkipZigTest,
    }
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

    try std.testing.expect(hardwareCaptureSurface(0) == null);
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

test "MI_GFX eligibility excludes frames needing software composition" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 640,
        .draw_h = 480,
        .safe_w = 640,
        .safe_h = 480,
        .clear_source_available = true,
        .overlay_layer_available = true,
        .osd_layer_available = true,
        .badge_layer_available = true,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(eligible));

    var overlay = eligible;
    overlay.overlay_active = true;
    try std.testing.expect(miGfxFrameEligible(overlay));
    overlay.overlay_layer_available = false;
    try std.testing.expect(!miGfxFrameEligible(overlay));

    var osd_active = eligible;
    osd_active.osd_active = true;
    try std.testing.expect(miGfxFrameEligible(osd_active));
    osd_active.osd_layer_available = false;
    try std.testing.expect(!miGfxFrameEligible(osd_active));

    var fast_forward = eligible;
    fast_forward.fast_forward_active = true;
    try std.testing.expect(miGfxFrameEligible(fast_forward));
    fast_forward.badge_layer_available = false;
    try std.testing.expect(!miGfxFrameEligible(fast_forward));

    var clear_missing = eligible;
    clear_missing.clear_source_available = false;
    try std.testing.expect(!miGfxFrameEligible(clear_missing));

    var scanline_mask_missing = eligible;
    scanline_mask_missing.effect_active = true;
    scanline_mask_missing.scanline_mask_available = false;
    try std.testing.expect(!miGfxFrameEligible(scanline_mask_missing));

    var scanlines_ready = scanline_mask_missing;
    scanlines_ready.scanline_mask_available = true;
    try std.testing.expect(miGfxFrameEligible(scanlines_ready));

    var lcd_mask_missing = eligible;
    lcd_mask_missing.effect_active = true;
    lcd_mask_missing.lcd_effect_active = true;
    lcd_mask_missing.lcd_mask_available = false;
    try std.testing.expect(!miGfxFrameEligible(lcd_mask_missing));

    var lcd_ready = lcd_mask_missing;
    lcd_ready.lcd_mask_available = true;
    try std.testing.expect(miGfxFrameEligible(lcd_ready));

    var invalid_viewport = eligible;
    invalid_viewport.safe_w = invalid_viewport.draw_w + 1;
    try std.testing.expect(!miGfxFrameEligible(invalid_viewport));
}

test "MI_GFX scanline rows follow reversed RGB565 staging" {
    var rows = [_]u32{0} ** 4;
    const row_lut = [_]u32{ 0, 1, 2, 3 };

    fillMiGfxScanlineRows(rows[0..], 4, 0, 4, &row_lut);

    try std.testing.expectEqualSlices(u32, &[_]u32{ 3, 2, 1, 0 }, &rows);
}

test "MI_GFX source dimensions must fit the shared staging surface" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 640,
        .draw_h = 480,
        .safe_w = 640,
        .safe_h = 480,
        .source_width = device.config.screen_width,
        .source_height = device.config.screen_height,
        .clear_source_available = true,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(eligible));

    var tall = eligible;
    tall.source_height = device.config.screen_height + 1;
    try std.testing.expect(!miGfxFrameEligible(tall));

    var wide = eligible;
    wide.source_width = device.config.screen_width + 1;
    try std.testing.expect(!miGfxFrameEligible(wide));
}

test "normal fallback renders CRT core pixels without UI layers" {
    const old_active = subject.TestAccess.mi_gfx_active.*.load(.acquire);
    const old_overlay_spans = framebuffer.overlay_spans;
    const old_overlay_pixels = framebuffer.overlay_pixels;
    const old_active_osd = osd.active_osd;
    const old_effect = video_state.effect.active;
    const old_ff_active = ff.ff_active;
    defer {
        subject.TestAccess.mi_gfx_active.*.store(old_active, .release);
        framebuffer.overlay_spans = old_overlay_spans;
        framebuffer.overlay_pixels = old_overlay_pixels;
        osd.active_osd = old_active_osd;
        video_state.effect.active = old_effect;
        ff.ff_active = old_ff_active;
    }

    subject.TestAccess.mi_gfx_active.*.store(false, .release);
    const overlay_spans = [_]OverlaySpan{.{ .dst_offset = 0, .len = 1 }};
    const overlay_pixels = [_]u32{0xffaabbcc};
    framebuffer.overlay_spans = @constCast(&overlay_spans);
    framebuffer.overlay_pixels = @constCast(&overlay_pixels);
    osd.active_osd = .settings;
    video_state.effect.active = .crt;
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
    const col_lut_rev = [_]u32{ 1, 0 };
    const row_lut = [_]u32{ 0, 1 };

    try std.testing.expect(renderNeonBaseFrame(0, frame, .{
        .x_offset = 1,
        .y_offset = 1,
        .draw_w = 2,
        .draw_h = 2,
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));

    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    const top_left = (@as(usize, device.config.screen_height) - 2) * device.config.screen_width + (device.config.screen_width - 3);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xff405061), pixels[top_left]);
    try std.testing.expectEqual(@as(u32, 0xff1d2c3c), pixels[top_left + 1]);
    try std.testing.expectEqual(@as(u32, 0xffa4b5c6), pixels[top_left - device.config.screen_width]);
    try std.testing.expectEqual(@as(u32, 0xff7f8fa0), pixels[top_left - device.config.screen_width + 1]);
}

test "settings fallback composites the card over the retained background" {
    subject.clearRawSnapshot();
    defer subject.clearRawSnapshot();
    const old_active = subject.TestAccess.mi_gfx_active.*.load(.acquire);
    const old_scale = scale_state.*;
    const old_snapshot_state = osd_state.raw_snapshot_state;
    const old_raw_core_w = osd_state.raw_core_w;
    const old_raw_core_h = osd_state.raw_core_h;
    const old_raw_core_format = osd_state.raw_core_format;
    const old_raw_core_pitch = osd_state.raw_core_pitch;
    const old_active_osd = osd.active_osd;
    const old_anim_state = osd.anim_state;
    const old_anim_t = osd.anim_t;
    const old_settings_tile_ready = osd.settings_card_tile_ready;
    const old_settings_tile = osd.settings_card_tile;
    const old_ff_active = ff.ff_active;
    const old_ff_tile_ready = osd.ff_badge_tile_ready;
    const old_ff_tile = osd.ff_badge_tile;
    const old_ff_last_glyph = osd.ff_badge_last_glyph;
    const old_db_enabled = framebuffer.db_enabled;
    defer {
        subject.TestAccess.mi_gfx_active.*.store(old_active, .release);
        scale_state.* = old_scale;
        osd_state.raw_snapshot_state = old_snapshot_state;
        osd_state.raw_core_w = old_raw_core_w;
        osd_state.raw_core_h = old_raw_core_h;
        osd_state.raw_core_format = old_raw_core_format;
        osd_state.raw_core_pitch = old_raw_core_pitch;
        osd.active_osd = old_active_osd;
        osd.anim_state = old_anim_state;
        osd.anim_t = old_anim_t;
        osd.settings_card_tile_ready = old_settings_tile_ready;
        osd.settings_card_tile = old_settings_tile;
        ff.ff_active = old_ff_active;
        osd.ff_badge_tile_ready = old_ff_tile_ready;
        osd.ff_badge_tile = old_ff_tile;
        osd.ff_badge_last_glyph = old_ff_last_glyph;
        framebuffer.db_enabled = old_db_enabled;
    }

    subject.TestAccess.mi_gfx_active.*.store(false, .release);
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
    osd.active_osd = .settings;
    osd.anim_state = .held_visible;
    osd.anim_t = 1.0;
    @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0xff });
    osd.settings_card_tile_ready = true;
    ff.ff_active = true;
    @memset(&osd.ff_badge_tile, z2d.pixel.ARGB{ .b = 0x44, .g = 0x55, .r = 0x66, .a = 0xff });
    osd.ff_badge_tile_ready = true;
    osd.ff_badge_last_glyph = ff.ffBadgeGlyph(ff.ff_mode);

    compositeAndSubmitSettingsFrame();

    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    const core_index = (@as(usize, device.config.screen_height) - 2) * device.config.screen_width + (device.config.screen_width - 2);
    const card_index = (@as(usize, device.config.screen_height) - 1 - osd.SETTINGS_CARD_Y_FINAL) * device.config.screen_width + (device.config.screen_width - 1 - SETTINGS_CARD_X_LOGICAL);
    const badge_index = (@as(usize, device.config.screen_height) - 1 - FF_BADGE_Y) * device.config.screen_width + (device.config.screen_width - 1 - FF_BADGE_X);
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[core_index]);
    try std.testing.expectEqual(@as(u32, 0xffccbbaa), pixels[card_index]);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[badge_index]);

    const changed_pixel: u32 = 0x00998877;
    @memcpy(osd_state.raw_core_buf[0..4], std.mem.asBytes(&changed_pixel));
    @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0xaa, .g = 0xbb, .r = 0xcc, .a = 0x80 });
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[core_index]);
    try std.testing.expectEqual(@as(u32, 0xff665d55), pixels[card_index]);

    osd.anim_t = 0;
    osd.anim_state = .appearing;
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[core_index]);
    try std.testing.expectEqual(@as(u32, 0xff000000), pixels[card_index]);
}

test "MI_GFX eligibility no longer depends on source format flags" {
    const eligible = MiGfxFrameInfo{
        .hardware_available = true,
        .present_ready = true,
        .scale_ready = true,
        .draw_w = 746,
        .draw_h = 560,
        .safe_w = 746,
        .safe_h = 560,
        .clear_source_available = true,
        .overlay_layer_available = true,
        .osd_layer_available = true,
        .badge_layer_available = true,
        .overlay_active = false,
        .effect_active = false,
        .osd_active = false,
        .fast_forward_active = false,
    };

    try std.testing.expect(miGfxFrameEligible(eligible));
}

var test_mi_gfx_stage_calls: usize = 0;

fn countMiGfxStageCall(destination: []u32, input: NeonCoreInput) bool {
    _ = destination;
    _ = input;
    test_mi_gfx_stage_calls += 1;
    return true;
}

test "MI_GFX plan validates before staging its NEON core" {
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
    const input = MiGfxFrameInput{
        .frame = frame,
        .back = 0,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 1,
        .draw_h = 1,
        .safe_w = 1,
        .safe_h = 1,
        .col_lut_rev = &columns,
        .row_lut = &rows,
    };
    const clear_source = mi_gfx.PlanSource{
        .kind = .clear,
        .padd = 0,
        .width = 1,
        .height = 1,
        .stride_bytes = 16,
        .used_bytes = 16,
    };
    const core_source = mi_gfx.PlanSource{
        .kind = .staging,
        .padd = 0,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
        .stride_bytes = device.config.screen_width * 4,
        .used_bytes = device.config.screen_width * device.config.screen_height * 4,
    };
    const resources = MiGfxPlanResources{
        .clear_source = clear_source,
        .core_source = core_source,
    };
    const staging = try std.testing.allocator.alloc(u32, @as(usize, device.config.screen_width) * device.config.screen_height);
    defer std.testing.allocator.free(staging);
    var lease: mi_gfx.FrameLease = .{};
    const old_calls = test_mi_gfx_stage_calls;
    defer test_mi_gfx_stage_calls = old_calls;
    test_mi_gfx_stage_calls = 0;

    try std.testing.expect(buildMiGfxPlanThenStageCore(&lease, input, resources, staging, countMiGfxStageCall));
    try std.testing.expectEqual(@as(usize, 1), test_mi_gfx_stage_calls);

    var rejected_input = input;
    rejected_input.safe_w = 0;
    try std.testing.expect(!buildMiGfxPlanThenStageCore(&lease, rejected_input, resources, staging, countMiGfxStageCall));
    try std.testing.expectEqual(@as(usize, 1), test_mi_gfx_stage_calls);
}

test "rejected MI_GFX plan selects the NEON software fallback" {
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

    const selection = selectMiGfxPlanOrRenderNeonFallback(null, 0, frame, .{
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 1,
        .draw_h = 1,
        .col_lut_rev = &columns,
        .row_lut = &rows,
    });
    switch (selection) {
        .software => {},
        else => return error.ExpectedNeonSoftwareFallback,
    }

    const output = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
    try std.testing.expectEqual(@as(u32, 0xff112233), output[(device.config.screen_height - 1) * device.config.screen_width + device.config.screen_width - 1]);
    try std.testing.expectEqual(@as(u32, 0xff000000), output[0]);
}

test "MI_GFX XRGB primary submits a pre-scaled staging frame 1:1" {
    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 12,
            .y_offset = 20,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = device.config.screen_width, .height = device.config.screen_height, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * device.config.screen_height * 4 },
        },
    ));

    const primary = lease.plan.ops[1].primary;
    try std.testing.expectEqual(device.config.screen_width, primary.source.width);
    try std.testing.expectEqual(device.config.screen_height, primary.source.height);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_y);
    try std.testing.expectEqual(device.config.screen_width, primary.dst_w);
    try std.testing.expectEqual(device.config.screen_height, primary.dst_h);
    try std.testing.expect(primary.rotation == .none);
}

test "MI_GFX core plans use the staged ARGB source for RGB565 input" {
    const source_pixel: u16 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 2,
                .bytes_per_pixel = 2,
                .format = .rgb565,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_RGB565,
            .x_offset = 12,
            .y_offset = 20,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = device.config.screen_width, .height = device.config.screen_height, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * device.config.screen_height * 4 },
        },
    ));

    const primary = lease.plan.ops[1].primary;
    try std.testing.expectEqual(mi_gfx.PlanFormat.argb8888, primary.format);
    try std.testing.expectEqual(device.config.screen_width * 4, primary.source.stride_bytes);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 0), primary.dst_y);
    try std.testing.expectEqual(device.config.screen_width, primary.dst_w);
    try std.testing.expectEqual(device.config.screen_height, primary.dst_h);
    try std.testing.expect(primary.rotation == .none);
}

test "settings and live plans share staged core preparation" {
    const live_pixels = [_]u16{ 0xf800, 0x07e0, 0x001f, 0xffff };
    const retained_pixels = [_]u16{
        0xf800, 0x07e0, 0xdead,
        0x001f, 0xffff, 0xbeef,
    };
    const live_input = MiGfxFrameInput{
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
    const retained_input = MiGfxFrameInput{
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
    const resources = MiGfxPlanResources{
        .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
        .core_source = .{ .kind = .staging, .padd = 0, .width = device.config.screen_width, .height = device.config.screen_height, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * device.config.screen_height * 4 },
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
        .col_lut_rev = &col_lut_rev,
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
        .col_lut_rev = &col_lut_rev,
        .row_lut = &row_lut,
    }));
    try std.testing.expectEqual(@as(u32, 0xff000000), live_staging[0]);
    try std.testing.expectEqual(@as(u32, 0xff000000), settings_staging[0]);
    try std.testing.expectEqualSlices(u32, live_staging, settings_staging);
    var live_lease: mi_gfx.FrameLease = .{};
    var settings_lease: mi_gfx.FrameLease = .{};

    try std.testing.expect(buildMiGfxFramePlan(&live_lease, live_input, resources));
    try std.testing.expect(buildMiGfxFramePlan(&settings_lease, retained_input, resources));

    try std.testing.expectEqual(@as(u8, 2), live_lease.plan.op_count);
    try std.testing.expectEqual(live_lease.plan.op_count, settings_lease.plan.op_count);
    try std.testing.expectEqual(mi_gfx.PlanFormat.argb8888, live_lease.plan.ops[1].primary.format);
    try std.testing.expectEqual(live_lease.plan.ops[1].primary.format, settings_lease.plan.ops[1].primary.format);
    try std.testing.expectEqual(live_lease.plan.ops[0].primary.source.kind, settings_lease.plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(live_lease.plan.ops[1].primary.source.kind, settings_lease.plan.ops[1].primary.source.kind);
}

test "MI_GFX destination rect uses the rotated physical viewport" {
    const full = miGfxDestinationRect(3, 0, 746, 560);
    try std.testing.expectEqual(@as(u32, 3), full.x);
    try std.testing.expectEqual(@as(u32, 0), full.y);

    const centered = miGfxDestinationRect(10, 20, 100, 200);
    try std.testing.expectEqual(@as(u32, 642), centered.x);
    try std.testing.expectEqual(@as(u32, 340), centered.y);
}

test "MI_GFX RGB565 LCD mask uses fitted viewport dimensions" {
    const request = miGfxRgb565LcdMaskRequest(10, 20, 640, 480);

    try std.testing.expectEqual(@as(u32, 102), request.dst_x);
    try std.testing.expectEqual(@as(u32, 60), request.dst_y);
    try std.testing.expectEqual(@as(u32, 640), request.dst_w);
    try std.testing.expectEqual(@as(u32, 480), request.dst_h);
}

test "MI_GFX screenshot ownership is claimed once at the plan boundary" {
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();

    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());
    try std.testing.expect(!claimMiGfxScreenshotAtPlanBoundary());
    dev_screenshot.restoreClaim();
    try std.testing.expect(dev_screenshot.pending());
}

test "MI_GFX job replacement restores its screenshot claim" {
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());

    var job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[0],
        .len = buf_size,
        .gfx_callback_capture_screenshot = true,
    };
    restoreMiGfxScreenshotClaim(&job);

    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!job.gfx_callback_capture_screenshot);
}

test "MI_GFX lease boundary rejects a presenter disabled while waiting" {
    const old_active = subject.TestAccess.mi_gfx_active.*.load(.acquire);
    defer subject.TestAccess.mi_gfx_active.*.store(old_active, .release);

    subject.TestAccess.mi_gfx_active.*.store(true, .release);
    try std.testing.expect(miGfxLeaseStillActive());
    subject.TestAccess.mi_gfx_active.*.store(false, .release);
    try std.testing.expect(!miGfxLeaseStillActive());
}

test "failed MI_GFX submission copies the staged NEON frame before presentation" {
    const old_active = subject.TestAccess.mi_gfx_active.*.load(.acquire);
    const old_fb_fd = framebuffer.fb_fd;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_mmap_size = framebuffer.mmap_size;
    const old_mmap_page_stride = framebuffer.mmap_page_stride;
    const old_line_length = framebuffer.fb_line_length;
    const old_yres = framebuffer.db_var_info.yres;
    const old_yres_virtual = framebuffer.db_var_info.yres_virtual;
    const old_db_page = framebuffer.db_page;
    defer {
        subject.TestAccess.mi_gfx_active.*.store(old_active, .release);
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
    subject.TestAccess.mi_gfx_active.*.store(true, .release);
    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .gfx_callback_page = 1,
    };

    try std.testing.expect(presentMiGfxFailureFallback(&failed_job, staged, device.config.screen_width * @sizeOf(u32)));

    try std.testing.expect(!subject.TestAccess.mi_gfx_active.*.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), framebuffer.db_page);
    try std.testing.expectEqualSlices(u8, staged, framebuffer.pixel_bufs[1][0..]);
    try std.testing.expectEqualSlices(u8, staged, mapped);
}

test "failed staged-frame copy restores its claimed screenshot request" {
    const old_active = subject.TestAccess.mi_gfx_active.*.load(.acquire);
    defer subject.TestAccess.mi_gfx_active.*.store(old_active, .release);
    defer dev_screenshot.complete();

    dev_screenshot.complete();
    dev_screenshot.request();
    try std.testing.expect(claimMiGfxScreenshotAtPlanBoundary());

    var failed_job = fb_mod.BlitJob{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = buf_size,
        .gfx_callback_page = 1,
        .gfx_callback_capture_screenshot = true,
    };
    const undersized_source = [_]u8{0};
    try std.testing.expect(!presentMiGfxFailureFallback(&failed_job, &undersized_source, @sizeOf(u32)));

    try std.testing.expect(dev_screenshot.pending());
    try std.testing.expect(!failed_job.gfx_callback_capture_screenshot);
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
    try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][0..row_bytes], mapped[0..row_bytes]);
    try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][last_source..][0..row_bytes], mapped[last_mapped..][0..row_bytes]);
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

        var written = try std.testing.allocator.alloc(u8, line_length * device.config.screen_height);
        defer std.testing.allocator.free(written);
        const read_result = linux.pread(framebuffer.fb_fd, written.ptr, written.len, 0);
        try std.testing.expectEqual(@as(isize, @intCast(written.len)), @as(isize, @bitCast(read_result)));
        try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][0..row_bytes], written[0..row_bytes]);
        try std.testing.expectEqualSlices(u8, framebuffer.pixel_bufs[0][last_source..][0..row_bytes], written[last_mapped..][0..row_bytes]);
    }
}

test "MI_GFX shutdown destination rejects padded stride and incompatible yres" {
    const old_line_length = framebuffer.fb_line_length;
    const old_yres = framebuffer.db_var_info.yres;
    defer {
        framebuffer.fb_line_length = old_line_length;
        framebuffer.db_var_info.yres = old_yres;
    }

    const packed_line_length = device.config.screen_width * device.config.bytes_per_pixel;
    framebuffer.fb_line_length = packed_line_length;
    framebuffer.db_var_info.yres = device.config.screen_height;
    try std.testing.expect(miGfxShutdownDestinationReady());

    framebuffer.fb_line_length = packed_line_length + device.config.bytes_per_pixel;
    try std.testing.expect(!miGfxShutdownDestinationReady());

    framebuffer.fb_line_length = packed_line_length;
    framebuffer.db_var_info.yres = device.config.screen_height - 1;
    try std.testing.expect(!miGfxShutdownDestinationReady());
}

test "reset clears scaler timing counters" {
    const old_scale_ns_total = (&subject.scale_ns_total).*;
    const old_scale_frames = (&subject.scale_frames).*;
    defer {
        (&subject.scale_ns_total).* = old_scale_ns_total;
        (&subject.scale_frames).* = old_scale_frames;
    }

    (&subject.scale_ns_total).* = 123;
    (&subject.scale_frames).* = 7;
    resetState();

    try std.testing.expectEqual(@as(u64, 0), (&subject.scale_ns_total).*);
    try std.testing.expectEqual(@as(u32, 0), (&subject.scale_frames).*);
}

test "reset clears raw capture and submission timing counters" {
    const old_raw_capture_ns_total = (&subject.raw_capture_ns_total).*;
    const old_submission_ns_total = (&subject.submission_ns_total).*;
    defer {
        (&subject.raw_capture_ns_total).* = old_raw_capture_ns_total;
        (&subject.submission_ns_total).* = old_submission_ns_total;
    }

    (&subject.raw_capture_ns_total).* = 1;
    (&subject.submission_ns_total).* = 2;
    resetState();

    try std.testing.expectEqual(@as(u64, 0), (&subject.raw_capture_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.raw_capture_count).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.submission_ns_total).*);
}

test "reset clears raw snapshot counters" {
    const old_raw_capture_count = (&subject.raw_capture_count).*;
    const old_raw_capture_ns_total = (&subject.raw_capture_ns_total).*;
    const old_raw_capture_lifetime = subject.TestAccess.raw_capture_lifetime.*;
    defer {
        (&subject.raw_capture_count).* = old_raw_capture_count;
        (&subject.raw_capture_ns_total).* = old_raw_capture_ns_total;
        subject.TestAccess.raw_capture_lifetime.* = old_raw_capture_lifetime;
    }

    (&subject.raw_capture_count).* = 3;
    (&subject.raw_capture_ns_total).* = 7;
    subject.TestAccess.raw_capture_lifetime.* = .{ .count = 8, .total_ns = 20 };
    resetState();

    try std.testing.expectEqual(@as(u64, 0), (&subject.raw_capture_count).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.raw_capture_ns_total).*);
    try std.testing.expectEqual(RawCaptureStats{ .count = 0, .total_ns = 0 }, rawCaptureStats());
}

test "stage timing is disabled by default without extra callback clocks" {
    const old_blit_stage_timing_enabled = (&subject.blit_stage_timing_enabled).*;
    const old_test_now_ns = subject.TestAccess.test_now_ns.*;
    const old_test_now_ns_calls = subject.TestAccess.test_now_ns_calls.*;
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_pixel_format = libretro.env_state.pixel_format;
    const old_skip_frame = (&subject.skip_frame).*;
    const old_ff_suppress_present = (&subject.ff_suppress_present).*;
    const old_ff_active = ff.ff_active;
    const old_active_osd = osd.active_osd;
    defer {
        (&subject.blit_stage_timing_enabled).* = old_blit_stage_timing_enabled;
        subject.TestAccess.test_now_ns.* = old_test_now_ns;
        subject.TestAccess.test_now_ns_calls.* = old_test_now_ns_calls;
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.mmap_ptr = old_mmap_ptr;
        libretro.env_state.pixel_format = old_pixel_format;
        (&subject.skip_frame).* = old_skip_frame;
        (&subject.ff_suppress_present).* = old_ff_suppress_present;
        ff.ff_active = old_ff_active;
        osd.active_osd = old_active_osd;
    }

    try std.testing.expect(!(&subject.blit_stage_timing_enabled).*);
    subject.TestAccess.test_now_ns.* = 0;
    subject.TestAccess.test_now_ns_calls.* = 0;
    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    framebuffer.fb_fd = 0;
    framebuffer.db_enabled = false;
    framebuffer.mmap_ptr = mapped.ptr;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    (&subject.skip_frame).* = false;
    (&subject.ff_suppress_present).* = false;
    ff.ff_active = false;
    osd.active_osd = .none;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u32, 2), subject.TestAccess.test_now_ns_calls.*);
}

test "enabled stage timing accumulates every callback stage" {
    const timestamps = [_]u64{ 0, 10, 20, 30, 50, 60, 90, 100, 140, 150, 200, 210, 270, 280 };
    const old_blit_stage_timing_enabled = (&subject.blit_stage_timing_enabled).*;
    const old_test_now_ns = subject.TestAccess.test_now_ns.*;
    const old_test_now_ns_calls = subject.TestAccess.test_now_ns_calls.*;
    const old_test_now_ns_sequence = subject.TestAccess.test_now_ns_sequence.*;
    const old_test_now_ns_sequence_index = subject.TestAccess.test_now_ns_sequence_index.*;
    const old_fb_fd = framebuffer.fb_fd;
    const old_db_enabled = framebuffer.db_enabled;
    const old_mmap_ptr = framebuffer.mmap_ptr;
    const old_pixel_format = libretro.env_state.pixel_format;
    const old_skip_frame = (&subject.skip_frame).*;
    const old_ff_suppress_present = (&subject.ff_suppress_present).*;
    const old_ff_active = ff.ff_active;
    const old_active_osd = osd.active_osd;
    const old_blit_ns_total = (&subject.blit_ns_total).*;
    const old_blit_frames = (&subject.blit_frames).*;
    const old_scale_ns_total = (&subject.scale_ns_total).*;
    const old_scale_frames = (&subject.scale_frames).*;
    const old_raw_capture_ns_total = (&subject.raw_capture_ns_total).*;
    const old_submission_ns_total = (&subject.submission_ns_total).*;
    defer {
        (&subject.blit_stage_timing_enabled).* = old_blit_stage_timing_enabled;
        subject.TestAccess.test_now_ns.* = old_test_now_ns;
        subject.TestAccess.test_now_ns_calls.* = old_test_now_ns_calls;
        subject.TestAccess.test_now_ns_sequence.* = old_test_now_ns_sequence;
        subject.TestAccess.test_now_ns_sequence_index.* = old_test_now_ns_sequence_index;
        framebuffer.fb_fd = old_fb_fd;
        framebuffer.db_enabled = old_db_enabled;
        framebuffer.mmap_ptr = old_mmap_ptr;
        libretro.env_state.pixel_format = old_pixel_format;
        (&subject.skip_frame).* = old_skip_frame;
        (&subject.ff_suppress_present).* = old_ff_suppress_present;
        ff.ff_active = old_ff_active;
        osd.active_osd = old_active_osd;
        (&subject.blit_ns_total).* = old_blit_ns_total;
        (&subject.blit_frames).* = old_blit_frames;
        (&subject.scale_ns_total).* = old_scale_ns_total;
        (&subject.scale_frames).* = old_scale_frames;
        (&subject.raw_capture_ns_total).* = old_raw_capture_ns_total;
        (&subject.submission_ns_total).* = old_submission_ns_total;
    }

    (&subject.blit_stage_timing_enabled).* = true;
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
    (&subject.skip_frame).* = false;
    (&subject.ff_suppress_present).* = false;
    ff.ff_active = false;
    osd.active_osd = .none;
    (&subject.blit_ns_total).* = 0;
    (&subject.blit_frames).* = 0;
    (&subject.scale_ns_total).* = 0;
    (&subject.scale_frames).* = 0;
    (&subject.raw_capture_ns_total).* = 0;
    (&subject.submission_ns_total).* = 0;

    const pixel: u16 = 0;
    videoRefreshCallback(&pixel, 1, 1, @sizeOf(@TypeOf(pixel)));

    try std.testing.expectEqual(@as(u64, 10), (&subject.blit_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.scale_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.raw_capture_ns_total).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.raw_capture_count).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.submission_ns_total).*);
    try std.testing.expectEqual(@as(u32, 1), (&subject.blit_frames).*);
    try std.testing.expectEqual(@as(u32, 0), (&subject.scale_frames).*);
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

    try std.testing.expectEqualStrings("frame: avg_us=1 max_us=2 budget_us=3 over_budget=4/600 skip_frames=5/600 blit_avg_us=6 scale_avg_us=7 pan_avg_us=8 pan_frames=9 period_avg_us=10 raw_captures=17 raw_capture_avg_us=11 submission_avg_us=12", line);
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

    try std.testing.expect(std.mem.endsWith(u8, line, "raw_captures=0 raw_capture_avg_us=0"));
}

test "settings software fallback consumes pending development screenshots" {
    const old_active_osd = osd.active_osd;
    const old_anim_state = osd.anim_state;
    const old_anim_t = osd.anim_t;
    const old_settings_tile_ready = osd.settings_card_tile_ready;
    const old_io = framebuffer.g_io;
    const old_allocator = framebuffer.g_allocator;
    defer {
        osd.active_osd = old_active_osd;
        osd.anim_state = old_anim_state;
        osd.anim_t = old_anim_t;
        osd.settings_card_tile_ready = old_settings_tile_ready;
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
    osd.active_osd = .settings;
    osd.anim_state = .held_visible;
    osd.anim_t = 1.0;
    if (!osd.settings_card_tile_ready) {
        @memset(&osd.settings_card_tile, z2d.pixel.ARGB{ .b = 0x10, .g = 0x20, .r = 0x30, .a = 0xff });
        osd.settings_card_tile_ready = true;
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
        var mi_gfx_plan_calls: usize = 0;

        /// Clears recorded shutdown events and presentation call counts.
        pub fn reset() void {
            event_count = 0;
            video_refresh_calls = 0;
            mi_gfx_plan_calls = 0;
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
        pub fn tryBuildMiGfxFramePlan() void {
            mi_gfx_plan_calls += 1;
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
    try std.testing.expectEqual(@as(usize, 0), Spy.mi_gfx_plan_calls);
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
        .gfx_submit_plan = Worker.firstPlan,
        .gfx_context = @ptrCast(&Worker.first_started),
    });
    while (!Worker.first_started.load(.acquire)) std.atomic.spinLoopHint();
    Worker.blit.submit(1, .{
        .ptr = &framebuffer.pixel_bufs[1],
        .len = 1,
        .gfx_submit_plan = Worker.queuedPlan,
        .gfx_context = @ptrCast(&Worker.queued_submits),
    });

    var middle = Middle{};
    shutdown_lifecycle.runShutdownVideoLifecycle(Worker, true, false, "shutdown.screenshot", &middle);

    try std.testing.expect(Worker.frame_save_saw_queued_frame);
}

test "CRT shutdown source prefers the displayed mapped page" {
    const old_active = subject.TestAccess.mi_gfx_active.*.load(.acquire);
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
        subject.TestAccess.mi_gfx_active.*.store(old_active, .release);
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
    subject.TestAccess.mi_gfx_active.*.store(false, .release);
    subject.TestAccess.test_now_ns_sequence.* = &[_]u64{ 0, 300_000_000, 300_000_000, 500_000_000 };
    subject.TestAccess.test_now_ns_sequence_index.* = 0;

    renderCrtShutdown();

    try std.testing.expectEqualSlices(u8, mapped[displayed_first..][0..row_bytes], framebuffer.anim_source[0..row_bytes]);
    try std.testing.expectEqualSlices(
        u8,
        mapped[displayed_last..][0..row_bytes],
        framebuffer.anim_source[(device.config.screen_height - 1) * row_bytes ..][0..row_bytes],
    );
}

test "MI_GFX bilinear plans resize native pixels into the viewport" {
    const source_pixel: u32 = 0;
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(
        &lease,
        .{
            .frame = .{
                .bytes = @ptrCast(&source_pixel),
                .width = 320,
                .height = 240,
                .pitch = 320 * 4,
                .bytes_per_pixel = 4,
                .format = .xrgb8888,
            },
            .back = 0,
            .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
            .x_offset = 12,
            .y_offset = 20,
            .draw_w = 640,
            .draw_h = 480,
            .safe_w = 640,
            .safe_h = 480,
            .filter = .bilinear,
        },
        .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = 320, .height = 240, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * 240 * 4 },
        },
    ));

    const primary = lease.plan.ops[1].primary;
    try std.testing.expectEqual(@as(u32, 320), primary.source.width);
    try std.testing.expectEqual(@as(u32, 240), primary.source.height);
    try std.testing.expectEqual(@as(u32, 100), primary.dst_x);
    try std.testing.expectEqual(@as(u32, 60), primary.dst_y);
    try std.testing.expectEqual(@as(u32, 640), primary.dst_w);
    try std.testing.expectEqual(@as(u32, 480), primary.dst_h);
    try std.testing.expect(primary.rotation == .rotate_180);
}

test "hardware bilinear staging preserves native pixels without calling the CPU scaler" {
    const pixels = [_]u32{ 0x00112233, 0x00445566 };
    var lease: mi_gfx.FrameLease = .{};
    var staging: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    const input = MiGfxFrameInput{ .frame = .{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 }, .back = 0, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .x_offset = 0, .y_offset = 0, .draw_w = 3, .draw_h = 1, .safe_w = 3, .safe_h = 1, .filter = .bilinear };
    const resources = MiGfxPlanResources{
        .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
        .core_source = .{ .kind = .staging, .padd = 0, .width = 2, .height = 1, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * 4 },
    };
    try std.testing.expect(buildMiGfxPlanThenStageCore(&lease, input, resources, &staging, rejectCpuScaling));
    try std.testing.expectEqualSlices(u32, &.{ 0xff112233, 0xff445566 }, staging[0..2]);
}

test "hardware sharp bilinear stages integer pixels without calling the CPU scaler" {
    const pixels = [_]u32{ 0x00112233, 0x00445566 };
    var lease: mi_gfx.FrameLease = .{};
    var staging: [device.config.screen_width * device.config.screen_height]u32 = undefined;
    const input = MiGfxFrameInput{ .frame = .{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 }, .back = 0, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .x_offset = 0, .y_offset = 0, .draw_w = 5, .draw_h = 1, .safe_w = 5, .safe_h = 1, .filter = .sharp_bilinear };
    const resources = MiGfxPlanResources{
        .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
        .core_source = .{ .kind = .staging, .padd = 0, .width = 4, .height = 1, .stride_bytes = device.config.screen_width * 4, .used_bytes = device.config.screen_width * 4 },
    };
    try std.testing.expect(buildMiGfxPlanThenStageCore(&lease, input, resources, &staging, rejectCpuScaling));
    try std.testing.expectEqualSlices(u32, &.{ 0xff112233, 0xff112233, 0xff445566, 0xff445566 }, staging[0..4]);
}

fn rejectCpuScaling(_: []u32, _: NeonCoreInput) bool {
    return false;
}

test "failed hardware bilinear submission rescales native staging before presentation" {
    resetState();
    defer resetState();
    const mapped = try std.testing.allocator.alloc(u8, buf_size);
    defer std.testing.allocator.free(mapped);
    const pixels = [_]u32{ 0xff000000, 0xffffffff, 0, 0 };
    var lease: mi_gfx.FrameLease = .{};
    try std.testing.expect(buildMiGfxFramePlan(&lease, .{
        .frame = .{ .bytes = @ptrCast(&pixels), .width = 2, .height = 1, .pitch = 8, .bytes_per_pixel = 4, .format = .xrgb8888 },
        .back = 0,
        .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888,
        .x_offset = 0,
        .y_offset = 0,
        .draw_w = 3,
        .draw_h = 1,
        .safe_w = 3,
        .safe_h = 1,
        .filter = .bilinear,
    }, .{
        .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
        .core_source = .{ .kind = .staging, .padd = 0, .width = 2, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
    }));
    const old_fb = .{
        .fb_fd = framebuffer.fb_fd,
        .mmap_ptr = framebuffer.mmap_ptr,
        .mmap_size = framebuffer.mmap_size,
        .fb_line_length = framebuffer.fb_line_length,
        .db_var_info = framebuffer.db_var_info,
        .db_page = framebuffer.db_page,
    };
    defer inline for (std.meta.fields(@TypeOf(old_fb))) |field| {
        @field(framebuffer.*, field.name) = @field(old_fb, field.name);
    };
    const old_active = subject.TestAccess.mi_gfx_active.*.load(.acquire);
    defer subject.TestAccess.mi_gfx_active.*.store(old_active, .release);
    framebuffer.fb_fd = 0;
    framebuffer.mmap_ptr = mapped.ptr;
    framebuffer.mmap_size = mapped.len;
    framebuffer.fb_line_length = device.config.screen_width * 4;
    framebuffer.db_var_info.yres = device.config.screen_height;
    framebuffer.db_var_info.yres_virtual = device.config.screen_height;
    var job = fb_mod.BlitJob{ .ptr = &framebuffer.pixel_bufs[0], .len = buf_size, .gfx_callback_page = 0, .gfx_context = @ptrCast(&lease) };
    try std.testing.expect(presentMiGfxFailureFallback(&job, std.mem.sliceAsBytes(&pixels), 16));
    const actual = std.mem.bytesAsSlice(u32, mapped);
    for ([_]u32{ 0xffffffff, 0xff808080, 0xff000000 }, actual[actual.len - 3 ..]) |expected, pixel| try std.testing.expectEqual(expected, pixel);
}

test "failed CRT hardware submissions retain captured beam gaps" {
    resetState();
    defer resetState();
    const old_fb = .{ .fb_fd = framebuffer.fb_fd, .mmap_ptr = framebuffer.mmap_ptr };
    defer {
        framebuffer.fb_fd = old_fb.fb_fd;
        framebuffer.mmap_ptr = old_fb.mmap_ptr;
    }
    framebuffer.fb_fd = -1;
    framebuffer.mmap_ptr = null;
    const staged = try std.testing.allocator.alloc(u32, device.config.screen_width * device.config.screen_height);
    defer std.testing.allocator.free(staged);
    @memset(staged, 0xffffffff);
    const frame = SoftwareFrame{ .bytes = @ptrCast(staged.ptr), .width = 1, .height = 1, .pitch = 4, .bytes_per_pixel = 4, .format = .xrgb8888 };
    for ([_]osd.ScalingFilter{ .nearest, .bilinear }) |selected_filter| {
        var lease: mi_gfx.FrameLease = .{};
        const native = selected_filter != .nearest;
        const source_width: u32 = if (native) 1 else device.config.screen_width;
        const source_height: u32 = if (native) 1 else device.config.screen_height;
        const stride: u32 = if (native) 16 else device.config.screen_width * 4;
        try std.testing.expect(buildMiGfxFramePlan(&lease, .{ .frame = frame, .back = 0, .format = libretro.RETRO_PIXEL_FORMAT_XRGB8888, .x_offset = 0, .y_offset = 0, .draw_w = 3, .draw_h = 4, .safe_w = 3, .safe_h = 4, .filter = selected_filter }, .{
            .clear_source = .{ .kind = .clear, .padd = 0, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 },
            .core_source = .{ .kind = .staging, .padd = 0, .width = source_width, .height = source_height, .stride_bytes = stride, .used_bytes = stride * source_height },
            .effect_source = .{ .kind = .scanline, .padd = 0, .width = 1, .height = 4, .stride_bytes = 16, .used_bytes = 64 },
            .effect = .crt,
        }));
        video_state.effect.active = .off;
        var job = fb_mod.BlitJob{ .ptr = &framebuffer.pixel_bufs[0], .len = buf_size, .gfx_callback_page = 0, .gfx_context = @ptrCast(&lease) };
        try std.testing.expect(presentMiGfxFailureFallback(&job, std.mem.sliceAsBytes(staged), stride));
        const output = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
        try std.testing.expectEqual(@as(u32, 0xffededed), output[output.len - 1]);
        try std.testing.expectEqual(@as(u32, 0xfffdfdfd), output[output.len - 1 - device.config.screen_width]);
    }
}

test "settings background reuses composed pixels until display settings change" {
    resetState();
    defer resetState();
    const old_osd = osd.active_osd;
    defer osd.active_osd = old_osd;
    osd.active_osd = .none;
    subject.TestAccess.mi_gfx_active.*.store(false, .release);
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

    subject.setScalingFilter(.bilinear);
    compositeAndSubmitSettingsFrame();
    try std.testing.expectEqual(@as(u32, 0xff445566), pixels[center]);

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
