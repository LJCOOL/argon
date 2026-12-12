//! Exercises video state behavior and regression cases.

const subject = @import("video_state.zig");
const FramebufferState = subject.FramebufferState;
const RawCoreFormat = subject.RawCoreFormat;
const RawSnapshotState = subject.RawSnapshotState;
const display_effect = subject.TestAccess.display_effect;
const resetState = subject.resetState;
const std = @import("std");
const device = @import("device");
const scale = @import("scale.zig");
const osd = @import("osd");

test "framebuffer state stores accent beside background and foreground" {
    const state: FramebufferState = .{
        .g_osd_bg = 0xff101010,
        .g_osd_fg = 0xfff0f0f0,
        .g_osd_accent = 0xffe94560,
    };

    try std.testing.expectEqual(@as(u32, 0xff101010), state.g_osd_bg);
    try std.testing.expectEqual(@as(u32, 0xfff0f0f0), state.g_osd_fg);
    try std.testing.expectEqual(@as(u32, 0xffe94560), state.g_osd_accent);
}

test "reset clears selected display effect and raw snapshot metadata" {
    const old_active = (&subject.test_state.effect).*.active;
    const old_raw_core_w = (&subject.test_state.osd_state).*.raw_core_w;
    const old_raw_core_h = (&subject.test_state.osd_state).*.raw_core_h;
    const old_raw_core_format = (&subject.test_state.osd_state).*.raw_core_format;
    const old_raw_core_pitch = (&subject.test_state.osd_state).*.raw_core_pitch;
    const old_raw_snapshot_state = (&subject.test_state.osd_state).*.raw_snapshot_state;
    defer {
        (&subject.test_state.effect).*.active = old_active;
        (&subject.test_state.osd_state).*.raw_core_w = old_raw_core_w;
        (&subject.test_state.osd_state).*.raw_core_h = old_raw_core_h;
        (&subject.test_state.osd_state).*.raw_core_format = old_raw_core_format;
        (&subject.test_state.osd_state).*.raw_core_pitch = old_raw_core_pitch;
        (&subject.test_state.osd_state).*.raw_snapshot_state = old_raw_snapshot_state;
    }

    (&subject.test_state.effect).*.active = .crt;
    (&subject.test_state.osd_state).*.raw_core_w = 320;
    (&subject.test_state.osd_state).*.raw_core_h = 240;
    (&subject.test_state.osd_state).*.raw_core_format = .rgb565;
    (&subject.test_state.osd_state).*.raw_core_pitch = 640;
    (&subject.test_state.osd_state).*.raw_snapshot_state = .ready;

    resetState(&subject.test_state);

    try std.testing.expectEqual(display_effect.DisplayEffect.off, (&subject.test_state.effect).*.active);
    try std.testing.expectEqual(@as(u32, 0), (&subject.test_state.osd_state).*.raw_core_w);
    try std.testing.expectEqual(@as(u32, 0), (&subject.test_state.osd_state).*.raw_core_h);
    try std.testing.expectEqual(RawCoreFormat.xrgb8888, (&subject.test_state.osd_state).*.raw_core_format);
    try std.testing.expectEqual(@as(usize, 0), (&subject.test_state.osd_state).*.raw_core_pitch);
    try std.testing.expectEqual(RawSnapshotState.empty, (&subject.test_state.osd_state).*.raw_snapshot_state);
}

test "reset clears a pending raw snapshot" {
    const old_state = (&subject.test_state.osd_state).*.raw_snapshot_state;
    defer (&subject.test_state.osd_state).*.raw_snapshot_state = old_state;

    (&subject.test_state.osd_state).*.raw_snapshot_state = .requested;
    resetState(&subject.test_state);

    try std.testing.expectEqual(RawSnapshotState.empty, (&subject.test_state.osd_state).*.raw_snapshot_state);
}

test "physical column lookup follows each orientation" {
    // Quarter-turned panels' presenters turn whole logical frames, so their lookup stays logical.
    inline for ([_]device.PanelOrientation{ .upright, .rotated_180, .rotated_90, .rotated_270 }) |orientation| {
        const logical = [_]u32{ 10, 20, 30, 40 };
        var physical: [4]u32 = undefined;
        scale.fillPhysicalColumnLut(orientation, &physical, &logical, 4);
        const expected = if (orientation == .rotated_180) [_]u32{ 40, 30, 20, 10 } else [_]u32{ 10, 20, 30, 40 };
        try std.testing.expectEqualSlices(u32, &expected, &physical);
    }
}

test "video refresh callback without a bound state leaves state untouched" {
    const video = @import("video.zig");
    var state: subject.State = .{};
    state.osd_state.raw_snapshot_state = .requested;
    state.flags.skip_frame = true;
    subject.bind(&state);
    subject.unbind();
    defer subject.bind(&subject.test_state);
    var pixel = [_]u32{0xff112233};

    video.videoRefreshCallback(&pixel, 1, 1, 4);

    try std.testing.expect(subject.tryCurrent() == null);
    try std.testing.expectEqual(RawSnapshotState.requested, state.osd_state.raw_snapshot_state);
    try std.testing.expect(state.flags.skip_frame);
    try std.testing.expectEqual(@as(u32, 0), state.osd_state.raw_core_w);
    try std.testing.expectEqual(@as(u64, 0), state.perf.scale_ns_total);
    try std.testing.expectEqual(@as(u32, 0), state.perf.scale_frames);
}

test "effective filter follows scale mode" {
    var s: subject.ScaleState = .{};
    s.mode = .integer;
    try std.testing.expectEqual(osd.ScalingFilter.nearest, s.effectiveFilter());
    s.mode = .overscale;
    try std.testing.expectEqual(osd.ScalingFilter.nearest, s.effectiveFilter());
    s.mode = .fit;
    try std.testing.expectEqual(osd.ScalingFilter.sharp_bilinear, s.effectiveFilter());
    s.mode = .stretch;
    try std.testing.expectEqual(osd.ScalingFilter.sharp_bilinear, s.effectiveFilter());
}

test "drawn effect is off outside integer mode and keeps the saved effect" {
    var state: subject.State = .{};
    state.effect.active = .crt;
    state.scale.mode = .fit;
    try std.testing.expectEqual(display_effect.DisplayEffect.off, subject.drawnEffect(&state));
    try std.testing.expectEqual(display_effect.DisplayEffect.crt, state.effect.active);

    state.scale.mode = .integer;
    try std.testing.expectEqual(display_effect.DisplayEffect.crt, subject.drawnEffect(&state));
}

test "overscale GB on 752x560 is 4x with vertical crop" {
    const r = scale.computeOverscaleRect(160, 144, 752, 560);
    try std.testing.expectEqual(@as(u32, 640), r.draw_w);
    try std.testing.expectEqual(@as(u32, 560), r.draw_h);
    try std.testing.expectEqual(@as(u32, 56), r.x_off);
    try std.testing.expectEqual(@as(u32, 0), r.y_off);
    try std.testing.expectEqual(@as(u32, 640), r.full_w);
    try std.testing.expectEqual(@as(u32, 576), r.full_h);
    try std.testing.expectEqual(@as(u32, 0), r.crop_x);
    try std.testing.expectEqual(@as(u32, 8), r.crop_y);
}

test "overscale equals integer when source divides screen" {
    const r = scale.computeOverscaleRect(376, 280, 752, 560);
    try std.testing.expectEqual(@as(u32, 752), r.draw_w);
    try std.testing.expectEqual(@as(u32, 560), r.draw_h);
    try std.testing.expectEqual(@as(u32, 0), r.crop_x + r.crop_y);
}

test "overscale lookups skip cropped rows and reset outside overscale" {
    var state: subject.State = .{};
    subject.bind(&state);
    defer subject.unbind();
    const geo: @import("libretro").c.retro_game_geometry = .{ .base_width = 160, .base_height = 144, .max_width = 160, .max_height = 144, .aspect_ratio = 0 };
    scale.setScaleParams(.overscale, null, geo);
    try std.testing.expectEqual(@as(u32, 8), state.scale.crop_y);
    try std.testing.expectEqual(@as(u32, 2), state.scale.row_lut[0]);
    try std.testing.expectEqual(@as(u32, 141), state.scale.row_lut[559]);
    try std.testing.expectEqual(@as(u32, 0), state.scale.col_lut[0]);
    try std.testing.expectEqual(@as(u32, 159), state.scale.col_lut[639]);

    try std.testing.expect(scale.refreshLutsForSourceDimensions(256, 224));
    const r = scale.computeOverscaleRect(256, 224, 752, 560);
    try std.testing.expectEqual(r.crop_x, state.scale.crop_x);
    try std.testing.expectEqual(r.crop_y, state.scale.crop_y);
    try std.testing.expectEqual(r.draw_w, state.scale.scale_draw_w);

    scale.setScaleParams(.fit, null, geo);
    try std.testing.expectEqual(@as(u32, 0), state.scale.crop_x);
    try std.testing.expectEqual(@as(u32, 0), state.scale.crop_y);
}

test "integer rect follows a frame size change" {
    var state: subject.State = .{};
    subject.bind(&state);
    defer subject.unbind();
    const geo: @import("libretro").c.retro_game_geometry = .{ .base_width = 320, .base_height = 240, .max_width = 640, .max_height = 480, .aspect_ratio = 0 };
    scale.setScaleParams(.integer, null, geo);
    try std.testing.expect(scale.refreshLutsForSourceDimensions(512, 240));
    const r = scale.computeIntegerRect(512, 240);
    try std.testing.expectEqual(r.draw_w, state.scale.scale_draw_w);
    try std.testing.expectEqual(r.draw_h, state.scale.scale_draw_h);
    try std.testing.expectEqual(r.x_off, state.scale.scale_x_off);
    try std.testing.expectEqual(r.y_off, state.scale.scale_y_off);
}

test "integer rect clamps a frame wider than the screen" {
    const r = scale.computeIntegerRect(1024, 480);
    try std.testing.expectEqual(@as(u32, 752), r.draw_w);
    try std.testing.expectEqual(@as(u32, 0), r.x_off);
    try std.testing.expectEqual(@as(u32, 480), r.draw_h);
    try std.testing.expectEqual(@as(u32, 40), r.y_off);
}

test "integer crops a frame wider than the screen at 1x" {
    var state: subject.State = .{};
    subject.bind(&state);
    defer subject.unbind();
    const geo: @import("libretro").c.retro_game_geometry = .{ .base_width = 320, .base_height = 240, .max_width = 1024, .max_height = 480, .aspect_ratio = 0 };
    scale.setScaleParams(.integer, null, geo);
    try std.testing.expect(scale.refreshLutsForSourceDimensions(1024, 480));
    try std.testing.expectEqual(@as(u32, 752), state.scale.scale_draw_w);
    try std.testing.expectEqual(@as(u32, 1024), state.scale.full_w);
    try std.testing.expectEqual(@as(u32, 136), state.scale.crop_x);
    try std.testing.expectEqual(@as(u32, 136), state.scale.col_lut[0]);
    try std.testing.expectEqual(@as(u32, 887), state.scale.col_lut[751]);
}

const SharedScreenFake = struct {
    info: @import("fb").FbVarScreenInfo,
    pans: u32 = 0,
    last_yoffset: u32 = 0,
    fn getVar(context: *anyopaque, out: *@import("fb").FbVarScreenInfo) bool {
        const self: *SharedScreenFake = @ptrCast(@alignCast(context));
        out.* = self.info;
        return true;
    }
    fn pan(context: *anyopaque, info: *const @import("fb").FbVarScreenInfo) bool {
        const self: *SharedScreenFake = @ptrCast(@alignCast(context));
        self.pans += 1;
        self.last_yoffset = info.yoffset;
        return true;
    }
};

test "runner adopts a three-page shared screen and close leaves it mapped" {
    const video_display = @import("video_display.zig");
    const video = @import("video.zig");
    var state: subject.State = .{};
    subject.bind(&state);
    defer subject.bind(&subject.test_state);
    const fb = &state.framebuffer;
    fb.active_pages = 3;

    var info = std.mem.zeroes(@import("fb").FbVarScreenInfo);
    info.xres = 4;
    info.yres = 2;
    info.xres_virtual = 4;
    info.yres_virtual = 6;
    info.bits_per_pixel = 32;
    var memory = [_]u8{0x5a} ** (16 * 6);
    var fake = SharedScreenFake{ .info = info };
    const seam: device.display.Fb = .{ .context = &fake, .getVarFn = SharedScreenFake.getVar, .panFn = SharedScreenFake.pan, .mapped = &memory, .line_length = 16 };

    try std.testing.expect(video_display.adoptSharedScreen(seam));
    try std.testing.expectEqual(@as(u32, 3), fb.active_pages);
    try std.testing.expectEqual(@as(usize, memory.len), fb.mmap_size);
    try std.testing.expectEqual(@intFromPtr(&memory), @intFromPtr(fb.mmap_ptr.?));
    try std.testing.expectEqual(@as(usize, 32), fb.mmap_page_stride);
    try std.testing.expectEqual(@as(u32, 16), fb.fb_line_length);
    try std.testing.expectEqual(@as(u32, 6), fb.db_var_info.yres_virtual);
    try std.testing.expect(!fb.mmap_owned);
    const hook = fb.blit_thread.pan_hook.?;
    var request = info;
    request.yoffset = 4;
    try std.testing.expect(hook.panFn(hook.context, &request));
    try std.testing.expectEqual(@as(u32, 4), fake.last_yoffset);

    video.releaseMmaBuffers();
    try std.testing.expect(fb.mmap_ptr == null);
    memory[memory.len - 1] = 0x11;
    try std.testing.expectEqual(@as(u8, 0x5a), memory[0]);
}

test "runner caps pages at what the shared screen holds" {
    const video_display = @import("video_display.zig");
    var state: subject.State = .{};
    subject.bind(&state);
    defer subject.bind(&subject.test_state);
    state.framebuffer.active_pages = 3;
    var info = std.mem.zeroes(@import("fb").FbVarScreenInfo);
    info.xres = 4;
    info.yres = 2;
    info.xres_virtual = 4;
    info.yres_virtual = 4;
    info.bits_per_pixel = 32;
    var memory = [_]u8{0} ** (16 * 4);
    var fake = SharedScreenFake{ .info = info };
    const seam: device.display.Fb = .{ .context = &fake, .getVarFn = SharedScreenFake.getVar, .panFn = SharedScreenFake.pan, .mapped = &memory, .line_length = 16 };
    try std.testing.expect(video_display.adoptSharedScreen(seam));
    try std.testing.expectEqual(@as(u32, 2), state.framebuffer.active_pages);
}
