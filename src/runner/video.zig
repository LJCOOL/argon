//! Streams core frames and composes video.


























const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const libretro = @import("libretro.zig");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const argonrun_log = @import("log.zig");
const c_neon = @cImport(@cInclude("scale_neon.h"));
const c_stbi = @cImport(@cInclude("stb_image.h"));

const osd = @import("osd");
const blur = @import("blur");
const atlas = @import("atlas");
const ff = @import("ff.zig");
const video_state = @import("video_state.zig");
const display_effect = @import("display_effect");
const scale_mod = @import("scale.zig");
const video_osd = @import("video_osd.zig");
const transition = @import("transition.zig");

const framebuffer = &video_state.framebuffer;
const scale_state = &video_state.scale;
const osd_state = &video_state.osd_state;

/// Requests skipping the next video frame.
pub var skip_frame: bool = false;
/// Suppresses presentation during fast-forward.
pub var ff_suppress_present: bool = false;
/// Accumulates blit time in nanoseconds.
pub var blit_ns_total: u64 = 0;
/// Counts frames included in blit timing.
pub var blit_frames: u32 = 0;
/// Accumulates page-pan time in nanoseconds.
pub var pan_ns_total: u64 = 0;
/// Counts pages included in pan timing.
pub var pan_frames: u32 = 0;
/// Accumulates enabled display-effect time in nanoseconds.
pub var effect_ns_total: u64 = 0;
/// Counts frames processed by enabled display effects.
pub var effect_frames: u32 = 0;




















const NUM_PAGES: u32 = 3;









const buf_size: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
const buf_size_pixels: usize = buf_size / @sizeOf(z2d.pixel.ARGB);



const screenshot_buf_size: usize = device.config.screen_width * device.config.screen_height * 2;

























inline fn rgb565ToBgra(px16: u16) u32 {
    const r5: u32 = (px16 >> 11) & 0x1F;
    const g6: u32 = (px16 >> 5) & 0x3F;
    const b5: u32 = px16 & 0x1F;

    const r: u32 = (r5 << 3) | (r5 >> 2);
    const g: u32 = (g6 << 2) | (g6 >> 4);
    const b: u32 = (b5 << 3) | (b5 >> 2);
    return b | (g << 8) | (r << 16) | (@as(u32, 0xFF) << 24);
}

inline fn writeEffectedXrgbPixel(
    dst: [*]u8,
    dst_idx: usize,
    src: [*]const u8,
    src_idx: usize,
    effect: display_effect.DisplayEffect,
    effect_source_index: u32,
) void {
    var b = src[src_idx + 0];
    var g = src[src_idx + 1];
    var r = src[src_idx + 2];
    if (effect != .off and display_effect.sourceBandDimmed(effect_source_index)) {
        b = display_effect.attenuateChannel(effect, b);
        g = display_effect.attenuateChannel(effect, g);
        r = display_effect.attenuateChannel(effect, r);
    }
    dst[dst_idx + 0] = b;
    dst[dst_idx + 1] = g;
    dst[dst_idx + 2] = r;
    dst[dst_idx + 3] = 0xFF;
}

test "XRGB effect helper attenuates dimmed source bands" {
    var src = [_]u8{ 100, 80, 60, 0x12 };
    var dst = [_]u8{0} ** 4;

    writeEffectedXrgbPixel(&dst, 0, &src, 0, .lcd, 1);

    try std.testing.expectEqual(@as(u8, 87), dst[0]);
    try std.testing.expectEqual(@as(u8, 70), dst[1]);
    try std.testing.expectEqual(@as(u8, 52), dst[2]);
    try std.testing.expectEqual(@as(u8, 0xFF), dst[3]);
}






var idle_warning_active: bool = false;



































































const CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.CARD_W) / 2;
const SETTINGS_CARD_X_LOGICAL: u32 = CARD_X_LOGICAL;
const CARD_Y_LOGICAL: u32 = device.config.screen_height - osd.CARD_MARGIN_BOTTOM - osd.CARD_H;



const FF_BADGE_X: u32 = 664;
const FF_BADGE_Y: u32 = 8;












fn nowNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}



inline fn easeOutCubic(t: f32) f32 {
    return transition.easeOutCubic(t);
}


inline fn easeInCubic(t: f32) f32 {
    return transition.easeInCubic(t);
}




fn presentFrame() void {
    if (framebuffer.fb_fd < 0) return;
    if (framebuffer.mmap_ptr) |ptr| {
        @memcpy(ptr[0..buf_size], &framebuffer.pixel_bufs[0]);
        asm volatile ("dsb sy" ::: .{ .memory = true });
    } else {
        _ = linux.pwrite(framebuffer.fb_fd, &framebuffer.pixel_bufs[0], buf_size, 0);
    }
    if (NUM_PAGES > 1) {
        var vinfo: fb_mod.FbVarScreenInfo = undefined;
        if (@as(isize, @bitCast(linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo)))) >= 0) {
            if (vinfo.yoffset != 0) {
                vinfo.yoffset = 0;
                vinfo.activate = fb_mod.FB_ACTIVATE_VBL;
                _ = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
            }
        }
    }
}









fn refreshFbLineLength() void {
    const FbFixScreenInfo = extern struct {
        id: [16]u8,
        smem_start: u32,
        smem_len: u32,
        _type: u32,
        type_aux: u32,
        visual: u32,
        xpanstep: u16,
        ypanstep: u16,
        ywrapstep: u16,
        _pad: [2]u8,
        line_length: u32,
        mmio_start: u32,
        mmio_len: u32,
        accel: u32,
        capabilities: u16,
        reserved: [2]u16,
    };
    const FBIOGET_FSCREENINFO: u32 = 0x4602;
    var finfo: FbFixScreenInfo = undefined;
    const r_fix = linux.ioctl(framebuffer.fb_fd, FBIOGET_FSCREENINFO, @intFromPtr(&finfo));
    framebuffer.fb_line_length = if (@as(isize, @bitCast(r_fix)) >= 0)
        finfo.line_length
    else
        device.config.screen_width * device.config.bytes_per_pixel;
}







/// Opens framebuffer resources and loads overlays.
pub fn init(io: std.Io, allocator: std.mem.Allocator, overlay_path: ?[:0]const u8) !void {
    framebuffer.g_io = io;
    framebuffer.g_allocator = allocator;

    if (std.c.getenv("ARGON_PAGES")) |pages_env_z| {
        const pages_env = std.mem.span(pages_env_z);
        const parsed = std.fmt.parseInt(u32, pages_env, 10) catch NUM_PAGES;
        framebuffer.active_pages = @min(3, parsed);
    }
    {
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "video: pages={d}", .{framebuffer.active_pages}) catch "video: pages=?";
        argonrun_log.info(msg);
    }

    const fd_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return error.FramebufferOpenFailed;
    framebuffer.fb_fd = @intCast(fd_i);


    for (&framebuffer.pixel_bufs) |*buf| {
        var i: usize = 0;
        while (i < buf_size) : (i += 4) {
            buf[i + 0] = 0x00;
            buf[i + 1] = 0x00;
            buf[i + 2] = 0x00;
            buf[i + 3] = 0xFF;
        }
    }









    const fb_multi_ok = fb_mod.setupMultiBuffer(framebuffer.fb_fd, &framebuffer.db_var_info, framebuffer.active_pages);


    refreshFbLineLength();


    {
        const mmap_total: usize = @as(usize, framebuffer.db_var_info.yres_virtual) * @as(usize, framebuffer.fb_line_length);
        const mmap_raw = linux.mmap(null, mmap_total, linux.PROT{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, framebuffer.fb_fd, 0);
        const mmap_failed = mmap_raw >= (@as(usize, 0) -% 4095);
        if (mmap_failed) {
            const mmap_errno: isize = @as(isize, @bitCast(mmap_raw));
            var errbuf: [64]u8 = undefined;
            const errmsg = std.fmt.bufPrint(&errbuf, "video: mmap failed errno={d}", .{-mmap_errno}) catch "video: mmap failed";
            argonrun_log.info(errmsg);
        } else {
            framebuffer.mmap_ptr = @ptrCast(@alignCast(@as(*anyopaque, @ptrFromInt(mmap_raw))));
            framebuffer.mmap_size = mmap_total;
            framebuffer.mmap_page_stride = @as(usize, framebuffer.db_var_info.yres) * @as(usize, framebuffer.fb_line_length);
            argonrun_log.info("video: mmap path active — mmap+NEON enabled");
        }
        framebuffer.blit_thread.mmap_ptr = framebuffer.mmap_ptr;
        framebuffer.blit_thread.mmap_page_stride = framebuffer.mmap_page_stride;
    }



    framebuffer.blit_thread.cpu_pin = 1;
    {
        var pin_buf: [64]u8 = undefined;
        const pin_msg = std.fmt.bufPrint(&pin_buf, "video: flip thread pinned to CPU{d}", .{framebuffer.blit_thread.cpu_pin}) catch "video: flip thread pinned to CPU?";
        argonrun_log.info(pin_msg);
    }



    if (fb_multi_ok) {
        if (framebuffer.blit_thread.start(framebuffer.fb_fd, framebuffer.db_var_info, framebuffer.g_io)) {
            framebuffer.db_enabled = true;
        }
    }

    if (!framebuffer.db_enabled) {



        var vinfo: fb_mod.FbVarScreenInfo = undefined;
        if (@as(isize, @bitCast(linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo)))) >= 0) {
            if (vinfo.yoffset != 0) {
                vinfo.yoffset = 0;
                vinfo.activate = 0;
                _ = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
            }
        }
    }
    framebuffer.db_page = 0;



    const path = overlay_path orelse return;
    var w: c_int = 0;
    var h: c_int = 0;
    var ch: c_int = 0;
    const data = c_stbi.stbi_load(path.ptr, &w, &h, &ch, 4);
    if (data == null) {
        argonrun_log.info("video: overlay decode failed (stbi_load null)");
        return;
    }

    if (w != @as(c_int, @intCast(device.config.screen_width)) or h != @as(c_int, @intCast(device.config.screen_height))) {
        var size_buf: [80]u8 = undefined;
        const size_msg = std.fmt.bufPrint(&size_buf, "video: overlay rejected, expected 752x560 got {d}x{d}", .{ w, h }) catch "video: overlay rejected (wrong size)";
        argonrun_log.info(size_msg);
        c_stbi.stbi_image_free(data);
        return;
    }

    const rgb565 = framebuffer.g_allocator.alloc(u16, device.config.screen_width * device.config.screen_height) catch {
        argonrun_log.info("video: overlay alloc failed (rgb565 buf)");
        c_stbi.stbi_image_free(data);
        return;
    };
    errdefer framebuffer.g_allocator.free(rgb565);
    const mask_len = (device.config.screen_width * device.config.screen_height + 7) / 8;
    const mask = framebuffer.g_allocator.alloc(u8, mask_len) catch {
        argonrun_log.info("video: overlay alloc failed (mask buf)");
        framebuffer.g_allocator.free(rgb565);
        c_stbi.stbi_image_free(data);
        return;
    };
    @memset(mask, 0);


    var screen_row: u32 = 0;
    while (screen_row < device.config.screen_height) : (screen_row += 1) {
        const staging_row: u32 = (device.config.screen_height - 1) - screen_row;
        var screen_col: u32 = 0;
        while (screen_col < device.config.screen_width) : (screen_col += 1) {
            const staging_col: u32 = (device.config.screen_width - 1) - screen_col;
            const sidx: usize = @as(usize, screen_row) * device.config.screen_width + screen_col;
            const stg_idx: usize = @as(usize, staging_row) * device.config.screen_width + staging_col;
            const r = data[sidx * 4 + 0];
            const g = data[sidx * 4 + 1];
            const b = data[sidx * 4 + 2];
            const a = data[sidx * 4 + 3];
            if (a > 0) {
                const px: u16 = (@as(u16, r >> 3) << 11) | (@as(u16, g >> 2) << 5) | (b >> 3);
                rgb565[stg_idx] = px;
                mask[stg_idx / 8] |= @as(u8, 1) << @intCast(stg_idx % 8);
            }

        }
    }
    c_stbi.stbi_image_free(data);
    framebuffer.overlay_rgb565_buf = rgb565;
    framebuffer.overlay_mask_buf = mask;
    argonrun_log.info("video: overlay loaded 752x560");
}





/// Replaces decoded overlay pixels from path.
pub fn reloadOverlay(allocator: std.mem.Allocator, path: []const u8) void {

    if (framebuffer.overlay_rgb565_buf) |buf| {
        allocator.free(buf);
        framebuffer.overlay_rgb565_buf = null;
    }
    if (framebuffer.overlay_mask_buf) |buf| {
        allocator.free(buf);
        framebuffer.overlay_mask_buf = null;
    }


    if (path.len == 0) return;


    var w: c_int = 0;
    var h: c_int = 0;
    var ch: c_int = 0;
    const data = c_stbi.stbi_load(path.ptr, &w, &h, &ch, 4);
    if (data == null) {
        argonrun_log.warn("reloadOverlay: stbi_load returned null for overlay");
        return;
    }

    if (w != @as(c_int, @intCast(device.config.screen_width)) or h != @as(c_int, @intCast(device.config.screen_height))) {
        var sz_buf: [80]u8 = undefined;
        const sz_msg = std.fmt.bufPrint(&sz_buf, "reloadOverlay: overlay rejected, expected 752x560 got {d}x{d}", .{ w, h }) catch "reloadOverlay: overlay rejected (wrong size)";
        argonrun_log.warn(sz_msg);
        c_stbi.stbi_image_free(data);
        return;
    }

    const rgb565 = allocator.alloc(u16, device.config.screen_width * device.config.screen_height) catch {
        argonrun_log.warn("reloadOverlay: rgb565 alloc failed");
        c_stbi.stbi_image_free(data);
        return;
    };
    errdefer allocator.free(rgb565);
    const mask_len = (device.config.screen_width * device.config.screen_height + 7) / 8;
    const mask = allocator.alloc(u8, mask_len) catch {
        argonrun_log.warn("reloadOverlay: mask alloc failed");
        allocator.free(rgb565);
        c_stbi.stbi_image_free(data);
        return;
    };
    @memset(mask, 0);


    var screen_row: u32 = 0;
    while (screen_row < device.config.screen_height) : (screen_row += 1) {
        const staging_row: u32 = (device.config.screen_height - 1) - screen_row;
        var screen_col: u32 = 0;
        while (screen_col < device.config.screen_width) : (screen_col += 1) {
            const staging_col: u32 = (device.config.screen_width - 1) - screen_col;
            const sidx: usize = @as(usize, screen_row) * device.config.screen_width + screen_col;
            const stg_idx: usize = @as(usize, staging_row) * device.config.screen_width + staging_col;
            const r = data[sidx * 4 + 0];
            const g = data[sidx * 4 + 1];
            const b = data[sidx * 4 + 2];
            const a = data[sidx * 4 + 3];
            if (a > 0) {
                const px: u16 = (@as(u16, r >> 3) << 11) | (@as(u16, g >> 2) << 5) | (b >> 3);
                rgb565[stg_idx] = px;
                mask[stg_idx / 8] |= @as(u8, 1) << @intCast(stg_idx % 8);
            }
        }
    }
    c_stbi.stbi_image_free(data);
    framebuffer.overlay_rgb565_buf = rgb565;
    framebuffer.overlay_mask_buf = mask;
}




/// Returns core dimensions in pixels.
pub fn getBaseDimensions() struct { w: u32, h: u32 } {
    return .{ .w = scale_state.base_w, .h = scale_state.base_h };
}



/// Stops blitting and releases mapped pages.
pub fn releaseMmaBuffers() void {
    if (framebuffer.db_enabled) {
        framebuffer.blit_thread.stop();
        framebuffer.db_enabled = false;
    }
    if (framebuffer.mmap_ptr) |p| {
        _ = linux.munmap(p, framebuffer.mmap_size);
        framebuffer.mmap_ptr = null;
        framebuffer.mmap_size = 0;
        framebuffer.mmap_page_stride = 0;
    }
}



/// Releases framebuffer, overlay, and mapping resources.
pub fn deinit() void {
    releaseMmaBuffers();

    if (framebuffer.overlay_rgb565_buf) |buf| {
        framebuffer.g_allocator.free(buf);
        framebuffer.overlay_rgb565_buf = null;
    }
    if (framebuffer.overlay_mask_buf) |buf| {
        framebuffer.g_allocator.free(buf);
        framebuffer.overlay_mask_buf = null;
    }
    if (framebuffer.fb_fd >= 0) {
        _ = linux.close(framebuffer.fb_fd);
        framebuffer.fb_fd = -1;
    }
}




/// Resets scale, OSD, and frame state.
pub fn resetState() void {
    video_state.resetState();
    scale_state.scale_ready = false;
    scale_state.last_src_w = 0;
    scale_state.last_src_h = 0;
    osd_state.osd_clear_frames = 0;
    osd_state.osd_level = 0;
    osd_state.brt_osd_level = 0;
    osd_state.disc_osd_disc_num = 0;
    framebuffer.db_page = 0;
    idle_warning_active = false;
    skip_frame = false;
    ff_suppress_present = false;
    effect_ns_total = 0;
    effect_frames = 0;
    framebuffer.screenshot_buf_valid = false;
    scale_state.base_w = 0;
    scale_state.base_h = 0;



    osd.ff_badge_tile_ready = false;
    osd.ff_badge_last_glyph = "";
    osd.resetAnimState();
}






/// Samples and resets page-pan timing counters.
pub fn samplePanStats() void {
    if (!framebuffer.db_enabled) {
        pan_ns_total = 0;
        pan_frames = 0;
        return;
    }
    pan_ns_total = framebuffer.blit_thread.pan_ns_total;
    pan_frames = framebuffer.blit_thread.pan_count;
    framebuffer.blit_thread.resetStats();
}






/// Returns fit geometry for aspect.
pub fn computeFitRect(ar: f32) struct { draw_w: u32, draw_h: u32, x_off: u32, y_off: u32 } {
    return scale_mod.computeFitRect(ar);
}

/// Returns integer-scale source geometry.
pub fn computeIntegerRect(src_w: u32, src_h: u32) struct { draw_w: u32, draw_h: u32, x_off: u32, y_off: u32 } {
    return scale_mod.computeIntegerRect(src_w, src_h);
}

/// Updates scaling geometry from core metadata.
pub fn setScaleParams(scale_mode: osd.ScaleMode, aspect_override: ?[]const u8, geo: libretro.c.retro_game_geometry) void {
    scale_mod.setScaleParams(scale_mode, aspect_override, geo);
}

/// Selects the display effect used by subsequent video frames.
pub fn setDisplayEffect(effect: display_effect.DisplayEffect) void {
    if (video_state.effect.active == effect) return;
    video_state.effect.active = effect;
}

fn currentDisplayEffectGeometry() display_effect.Geometry {
    return .{
        .frame_width = device.config.screen_width,
        .frame_height = device.config.screen_height,
        .x_offset = scale_state.scale_x_off,
        .y_offset = scale_state.scale_y_off,
        .draw_width = scale_state.scale_draw_w,
        .draw_height = scale_state.scale_draw_h,
        .source_width = scale_state.last_src_w,
        .source_height = scale_state.last_src_h,
        .col_lut = &scale_state.col_lut,
        .row_lut = &scale_state.row_lut,
        .col_phase_lut = &video_state.effect.col_phase_lut,
        .row_phase_lut = &video_state.effect.row_phase_lut,
    };
}

fn refreshDisplayEffectPhaseLuts() void {
    if (scale_state.phase_luts_ready) return;

    var col: u32 = 0;
    while (col < scale_state.scale_draw_w) : (col += 1) {
        const phase = display_effect.sourcePhase(
            col,
            scale_state.col_lut[col],
            scale_state.last_src_w,
            scale_state.scale_draw_w,
        );
        video_state.effect.col_phase_lut[col] = @intCast(phase & 1);
    }

    var row: u32 = 0;
    while (row < scale_state.scale_draw_h) : (row += 1) {
        const phase = display_effect.sourcePhase(
            row,
            scale_state.row_lut[row],
            scale_state.last_src_h,
            scale_state.scale_draw_h,
        );
        video_state.effect.row_phase_lut[row] = @intCast(phase & 1);
    }
    scale_state.phase_luts_ready = true;
}

fn validDisplayEffectGeometry(frame: []u8, geometry: display_effect.Geometry) bool {
    const required = @as(usize, geometry.frame_width) * geometry.frame_height * 4;
    if (geometry.frame_width == 0 or geometry.frame_height == 0 or
        geometry.draw_width == 0 or geometry.draw_height == 0 or
        geometry.x_offset > geometry.frame_width or geometry.y_offset > geometry.frame_height or
        geometry.draw_width > geometry.frame_width - geometry.x_offset or
        geometry.draw_height > geometry.frame_height - geometry.y_offset or
        geometry.col_lut.len < geometry.draw_width or geometry.row_lut.len < geometry.draw_height or
        geometry.source_width == 0 or geometry.source_height == 0 or frame.len < required) return false;
    return true;
}

/// Applies the active display effect to one scaled frame.
pub fn applyDisplayEffectToFrame(frame: []u8) void {
    const active = video_state.effect.active;
    if (active == .off) return;

    const geometry = currentDisplayEffectGeometry();
    if (!validDisplayEffectGeometry(frame, geometry)) {
        return;
    }

    const start_ns = nowNs();
    refreshDisplayEffectPhaseLuts();
    display_effect.apply(active, frame, geometry);
    effect_ns_total += nowNs() -| start_ns;
    effect_frames += 1;
}






/// Copies core frames into owned buffers.
pub fn videoRefreshCallback(
    data: ?*const anyopaque,
    width: c_uint,
    height: c_uint,
    pitch: usize,
) callconv(.c) void {
    if (framebuffer.fb_fd < 0) return;




    if (skip_frame) return;











    if (ff_suppress_present) return;

    const t0 = nowNs();
    defer {
        blit_ns_total += nowNs() - t0;
        blit_frames += 1;
    }




    if (data == null) return;



    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;




    if (framebuffer.mmap_ptr != null and !framebuffer.mmap_pages_inited[back]) {
        @memset((framebuffer.mmap_ptr.? + back * framebuffer.mmap_page_stride)[0..buf_size], 0x00);
        framebuffer.mmap_pages_inited[back] = true;
    }

    const w: u32 = @intCast(width);
    const h: u32 = @intCast(height);






    if (w == 0 or h == 0 or w > device.config.screen_width * 4 or h > device.config.screen_height * 4) return;

    _ = scale_mod.refreshLutsForSourceDimensions(w, h);



    const x_offset: u32 = if (scale_state.scale_ready) scale_state.scale_x_off else (if (w < device.config.screen_width) (device.config.screen_width - w) / 2 else 0);
    const y_offset: u32 = if (scale_state.scale_ready) scale_state.scale_y_off else (if (h < device.config.screen_height) (device.config.screen_height - h) / 2 else 0);
    const draw_w: u32 = if (scale_state.scale_ready) scale_state.scale_draw_w else @min(w, device.config.screen_width);
    const draw_h: u32 = if (scale_state.scale_ready) scale_state.scale_draw_h else @min(h, device.config.screen_height);






    const safe_h: u32 = @min(draw_h, @as(u32, device.config.screen_height) -| y_offset);
    const safe_w: u32 = @min(draw_w, @as(u32, device.config.screen_width) -| x_offset);


    osd_state.raw_core_w = @min(@as(u32, @intCast(width)), device.config.screen_width);
    osd_state.raw_core_h = @min(@as(u32, @intCast(height)), device.config.screen_height);


    const fmt = libretro.env_state.pixel_format;

    if (fmt == libretro.RETRO_PIXEL_FORMAT_XRGB8888) {


        const src_ptr: [*]const u8 = @ptrCast(data.?);



        const dst_buf: [*]u8 = &framebuffer.pixel_bufs[back];

        if (osd_state.raw_core_w > 0 and osd_state.raw_core_h > 0) {
            var cap_row: u32 = 0;
            while (cap_row < osd_state.raw_core_h) : (cap_row += 1) {
                var cap_col: u32 = 0;
                while (cap_col < osd_state.raw_core_w) : (cap_col += 1) {
                    const cap_off = @as(usize, cap_row) * pitch + @as(usize, cap_col) * 4;
                    const dst_off = (@as(usize, cap_row) * osd_state.raw_core_w + cap_col) * 4;
                    osd_state.raw_core_buf[dst_off + 0] = src_ptr[cap_off + 0];
                    osd_state.raw_core_buf[dst_off + 1] = src_ptr[cap_off + 1];
                    osd_state.raw_core_buf[dst_off + 2] = src_ptr[cap_off + 2];
                    osd_state.raw_core_buf[dst_off + 3] = 0xFF;
                }
            }
        }
        if (scale_state.scale_ready) {




            var dst_row: u32 = safe_h;
            while (dst_row > 0) {
                dst_row -= 1;
                const src_row = scale_state.row_lut[dst_row];
                const py: u32 = (device.config.screen_height - 1) - (y_offset + dst_row);
                const row_base: usize = @as(usize, py) * device.config.screen_width * 4;
                const src_row_base: usize = @as(usize, src_row) * pitch;
                if (video_state.effect.active == .off) {
                    var dst_col: u32 = safe_w;
                    while (dst_col > 0) {
                        dst_col -= 1;
                        const src_col = scale_state.col_lut[dst_col];
                        const src_off = src_row_base + src_col * 4;
                        const b = src_ptr[src_off + 0];
                        const g = src_ptr[src_off + 1];
                        const r = src_ptr[src_off + 2];
                        const px: u32 = (device.config.screen_width - 1) - (x_offset + dst_col);
                        const dst_idx = row_base + @as(usize, px) * 4;
                        dst_buf[dst_idx + 0] = b;
                        dst_buf[dst_idx + 1] = g;
                        dst_buf[dst_idx + 2] = r;
                        dst_buf[dst_idx + 3] = 0xFF;
                    }
                } else {
                    var dst_col: u32 = safe_w;
                    while (dst_col > 0) {
                        dst_col -= 1;
                        const src_col = scale_state.col_lut[dst_col];
                        const src_off = src_row_base + src_col * 4;
                        const px: u32 = (device.config.screen_width - 1) - (x_offset + dst_col);
                        const dst_idx = row_base + @as(usize, px) * 4;
                        const effect_source_index = if (video_state.effect.active == .lcd) src_col else src_row;
                        writeEffectedXrgbPixel(dst_buf, dst_idx, src_ptr, src_off, video_state.effect.active, effect_source_index);
                    }
                }
            }
        } else {


            var row: u32 = safe_h;
            while (row > 0) {
                row -= 1;
                const py: u32 = (device.config.screen_height - 1) - (y_offset + row);
                const row_base: usize = @as(usize, py) * device.config.screen_width * 4;
                const src_row_base: usize = @as(usize, row) * pitch;
                var col: u32 = safe_w;
                while (col > 0) {
                    col -= 1;
                    const src_off = src_row_base + col * 4;
                    const b = src_ptr[src_off + 0];
                    const g = src_ptr[src_off + 1];
                    const r = src_ptr[src_off + 2];
                    const px: u32 = (device.config.screen_width - 1) - (x_offset + col);
                    const dst_idx = row_base + @as(usize, px) * 4;
                    dst_buf[dst_idx + 0] = b;
                    dst_buf[dst_idx + 1] = g;
                    dst_buf[dst_idx + 2] = r;
                    dst_buf[dst_idx + 3] = 0xFF;
                }
            }
        }
    } else {


        const src_ptr16: [*]const u16 = @ptrCast(@alignCast(data.?));

        const stride_u16: usize = pitch / 2;
        const stride_u16_u32: u32 = @intCast(stride_u16);

        if (osd_state.raw_core_w > 0 and osd_state.raw_core_h > 0) {
            const cap_stride: usize = pitch / 2;
            var cap_row: u32 = 0;
            while (cap_row < osd_state.raw_core_h) : (cap_row += 1) {
                var cap_col: u32 = 0;
                while (cap_col < osd_state.raw_core_w) : (cap_col += 1) {
                    const px16 = src_ptr16[cap_row * cap_stride + cap_col];
                    const bgra = rgb565ToBgra(px16);
                    const dst_off = (@as(usize, cap_row) * osd_state.raw_core_w + cap_col) * 4;
                    std.mem.writeInt(u32, osd_state.raw_core_buf[dst_off..][0..4], bgra, .little);
                }
            }
        }
        if (scale_state.scale_ready) {








            scale_state.dst_col0_cache = device.config.screen_width - x_offset - safe_w;

            const neon_dst: [*]u32 = @ptrCast(@alignCast(&framebuffer.pixel_bufs[back]));
            c_neon.scale_neon_rgb565_to_bgra32(
                src_ptr16,
                stride_u16_u32,
                neon_dst,
                device.config.screen_width,
                device.config.screen_height,
                safe_w,
                safe_h,
                &scale_state.col_lut_rev,
                &scale_state.row_lut,
                scale_state.dst_col0_cache,
                y_offset,
                @intFromEnum(video_state.effect.active),
            );
        } else {




            const scalar_dst: [*]u8 = &framebuffer.pixel_bufs[back];
            var row: u32 = safe_h;
            while (row > 0) {
                row -= 1;
                const py: u32 = (device.config.screen_height - 1) - (y_offset + row);
                const row_base: usize = @as(usize, py) * device.config.screen_width * 4;
                const src_row_base: usize = @as(usize, row) * stride_u16;
                var col: u32 = safe_w;
                while (col > 0) {
                    col -= 1;
                    const px16: u16 = src_ptr16[src_row_base + col];
                    const packed_bgra: u32 = rgb565ToBgra(px16);
                    const px: u32 = (device.config.screen_width - 1) - (x_offset + col);
                    const dst_idx = row_base + @as(usize, px) * 4;

                    std.mem.writeInt(u32, scalar_dst[dst_idx..][0..4], packed_bgra, .little);
                }
            }
        }
    }









    video_osd.clearOutsideViewport(&framebuffer.pixel_bufs[back], x_offset, y_offset, safe_w, safe_h);
    osd_state.raw_scale_mode = osd.settings_scale_mode;
    osd_state.raw_display_effect = video_state.effect.active;
    @memcpy(&osd_state.last_clean_frame, &framebuffer.pixel_bufs[back]);


    const composite_buf: *[buf_size]u8 = &framebuffer.pixel_bufs[back];
    compositeOverlayIntoBuf(composite_buf);





    compositeStripOsd(composite_buf, x_offset, y_offset, safe_w, safe_h);

    compositeHintsCardOsd(composite_buf, x_offset, y_offset, safe_w, safe_h);

    compositeSettingsCardOsd(composite_buf, x_offset, y_offset, safe_w, safe_h);







    if (ff.ff_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        compositeCardTileBgra(composite_buf, &osd.ff_badge_tile, osd.FF_BADGE_W, osd.BADGE_H, FF_BADGE_X, FF_BADGE_Y);
    }














    if (framebuffer.mmap_ptr != null and framebuffer.db_enabled) {
        asm volatile ("dsb sy" ::: .{ .memory = true });
        const drain_word = @as(*volatile u32, @ptrCast(@alignCast(&framebuffer.pixel_bufs[back])));
        _ = drain_word.*;
        framebuffer.blit_thread.submit(back, .{
            .ptr = &framebuffer.pixel_bufs[back],
            .len = buf_size,
        });
        framebuffer.db_page = back;
    }
}





fn compositeOverlayIntoBuf(buf: *[buf_size]u8) void {
    const rgb565 = framebuffer.overlay_rgb565_buf orelse return;
    const mask = framebuffer.overlay_mask_buf orelse return;
    const total: usize = @as(usize, device.config.screen_height) * @as(usize, device.config.screen_width);
    var i: usize = 0;
    while (i < total) : (i += 1) {
        const is_opaque = (mask[i / 8] >> @intCast(i % 8)) & 1 != 0;
        if (!is_opaque) continue;
        const bgra = rgb565ToBgra(rgb565[i]);
        std.mem.writeInt(u32, buf[i * 4 ..][0..4], bgra, .little);
    }
}




/// Shows volume level for one second.
pub fn notifyVolumeChange(level: u8) void {
    osd_state.osd_level = level;
    osd.triggerOsd(.volume, level, 0, 1_000_000_000, @as(i64, @intCast(nowNs())));
}




/// Shows active disc for one second.
pub fn notifyDiscSwap(disc_num: u8) void {
    osd_state.disc_osd_disc_num = disc_num;
    osd.triggerOsd(.disc, 0, disc_num, 1_000_000_000, @as(i64, @intCast(nowNs())));
}







/// Shows brightness level for one second.
pub fn notifyBrightnessChange(level: u8) void {
    osd_state.brt_osd_level = level;
    osd.triggerOsd(.brightness, level, 0, 1_000_000_000, @as(i64, @intCast(nowNs())));
}



/// Shows the hints OSD without timeout.
pub fn notifyHintOsd() void {
    osd.triggerOsd(.hints, 0, 0, 0, @as(i64, @intCast(nowNs())));
}




/// Shows idle warning for ten seconds.
pub fn notifyIdleWarning() void {
    osd.triggerOsd(.warning, 10, 0, 10_000_000_000, @as(i64, @intCast(nowNs())));
}



/// Dismisses the visible idle warning.
pub fn dismissIdleWarning() void {
    if (osd.active_osd == .warning and osd.anim_state == .visible) {
        osd.startDismissal(@as(i64, @intCast(nowNs())));
    }
}


/// Updates OSD colors using packed values.
pub fn setOsdThemeColours(bg: u32, fg: u32, accent: u32) void {
    const changed = framebuffer.g_osd_bg != bg or framebuffer.g_osd_fg != fg or framebuffer.g_osd_accent != accent;
    framebuffer.g_osd_bg = bg;
    framebuffer.g_osd_fg = fg;
    framebuffer.g_osd_accent = accent;
    if (changed) osd.invalidateThemeTiles();
}

test "OSD theme update stores accent and invalidates changed tile colours" {
    const old_bg = framebuffer.g_osd_bg;
    const old_fg = framebuffer.g_osd_fg;
    const old_accent = framebuffer.g_osd_accent;
    const old_card_ready = osd.card_tile_ready;
    const old_ff_ready = osd.ff_badge_tile_ready;
    const old_hints_ready = osd.hints_card_tile_ready;
    const old_settings_ready = osd.settings_card_tile_ready;
    const old_strip_ready = osd.strip_tile_ready;
    defer {
        framebuffer.g_osd_bg = old_bg;
        framebuffer.g_osd_fg = old_fg;
        framebuffer.g_osd_accent = old_accent;
        osd.card_tile_ready = old_card_ready;
        osd.ff_badge_tile_ready = old_ff_ready;
        osd.hints_card_tile_ready = old_hints_ready;
        osd.settings_card_tile_ready = old_settings_ready;
        osd.strip_tile_ready = old_strip_ready;
    }

    osd.card_tile_ready = true;
    osd.ff_badge_tile_ready = true;
    osd.hints_card_tile_ready = true;
    osd.settings_card_tile_ready = true;
    osd.strip_tile_ready = true;
    setOsdThemeColours(0xff101010, 0xfff0f0f0, 0xffe94560);

    try std.testing.expectEqual(@as(u32, 0xffe94560), framebuffer.g_osd_accent);
    try std.testing.expect(!osd.card_tile_ready);
    try std.testing.expect(!osd.ff_badge_tile_ready);
    try std.testing.expect(!osd.hints_card_tile_ready);
    try std.testing.expect(!osd.settings_card_tile_ready);
    try std.testing.expect(!osd.strip_tile_ready);
}



/// Advances active OSD animation state.
pub fn renderBrightnessOsdIfActive() void {
    renderOsdAnimState();
}






fn compositeCardTileBgra(buf: *[buf_size]u8, tile: []const z2d.pixel.ARGB, tile_w: u32, tile_h: u32, card_x_logical: u32, card_y_logical: u32) void {
    video_osd.compositeCardTileBgra(buf, tile, tile_w, tile_h, card_x_logical, card_y_logical);
}









fn clearCardRegion(buf: *[buf_size]u8, x_offset: u32, y_offset: u32, draw_w: u32, draw_h: u32, card_x_logical: u32, card_w: u32, card_y_final: u32, card_h: u32) void {
    if (osd_state.osd_clear_frames == 0) return;
    const card_x_end = card_x_logical + card_w;
    const card_y_end = card_y_final + card_h;
    const covers_x = x_offset <= card_x_logical and (x_offset + draw_w) >= card_x_end;
    const covers_y = y_offset <= card_y_final and (y_offset + draw_h) >= card_y_end;
    if (covers_x and covers_y) return;
    var row: u32 = 0;
    while (row < card_h) : (row += 1) {
        var col: u32 = 0;
        while (col < card_w) : (col += 1) {
            const px: u32 = (device.config.screen_width - 1) - (card_x_logical + col);
            const py: u32 = (device.config.screen_height - 1) - (card_y_final + row);
            if (px >= device.config.screen_width or py >= device.config.screen_height) continue;
            const idx: usize = (@as(usize, py) * device.config.screen_width + @as(usize, px)) * 4;
            if (idx + 3 >= buf_size) continue;
            buf[idx + 0] = 0x00;
            buf[idx + 1] = 0x00;
            buf[idx + 2] = 0x00;
            buf[idx + 3] = 0xFF;
        }
    }
}









fn compositeStripOsd(buf: *[buf_size]u8, x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) void {
    if (osd.activeOsdIsStrip()) {

        if (!osd.strip_tile_ready) {





            const ct = osd.getActiveCardType();
            const level = if (ct == .disc) osd.disc_num_cache else osd.osd_level_cache;
            osd.renderStripTile(framebuffer.g_io, framebuffer.g_allocator, ct, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        const animated_y = osd.getAnimatedStripY(osd.anim_t, osd.anim_state != .dismissing);
        if (animated_y < device.config.screen_height) {
            compositeCardTileBgra(buf, &osd.strip_tile, osd.STRIP_W, osd.STRIP_H, 0, animated_y);
        }
    } else {


        clearCardRegion(buf, x_offset, y_offset, safe_w, safe_h, 0, osd.STRIP_W, osd.STRIP_Y_FINAL, osd.STRIP_H);
    }
}






/// Advances OSD animation once per frame.
pub fn renderOsdAnimState() void {
    const now_ns = nowNs();



    const now_frame = now_ns / 16_666_667;
    if (now_frame == osd_state.osd_anim_last_frame) return;
    osd_state.osd_anim_last_frame = now_frame;

    const prev_anim_state = osd.anim_state;
    osd.updateAnimState(@as(i64, @intCast(now_ns)));

    if (prev_anim_state == .dismissing and osd.anim_state == .idle) {
        osd_state.osd_clear_frames = 3;
    }

    if (osd_state.osd_clear_frames > 0) osd_state.osd_clear_frames -= 1;
}



/// Advances the active OSD animation.
pub fn renderOsdIfActive() void {
    renderOsdAnimState();
}



/// Advances the disc OSD animation.
pub fn renderDiscOsdIfActive() void {
    renderOsdAnimState();
}



fn compositeHintsCardOsd(buf: *[buf_size]u8, x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) void {
    if (osd.active_osd == .hints) {

        if (!osd.hints_card_tile_ready) {
            osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .hints, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        const animated_y = osd.getAnimatedHintsCardY(osd.anim_t, osd.anim_state != .dismissing);
        compositeCardTileBgra(buf, &osd.hints_card_tile, osd.HINTS_CARD_TILE_W, osd.HINTS_CARD_TILE_H, CARD_X_LOGICAL, animated_y);
    } else {
        clearCardRegion(buf, x_offset, y_offset, safe_w, safe_h, CARD_X_LOGICAL, osd.CARD_W, osd.HINTS_CARD_Y_FINAL, osd.HINTS_CARD_H);
    }
}



fn compositeSettingsCardOsd(buf: *[buf_size]u8, x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) void {
    if (osd.active_osd == .settings) {

        if (!osd.settings_card_tile_ready) {
            osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .settings, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        const animated_y = osd.getAnimatedSettingsCardY(osd.anim_t, osd.anim_state != .dismissing);
        compositeCardTileBgra(buf, &osd.settings_card_tile, osd.SETTINGS_CARD_TILE_W, osd.SETTINGS_CARD_TILE_H, CARD_X_LOGICAL, animated_y);
    } else {
        clearCardRegion(buf, x_offset, y_offset, safe_w, safe_h, CARD_X_LOGICAL, osd.CARD_W, osd.SETTINGS_CARD_Y_FINAL, osd.SETTINGS_CARD_H);
    }
}




/// Composites and submits the settings frame.
pub fn compositeAndSubmitSettingsFrame() void {
    const back: u32 = if (framebuffer.db_enabled) (framebuffer.db_page + 1) % framebuffer.active_pages else 0;
    const composite_buf: *[buf_size]u8 = &framebuffer.pixel_bufs[back];


    if (osd.settings_scale_mode != osd_state.raw_scale_mode or
        osd.settings_display_effect != osd_state.raw_display_effect)
    {


        @memset(composite_buf[0..buf_size], 0);
        if (osd_state.raw_core_w > 0 and osd_state.raw_core_h > 0 and scale_state.scale_ready) {
            const src: [*]const u8 = &osd_state.raw_core_buf;
            const dst: [*]u8 = composite_buf;
            const src_pitch: usize = osd_state.raw_core_w * 4;
            var dst_row: u32 = scale_state.scale_draw_h;
            while (dst_row > 0) {
                dst_row -= 1;
                const src_row = @min(scale_state.row_lut[dst_row], osd_state.raw_core_h - 1);
                const py: u32 = (device.config.screen_height - 1) - (scale_state.scale_y_off + dst_row);
                const row_base: usize = @as(usize, py) * device.config.screen_width * 4;
                const src_row_base: usize = @as(usize, src_row) * src_pitch;
                if (video_state.effect.active == .off) {
                    var dst_col: u32 = scale_state.scale_draw_w;
                    while (dst_col > 0) {
                        dst_col -= 1;
                        const src_col = @min(scale_state.col_lut[dst_col], osd_state.raw_core_w - 1);
                        const src_off = src_row_base + @as(usize, src_col) * 4;
                        const b = src[src_off + 0];
                        const g = src[src_off + 1];
                        const r = src[src_off + 2];
                        const px: u32 = (device.config.screen_width - 1) - (scale_state.scale_x_off + dst_col);
                        const dst_idx = row_base + @as(usize, px) * 4;
                        dst[dst_idx + 0] = b;
                        dst[dst_idx + 1] = g;
                        dst[dst_idx + 2] = r;
                        dst[dst_idx + 3] = 0xFF;
                    }
                } else {
                    var dst_col: u32 = scale_state.scale_draw_w;
                    while (dst_col > 0) {
                        dst_col -= 1;
                        const src_col = @min(scale_state.col_lut[dst_col], osd_state.raw_core_w - 1);
                        const src_off = src_row_base + @as(usize, src_col) * 4;
                        const px: u32 = (device.config.screen_width - 1) - (scale_state.scale_x_off + dst_col);
                        const dst_idx = row_base + @as(usize, px) * 4;
                        const effect_source_index = if (video_state.effect.active == .lcd) src_col else src_row;
                        writeEffectedXrgbPixel(dst, dst_idx, src, src_off, video_state.effect.active, effect_source_index);
                    }
                }
            }
        }


        osd_state.raw_scale_mode = osd.settings_scale_mode;
        @memcpy(&osd_state.last_clean_frame, composite_buf);
        osd_state.raw_display_effect = video_state.effect.active;
    } else {

        @memcpy(composite_buf, &osd_state.last_clean_frame);
    }





    if (scale_state.scale_ready) {
        video_osd.clearOutsideViewport(
            composite_buf,
            scale_state.scale_x_off,
            scale_state.scale_y_off,
            scale_state.scale_draw_w,
            scale_state.scale_draw_h,
        );
    }


    compositeOverlayIntoBuf(composite_buf);


    compositeSettingsCardOsd(composite_buf, 0, 0, device.config.screen_width, device.config.screen_height);






    if (ff.ff_active) {
        const glyph = ff.ffBadgeGlyph(ff.ff_mode);
        if (!osd.ff_badge_tile_ready or !std.mem.eql(u8, glyph, osd.ff_badge_last_glyph)) {
            osd.renderFfBadgeTile(framebuffer.g_io, framebuffer.g_allocator, glyph, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        }
        compositeCardTileBgra(composite_buf, &osd.ff_badge_tile, osd.FF_BADGE_W, osd.BADGE_H, FF_BADGE_X, FF_BADGE_Y);
    }


    if (framebuffer.mmap_ptr != null and framebuffer.db_enabled) {
        asm volatile ("dsb sy" ::: .{ .memory = true });
        const drain_word = @as(*volatile u32, @ptrCast(@alignCast(&framebuffer.pixel_bufs[back])));
        _ = drain_word.*;
        framebuffer.blit_thread.submit(back, .{ .ptr = &framebuffer.pixel_bufs[back], .len = buf_size });
        framebuffer.db_page = back;
    }
}









fn renderSqueezeFrame(t: f32) void {
    const center_y = device.config.screen_height / 2;
    const eased = easeOutCubic(t);
    const scale = @max(1.0 - eased, 0.01);
    const dest = &framebuffer.pixel_bufs[0];
    const row_stride = device.config.screen_width * 4;
    const amp: f32 = 1.0 + (1.0 - scale) * 3.0;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(i32, @intCast(y)) - @as(i32, @intCast(center_y));

        const source_y_f = @as(f32, @floatFromInt(center_y)) + @as(f32, @floatFromInt(dy)) / scale;
        const dest_row = @as(u32, y) * row_stride;

        if (source_y_f < 0.0 or source_y_f >= @as(f32, @floatFromInt(device.config.screen_height))) {

            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }


        const row_floor = @as(u32, @intFromFloat(@floor(source_y_f)));
        const frac = source_y_f - @floor(source_y_f);
        const row_ceil = @min(row_floor + 1, device.config.screen_height - 1);
        const src_floor_row = row_floor * row_stride;
        const src_ceil_row = row_ceil * row_stride;

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {

            const b_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 0]);
            const g_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 1]);
            const r_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 2]);
            const b_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 0]);
            const g_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 1]);
            const r_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 2]);
            const a = framebuffer.anim_source[src_floor_row + x + 3];


            const b_lerp = @as(f32, @floatFromInt(b_f)) * (1.0 - frac) + @as(f32, @floatFromInt(b_c)) * frac;
            const g_lerp = @as(f32, @floatFromInt(g_f)) * (1.0 - frac) + @as(f32, @floatFromInt(g_c)) * frac;
            const r_lerp = @as(f32, @floatFromInt(r_f)) * (1.0 - frac) + @as(f32, @floatFromInt(r_c)) * frac;


            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(b_lerp * amp)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(g_lerp * amp)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(r_lerp * amp)), 255)));
            dest[dest_row + x + 3] = a;
        }
    }
}




fn renderFadeFrame(t: f32) void {
    const center_y = device.config.screen_height / 2;
    const eased = easeInCubic(t);
    const brightness: f32 = 1.0 - eased;
    const spread: f32 = 2.0 + eased * 2.0;
    const dest = &framebuffer.pixel_bufs[0];
    const row_stride = device.config.screen_width * 4;


    const center_row = @as(u32, center_y) * row_stride;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(f32, @floatFromInt(@as(i32, @intCast(y)) - @as(i32, @intCast(center_y))));
        const weight = std.math.exp(-((dy * dy) / (2.0 * spread * spread)));
        const effective_brightness = brightness * weight;
        const dest_row = @as(u32, y) * row_stride;

        if (effective_brightness < 0.01) {
            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {

            const b = @as(u32, framebuffer.anim_source[center_row + x + 0]);
            const g = @as(u32, framebuffer.anim_source[center_row + x + 1]);
            const r = @as(u32, framebuffer.anim_source[center_row + x + 2]);
            const v = effective_brightness;
            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(b)) * v)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(g)) * v)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(r)) * v)), 255)));
            dest[dest_row + x + 3] = 0xFF;
        }
    }
}















/// Runs the timed CRT shutdown transition.
pub fn renderCrtShutdown() void {
    if (framebuffer.fb_fd < 0) return;


    if (framebuffer.db_enabled) {
        framebuffer.blit_thread.stop();
        framebuffer.db_enabled = false;
    }


    @memcpy(&framebuffer.anim_source, &framebuffer.pixel_bufs[framebuffer.db_page]);




    {
        var i: usize = 0;
        while (i < device.config.screen_width * device.config.screen_height) : (i += 1) {
            const b: u16 = framebuffer.pixel_bufs[framebuffer.db_page][i * 4 + 0];
            const g: u16 = framebuffer.pixel_bufs[framebuffer.db_page][i * 4 + 1];
            const r: u16 = framebuffer.pixel_bufs[framebuffer.db_page][i * 4 + 2];
            const b5: u16 = b >> 3;
            const g6: u16 = g >> 2;
            const r5: u16 = r >> 3;
            const px: u16 = (r5 << 11) | (g6 << 5) | b5;
            framebuffer.screenshot_buf[i * 2 + 0] = @truncate(px);
            framebuffer.screenshot_buf[i * 2 + 1] = @truncate(px >> 8);
        }
        framebuffer.screenshot_buf_valid = true;
    }


    const t0 = nowNs();
    const SQUEEZE_NS: u64 = 300_000_000;
    while (true) {
        const elapsed = nowNs() - t0;
        if (elapsed >= SQUEEZE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(SQUEEZE_NS));
        renderSqueezeFrame(t);
        presentFrame();
    }


    const fade_t0 = nowNs();
    const FADE_NS: u64 = 200_000_000;
    while (true) {
        const elapsed = nowNs() - fade_t0;
        if (elapsed >= FADE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(FADE_NS));
        renderFadeFrame(t);
        presentFrame();
    }


    @memset(&framebuffer.pixel_bufs[0], 0);
    presentFrame();
}






























/// Saves captured or mapped pixels.
pub fn saveScreenshot(path: [:0]const u8) void {
    const TOTAL_BYTES: usize = device.config.screen_width * device.config.screen_height * 2;

    const writeAll = struct {
        fn call(fd: i32, buf: []const u8) bool {
            var written: usize = 0;
            while (written < buf.len) {
                const n: isize = @bitCast(linux.write(fd, buf.ptr + written, buf.len - written));
                if (n <= 0) return false;
                written += @intCast(n);
            }
            return true;
        }
    }.call;




    if (framebuffer.screenshot_buf_valid) {
        const data = framebuffer.screenshot_buf[0..TOTAL_BYTES];
        const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
        if (fd_raw < 0) {
            argonrun_log.err("video: saveScreenshot: open failed (pre-captured)");
            return;
        }
        const fd: i32 = @intCast(fd_raw);
        defer _ = linux.close(fd);
        if (!writeAll(fd, data)) {
            argonrun_log.err("video: saveScreenshot: write failed (pre-captured)");
            return;
        }
        _ = linux.syscall1(.fsync, @intCast(fd));
        argonrun_log.info("video: saveScreenshot: wrote pre-captured 843520 bytes OK");
        return;
    }


    const base = framebuffer.mmap_ptr orelse {
        argonrun_log.err("video: saveScreenshot: framebuffer.mmap_ptr is null");
        return;
    };
    const src = base[@as(usize, framebuffer.db_page) * framebuffer.mmap_page_stride ..][0..buf_size];





    var i: usize = 0;
    while (i < device.config.screen_width * device.config.screen_height) : (i += 1) {
        const b: u16 = src[i * 4 + 0];
        const g: u16 = src[i * 4 + 1];
        const r: u16 = src[i * 4 + 2];
        const b5: u16 = b >> 3;
        const g6: u16 = g >> 2;
        const r5: u16 = r >> 3;
        const px: u16 = (r5 << 11) | (g6 << 5) | b5;
        framebuffer.screenshot_buf[i * 2 + 0] = @truncate(px);
        framebuffer.screenshot_buf[i * 2 + 1] = @truncate(px >> 8);
    }
    const data = framebuffer.screenshot_buf[0..TOTAL_BYTES];


    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644));
    if (fd_raw < 0) {
        argonrun_log.err("video: saveScreenshot: open failed");
        return;
    }
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);

    if (!writeAll(fd, data)) {
        argonrun_log.err("video: saveScreenshot: write failed");
        return;
    }






    _ = linux.syscall1(.fsync, @intCast(fd));

    argonrun_log.info("video: saveScreenshot: wrote and synced 843520 bytes OK");
}
