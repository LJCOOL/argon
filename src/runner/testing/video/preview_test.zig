//! Exercises video preview behavior and regression cases.

const fixtures = @import("fixtures.zig");
const OsdTile = fixtures.OsdTile;
const OverlaySpan = fixtures.OverlaySpan;
const SETTINGS_CARD_X_LOGICAL = fixtures.SETTINGS_CARD_X_LOGICAL;
const activeOsdState = fixtures.activeOsdState;
const activeOsdTile = fixtures.activeOsdTile;
const tileRect = fixtures.tileRect;
const visibleOsdTile = fixtures.visibleOsdTile;
const core_frame = fixtures.core_frame;
const device = fixtures.device;
const framebuffer = fixtures.framebuffer;
const libretro = fixtures.libretro;
const osd = fixtures.osd;
const osd_state = fixtures.osd_state;
const resetState = fixtures.resetState;
const scale_state = fixtures.scale_state;
const std = fixtures.std;
const subject = fixtures.subject;
const video_state = fixtures.video_state;

const display_effect = subject.TestAccess.display_effect;

const renderCorePreviewWithSettings = subject.renderCorePreviewWithSettings;

const prepareSettingsBackground = subject.TestAccess.prepareSettingsBackground;

test "DS settings preview recomposes retained screens when the layout changes" {
    resetState();
    defer resetState();
    const old_format = libretro.env_state.pixel_format;
    defer libretro.env_state.pixel_format = old_format;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const top = try std.testing.allocator.alloc(u32, 256 * 192);
    defer std.testing.allocator.free(top);
    const bottom = try std.testing.allocator.alloc(u32, 256 * 192);
    defer std.testing.allocator.free(bottom);
    @memset(top, 0xff000000);
    @memset(bottom, 0xffffffff);
    subject.requestRawSnapshot();
    const native: libretro.DsNativeFrame = .{ .version = 1, .top = top.ptr, .bottom = bottom.ptr };
    try std.testing.expect(subject.presentNativeDs(&native));
    const offset = (192 * 512 + 256) * 4;
    try std.testing.expectEqual(@as(u32, 0xff808080), std.mem.readInt(u32, osd_state.raw_core_buf[offset..][0..4], .little));
    subject.setDsLayout(.single_screen);
    try std.testing.expectEqual(@as(u32, 0xff000000), std.mem.readInt(u32, osd_state.raw_core_buf[offset..][0..4], .little));
    subject.setDsLayout(.pip);
    try std.testing.expectEqual(@as(u32, 0xff808080), std.mem.readInt(u32, osd_state.raw_core_buf[offset..][0..4], .little));
    subject.setDsLayout(.single_screen);
    subject.toggleDsScreens();
    try std.testing.expectEqual(@as(u32, 0xffffffff), std.mem.readInt(u32, osd_state.raw_core_buf[offset..][0..4], .little));
}

test "settings scaling uses retained dimensions after changing modes" {
    resetState();
    defer resetState();

    const source = [_]u32{ 0x00112233, 0x00445566, 0x00778899, 0x00aabbcc };
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_w = 2;
    osd_state.raw_core_h = 2;
    osd_state.raw_core_pitch = 2 * @sizeOf(u32);
    osd_state.raw_core_format = .xrgb8888;
    @memcpy(osd_state.raw_core_buf[0..@sizeOf(@TypeOf(source))], std.mem.asBytes(&source));

    for ([_]osd.ScaleMode{ .stretch, .fit, .integer }) |mode| {
        subject.setScaleParams(mode, null, .{
            .base_width = 4,
            .base_height = 4,
            .max_width = 4,
            .max_height = 4,
            .aspect_ratio = 1,
        });
        subject.compositeAndSubmitSettingsFrame();

        const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[0][0..]);
        const x = device.config.screen_width - 1 - scale_state.scale_x_off - scale_state.scale_draw_w / 4;
        const y = device.config.screen_height - 1 - scale_state.scale_y_off;
        try std.testing.expectEqual(@as(u32, 0xff112233), pixels[@as(usize, y) * device.config.screen_width + x]);
        try std.testing.expectEqual(@as(u32, 4), scale_state.base_w);
    }
}

test "launcher preview composes a native frame with temporary settings" {
    const old_scale = scale_state.*;
    const old_effect = video_state.test_state.effect.active;
    const old_overlay_spans = framebuffer.overlay_spans;
    const old_overlay_pixels = framebuffer.overlay_pixels;
    defer {
        scale_state.* = old_scale;
        video_state.test_state.effect.active = old_effect;
        framebuffer.overlay_spans = old_overlay_spans;
        framebuffer.overlay_pixels = old_overlay_pixels;
    }

    scale_state.* = .{};
    @memset(scale_state.col_lut[0..], 17);
    @memset(scale_state.row_lut[0..], 19);
    @memset(scale_state.col_lut_rev[0..], 23);
    scale_state.base_w = 7;
    scale_state.base_h = 9;
    scale_state.scale_draw_w = 11;
    scale_state.scale_draw_h = 13;
    scale_state.last_src_w = 15;
    scale_state.last_src_h = 17;
    const expected_scale = scale_state.*;

    var spans = [_]OverlaySpan{.{
        .dst_offset = device.config.screen_width * device.config.screen_height - 1,
        .len = 1,
        .pixels_offset = 0,
    }};
    var overlay_pixels = [_]u32{0xffff0000};
    framebuffer.overlay_spans = spans[0..];
    framebuffer.overlay_pixels = overlay_pixels[0..];
    video_state.test_state.effect.active = .lcd;

    const frame_pixels = [_]u8{ 0x56, 0x34, 0x12, 0, 0x56, 0x34, 0x12, 0 };
    const frame = core_frame.FrameView{
        .width = 1,
        .height = 2,
        .format = .xrgb8888,
        .pixels = &frame_pixels,
    };
    const pixel_count = device.config.screen_width * device.config.screen_height;
    const destination = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(destination);
    @memset(destination, 0);

    try std.testing.expect(renderCorePreviewWithSettings(
        std.testing.allocator,
        destination,
        .{ .x = 0, .y = 0, .width = device.config.screen_width, .height = device.config.screen_height },
        frame,
        .{ .scale_mode = .stretch, .display_effect = .crt },
    ));

    try std.testing.expectEqual(@as(u32, 0xff000000), destination[0]);
    try std.testing.expectEqual(destination[0], destination[@as(usize, device.config.screen_width) * (device.config.screen_height / 2)]);
    try std.testing.expectEqual(destination[0], destination[pixel_count - 1]);
    try std.testing.expectEqual(expected_scale, scale_state.*);
    try std.testing.expectEqual(display_effect.DisplayEffect.lcd, video_state.test_state.effect.active);
    try std.testing.expectEqual(spans[0..].ptr, framebuffer.overlay_spans.?.ptr);
    try std.testing.expectEqual(overlay_pixels[0..].ptr, framebuffer.overlay_pixels.?.ptr);
}

test "launcher preview composes without a bound game session" {
    video_state.unbind();
    defer video_state.bind(&video_state.test_state);

    const frame_pixels = [_]u8{ 0x56, 0x34, 0x12, 0, 0x56, 0x34, 0x12, 0 };
    const frame = core_frame.FrameView{ .width = 1, .height = 2, .format = .xrgb8888, .pixels = &frame_pixels };
    const pixel_count = device.config.screen_width * device.config.screen_height;
    const destination = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(destination);

    try std.testing.expect(renderCorePreviewWithSettings(
        std.testing.allocator,
        destination,
        .{ .x = 0, .y = 0, .width = device.config.screen_width, .height = device.config.screen_height },
        frame,
        .{ .scale_mode = .stretch, .display_effect = .lcd },
    ));
    try std.testing.expect(video_state.tryCurrent() == null);
}

const CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.CARD_W) / 2;

test "settings card compositor centers and clears its independent bounds" {
    try std.testing.expectEqual(@as(u32, 560), osd.SETTINGS_CARD_TILE_W);
    try std.testing.expectEqual(@as(u32, 312), osd.SETTINGS_CARD_TILE_H);
    try std.testing.expectEqual(
        (device.config.screen_width - osd.SETTINGS_CARD_TILE_W) / 2,
        SETTINGS_CARD_X_LOGICAL,
    );
    try std.testing.expect(SETTINGS_CARD_X_LOGICAL != CARD_X_LOGICAL);
}

test "settings XRGB retained snapshots request a centered animated card" {
    defer osd.resetState();

    osd.get().active_osd = .settings;
    osd.get().anim_state = .held_visible;
    osd.get().anim_t = 0.5;
    osd.get().settings_card_tile_ready = true;
    defer osd.resetState();
    osd.get().settings_hidden = true;
    try std.testing.expect(activeOsdTile() == null);
    osd.get().settings_hidden = false;
    const tile = activeOsdTile() orelse return error.ExpectedSettingsTile;
    const rect = tileRect(visibleOsdTile(activeOsdState())) orelse return error.ExpectedSettingsRect;

    try std.testing.expectEqual(tile.logical_x, rect.x);
    try std.testing.expectEqual(tile.logical_y, rect.y);
    try std.testing.expectEqual(@as(u32, osd.SETTINGS_CARD_TILE_W), rect.width);
    try std.testing.expectEqual(@as(u32, osd.SETTINGS_CARD_TILE_H), rect.height);
}

test "invalid retained settings snapshots cannot populate the background cache" {
    resetState();
    defer resetState();

    scale_state.scale_ready = true;
    scale_state.scale_draw_w = 2;
    scale_state.scale_draw_h = 2;
    osd_state.raw_snapshot_state = .ready;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_w = 2;
    osd_state.raw_core_h = 2;
    osd_state.raw_core_pitch = 1;

    try std.testing.expect(!prepareSettingsBackground());
}

test "temporary preview failures restore active video state" {
    const previous_scale = scale_state.*;
    const previous_effect = video_state.test_state.effect.active;
    const previous_spans = framebuffer.overlay_spans;
    const previous_pixels = framebuffer.overlay_pixels;
    defer {
        scale_state.* = previous_scale;
        video_state.test_state.effect.active = previous_effect;
        framebuffer.overlay_spans = previous_spans;
        framebuffer.overlay_pixels = previous_pixels;
    }
    scale_state.* = std.mem.zeroes(video_state.ScaleState);
    scale_state.scale_ready = true;
    scale_state.scale_draw_w = device.config.screen_width;
    scale_state.scale_draw_h = device.config.screen_height;
    scale_state.base_w = 19;
    scale_state.base_h = 23;
    @memset(&scale_state.col_lut, 7);
    @memset(&scale_state.row_lut, 9);
    @memset(&scale_state.col_lut_rev, 11);
    const expected_scale = scale_state.*;
    video_state.test_state.effect.active = .crt;
    var original_spans = [_]OverlaySpan{.{ .dst_offset = 0, .len = 1, .pixels_offset = 0 }};
    var original_pixels = [_]u32{0x7f123456};
    framebuffer.overlay_spans = &original_spans;
    framebuffer.overlay_pixels = &original_pixels;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "display.png", .data = @embedFile("../../video_overlay_testdata/display_overlay.png") });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "small.png", .data = @embedFile("../../video_overlay_testdata/wrong_size_overlay.png") });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const allocator = std.testing.allocator;
    const display_path = try std.fmt.allocPrintSentinel(allocator, "{s}/display.png", .{root_buf[0..root_len]}, 0);
    defer allocator.free(display_path);
    const small_path = try std.fmt.allocPrintSentinel(allocator, "{s}/small.png", .{root_buf[0..root_len]}, 0);
    defer allocator.free(small_path);
    const missing_path = try std.fmt.allocPrintSentinel(allocator, "{s}/missing.png", .{root_buf[0..root_len]}, 0);
    defer allocator.free(missing_path);
    const bytes = [_]u8{ 0, 0, 255, 0 };
    const frame: core_frame.FrameView = .{ .width = 1, .height = 1, .format = .xrgb8888, .pixels = &bytes };
    var destination: [4]u32 = undefined;
    for (0..5) |scenario| {
        var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = if (scenario == 2) 1 else 0 });
        const use_failure = scenario == 1 or scenario == 2;
        const path = if (scenario == 0) missing_path else if (scenario == 4) small_path else display_path;
        try std.testing.expect(renderCorePreviewWithSettings(
            if (use_failure) failing.allocator() else allocator,
            &destination,
            .{ .x = 0, .y = 0, .width = 2, .height = 2 },
            frame,
            .{ .scale_mode = .fit, .display_effect = .lcd, .overlay_path = path },
        ));
        if (use_failure) try std.testing.expect(failing.has_induced_failure);
        try std.testing.expect(std.meta.eql(expected_scale, scale_state.*));
        try std.testing.expectEqual(display_effect.DisplayEffect.crt, video_state.test_state.effect.active);
        try std.testing.expect(framebuffer.overlay_spans.?.ptr == original_spans[0..].ptr);
        try std.testing.expect(framebuffer.overlay_pixels.?.ptr == original_pixels[0..].ptr);
        try std.testing.expectEqual(@as(u32, 0x7f123456), original_pixels[0]);
        try std.testing.expectEqual(@as(u32, 1), original_spans[0].len);
    }
    var invalid_frame = frame;
    invalid_frame.pixels = &.{};
    try std.testing.expect(!renderCorePreviewWithSettings(allocator, &destination, .{ .x = 0, .y = 0, .width = 2, .height = 2 }, invalid_frame, .{ .scale_mode = .fit }));
    try std.testing.expect(std.meta.eql(expected_scale, scale_state.*));
    try std.testing.expectEqual(display_effect.DisplayEffect.crt, video_state.test_state.effect.active);
    try std.testing.expect(framebuffer.overlay_spans.?.ptr == original_spans[0..].ptr);
    try std.testing.expect(framebuffer.overlay_pixels.?.ptr == original_pixels[0..].ptr);
}

test "CRT preview blends neighboring colors without blurring between rows" {
    resetState();
    defer resetState();
    const pixels = [_]u32{ 0x00ff0000, 0x000000ff, 0x0000ff00, 0x0000ff00 };
    const frame = core_frame.FrameView{ .pixels = std.mem.sliceAsBytes(&pixels), .width = 2, .height = 2, .format = .xrgb8888 };
    var output: [4]u32 = undefined;
    try std.testing.expect(renderCorePreviewWithSettings(std.testing.allocator, &output, .{ .x = 0, .y = 0, .width = 2, .height = 2 }, frame, .{ .scale_mode = .stretch, .display_effect = .crt }));
    try std.testing.expect((output[0] & 255) > 0);
    try std.testing.expect(((output[1] >> 16) & 255) > 0);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), output[2]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), output[3]);
}

test "preview draws no effect under a bilinear filter" {
    const old_scale = scale_state.*;
    const old_effect = video_state.test_state.effect.active;
    defer {
        scale_state.* = old_scale;
        video_state.test_state.effect.active = old_effect;
    }
    video_state.test_state.effect.active = .lcd;

    const frame_pixels = [_]u8{ 0x56, 0x34, 0x12, 0, 0x10, 0x20, 0x30, 0 };
    const frame = core_frame.FrameView{ .width = 1, .height = 2, .format = .xrgb8888, .pixels = &frame_pixels };
    const pixel_count = device.config.screen_width * device.config.screen_height;
    const with_effect = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(with_effect);
    const without_effect = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(without_effect);
    @memset(with_effect, 0);
    @memset(without_effect, 0);
    const rect: subject.PreviewRect = .{ .x = 0, .y = 0, .width = device.config.screen_width, .height = device.config.screen_height };

    try std.testing.expect(renderCorePreviewWithSettings(std.testing.allocator, with_effect, rect, frame, .{ .scale_mode = .stretch, .scaling_filter = .bilinear, .display_effect = .crt }));
    try std.testing.expect(renderCorePreviewWithSettings(std.testing.allocator, without_effect, rect, frame, .{ .scale_mode = .stretch, .scaling_filter = .bilinear, .display_effect = .off }));
    try std.testing.expectEqualSlices(u32, without_effect, with_effect);
    try std.testing.expectEqual(display_effect.DisplayEffect.lcd, video_state.test_state.effect.active);
}

test "integer-scaled LCD preview draws grid lines only on cell boundaries" {
    video_state.unbind();
    defer video_state.bind(&video_state.test_state);
    var frame_pixels: [160 * 144 * 4]u8 = undefined;
    @memset(&frame_pixels, 0x80);
    const frame = core_frame.FrameView{ .width = 160, .height = 144, .format = .xrgb8888, .pixels = &frame_pixels };
    const width = device.config.screen_width;
    const height = device.config.screen_height;
    const destination = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(destination);
    try std.testing.expect(renderCorePreviewWithSettings(std.testing.allocator, destination, .{ .x = 0, .y = 0, .width = width, .height = height }, frame, .{ .scale_mode = .integer, .display_effect = .lcd }));

    const scale: u32 = @min(width / 160, height / 144);
    const x0 = (width - 160 * scale) / 2;
    const y0 = (height - 144 * scale) / 2;
    const row = (y0 + 10 * scale + 1) * width;
    const grid = destination[row + x0 + 10 * scale];
    const interior = destination[row + x0 + 10 * scale + 1];
    try std.testing.expect(grid != interior);
    try std.testing.expect((grid >> 8 & 0xff) < (interior >> 8 & 0xff));
}

test "LCD preview stripes vary within each source pixel" {
    video_state.unbind();
    defer video_state.bind(&video_state.test_state);
    var frame_pixels: [160 * 144 * 4]u8 = undefined;
    @memset(&frame_pixels, 0x80);
    const frame = core_frame.FrameView{ .width = 160, .height = 144, .format = .xrgb8888, .pixels = &frame_pixels };
    const width = device.config.screen_width;
    const height = device.config.screen_height;
    const destination = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(destination);
    try std.testing.expect(renderCorePreviewWithSettings(std.testing.allocator, destination, .{ .x = 0, .y = 0, .width = width, .height = height }, frame, .{ .scale_mode = .integer, .display_effect = .lcd }));

    const scale: u32 = @min(width / 160, height / 144);
    const x0 = (width - 160 * scale) / 2;
    const y0 = (height - 144 * scale) / 2;
    const row = (y0 + 10 * scale + 1) * width;
    const first_interior = destination[row + x0 + 10 * scale + 1];
    const second_interior = destination[row + x0 + 10 * scale + 2];
    try std.testing.expect(first_interior != second_interior);
}

test "overscale preview crops source rows instead of squashing them" {
    video_state.unbind();
    defer video_state.bind(&video_state.test_state);
    var frame_pixels: [160 * 144 * 4]u8 = undefined;
    for (0..144) |source_row| @memset(frame_pixels[source_row * 160 * 4 ..][0 .. 160 * 4], @intCast(source_row));
    const frame = core_frame.FrameView{ .width = 160, .height = 144, .format = .xrgb8888, .pixels = &frame_pixels };
    const width = device.config.screen_width;
    const height = device.config.screen_height;
    const destination = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(destination);
    try std.testing.expect(renderCorePreviewWithSettings(std.testing.allocator, destination, .{ .x = 0, .y = 0, .width = width, .height = height }, frame, .{ .scale_mode = .overscale }));

    const x0 = (width - 640) / 2;
    try std.testing.expectEqual(@as(u32, 2), destination[x0] & 0xff);
    try std.testing.expectEqual(@as(u32, 141), destination[(height - 1) * width + x0] & 0xff);
    try std.testing.expectEqual(@as(u32, 0xff000000), destination[x0 - 1]);
}

test "overscale LCD preview repeats the same stripes in every source pixel" {
    video_state.unbind();
    defer video_state.bind(&video_state.test_state);
    var frame_pixels: [160 * 144 * 4]u8 = undefined;
    @memset(&frame_pixels, 0x80);
    const frame = core_frame.FrameView{ .width = 160, .height = 144, .format = .xrgb8888, .pixels = &frame_pixels };
    const width = device.config.screen_width;
    const height = device.config.screen_height;
    const destination = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(destination);
    try std.testing.expect(renderCorePreviewWithSettings(std.testing.allocator, destination, .{ .x = 0, .y = 0, .width = width, .height = height }, frame, .{ .scale_mode = .overscale, .display_effect = .lcd }));

    const x0 = (width - 640) / 2;
    const row = (10 * 4 + 2) * width;
    for (0..4) |offset| {
        try std.testing.expectEqual(destination[row + x0 + 40 + offset], destination[row + x0 + 44 + offset]);
        try std.testing.expectEqual(destination[row + x0 + 40 + offset], destination[row + x0 + 48 + offset]);
    }
}
