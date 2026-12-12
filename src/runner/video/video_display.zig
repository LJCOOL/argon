//! Opens the framebuffer device, maps display pages, and loads or releases overlay images.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const fb_mod = @import("fb");
const argonrun_log = @import("runner_log");
const overlay_ops = @import("video_overlay.zig");
const video_state = @import("video_state.zig");

const buf_size = video_state.BUF_SIZE;

fn refreshFbLineLength() void {
    const framebuffer = &video_state.current().framebuffer;
    var finfo: fb_mod.FbFixScreenInfo = undefined;
    const r_fix = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&finfo));
    if (@as(isize, @bitCast(r_fix)) >= 0) {
        framebuffer.fb_line_length = finfo.line_length;
    } else {
        framebuffer.fb_line_length = device.config.screen_width * device.config.bytes_per_pixel;
    }
}

/// Opens the framebuffer, clears pages, maps memory, and starts the blit worker when possible.
pub fn open() !void {
    const framebuffer = &video_state.current().framebuffer;
    framebuffer.active_pages = video_state.DEFAULT_PAGES;
    if (std.c.getenv("ARGON_PAGES")) |pages_env_z| {
        const pages_env = std.mem.span(pages_env_z);
        const parsed = std.fmt.parseInt(u32, pages_env, 10) catch video_state.DEFAULT_PAGES;
        framebuffer.active_pages = @min(3, parsed);
    }
    {
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "video: pages={d}", .{framebuffer.active_pages}) catch "video: pages=?";
        argonrun_log.info(msg);
    }

    // display-owner-exception: debt: the runner owns the fb fd shared by the blit worker, mmap and vsync; move behind the display
    const fd_raw = linux.open(device.config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) return error.FramebufferOpenFailed;
    framebuffer.fb_fd = @intCast(fd_i);

    for (framebuffer.pixel_bufs) |*buf| {
        var i: usize = 0;
        while (i < buf_size) : (i += 4) {
            buf[i + 0] = 0x00;
            buf[i + 1] = 0x00;
            buf[i + 2] = 0x00;
            buf[i + 3] = 0xFF;
        }
    }

    const shared_seam = device.sharedScreen();
    if (shared_seam != null and adoptSharedScreen(shared_seam.?)) {
        if (framebuffer.blit_thread.start(framebuffer.fb_fd, framebuffer.db_var_info, framebuffer.g_io)) {
            framebuffer.db_enabled = true;
        } else argonrun_log.info("video: blit worker failed to start");
        // display-owner-exception: debt: runner pan fallback when the blit worker is off; move behind the display
        if (!framebuffer.db_enabled) _ = panToPageZero();
        framebuffer.db_page = 0;
        return;
    }

    // display-owner-exception: debt: runner page setup on the shared fd; move behind the display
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
        framebuffer.blit_thread.mmap_size = framebuffer.mmap_size;
        framebuffer.blit_thread.mmap_page_stride = framebuffer.mmap_page_stride;
    }

    if (fb_multi_ok) {
        if (framebuffer.blit_thread.start(framebuffer.fb_fd, framebuffer.db_var_info, framebuffer.g_io)) {
            framebuffer.db_enabled = true;
        } else argonrun_log.info("video: blit worker failed to start");
    }

    if (!framebuffer.db_enabled) {
        var vinfo: fb_mod.FbVarScreenInfo = undefined;
        if (@as(isize, @bitCast(linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&vinfo)))) >= 0) {
            if (vinfo.yoffset != 0) {
                vinfo.yoffset = 0;
                vinfo.activate = 0;
                // display-owner-exception: debt: runner pan fallback when the blit worker is off; move behind the display
                _ = linux.ioctl(framebuffer.fb_fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&vinfo));
            }
        }
    }
    framebuffer.db_page = 0;
}

/// Uses a device's shared multi-page screen (the XU's DRM pages) instead of mapping the fbdev:
/// takes its mapping and geometry, caps the page count at what it holds, and routes the blit
/// worker's pans through it. Returns false, changing nothing, when it holds fewer than two pages.
pub fn adoptSharedScreen(seam: device.display.Fb) bool {
    const framebuffer = &video_state.current().framebuffer;
    var info: fb_mod.FbVarScreenInfo = undefined;
    if (!seam.getVar(&info) or info.yres == 0) return false;
    const page_stride = @as(usize, info.yres) * seam.line_length;
    const held: u32 = @intCast(@min(info.yres_virtual / info.yres, seam.mapped.len / page_stride, 3));
    if (held < 2) return false;
    framebuffer.active_pages = @max(2, @min(framebuffer.active_pages, held));
    framebuffer.db_var_info = info;
    framebuffer.fb_line_length = seam.line_length;
    framebuffer.mmap_ptr = seam.mapped.ptr;
    framebuffer.mmap_size = seam.mapped.len;
    framebuffer.mmap_page_stride = page_stride;
    framebuffer.mmap_owned = false;
    framebuffer.blit_thread.mmap_ptr = framebuffer.mmap_ptr;
    framebuffer.blit_thread.mmap_size = framebuffer.mmap_size;
    framebuffer.blit_thread.mmap_page_stride = framebuffer.mmap_page_stride;
    framebuffer.blit_thread.pan_hook = .{ .context = seam.context, .panFn = seam.panFn };
    var buf: [48]u8 = undefined;
    argonrun_log.info(std.fmt.bufPrint(&buf, "video: shared screen pages={d}", .{framebuffer.active_pages}) catch "video: shared screen");
    return true;
}

/// Shows page zero: through the shared screen's pan when one is in use, else an fbdev pan.
// display-owner-exception: debt: runner page-0 pan on the shared fd or the device screen; move behind the display
pub fn panToPageZero() bool {
    const framebuffer = &video_state.current().framebuffer;
    if (framebuffer.blit_thread.pan_hook) |hook| {
        var request = framebuffer.db_var_info;
        request.yoffset = 0;
        if (!hook.panFn(hook.context, &request)) return false;
        framebuffer.db_var_info.yoffset = 0;
        return true;
    }
    // display-owner-exception: debt: runner pan back to page 0 on the shared fd
    return fb_mod.panToPageChecked(framebuffer.fb_fd, &framebuffer.db_var_info, 0);
}

/// Decodes the initial overlay, if any, into framebuffer state; failures leave it unset.
pub fn loadInitialOverlay(overlay_path: ?[:0]const u8) void {
    const framebuffer = &video_state.current().framebuffer;
    const path = overlay_path orelse return;
    const overlay = switch (overlay_ops.decodeOverlay(framebuffer.g_allocator, path.ptr)) {
        .loaded => |data| data,
        .decode_failed => {
            argonrun_log.info("video: overlay decode failed (stbi_load null)");
            return;
        },
        .wrong_size => |size| {
            var size_buf: [80]u8 = undefined;
            const size_msg = std.fmt.bufPrint(&size_buf, "video: overlay rejected, expected {d}x{d} got {d}x{d}", .{ device.config.screen_width, device.config.screen_height, size.width, size.height }) catch "video: overlay rejected (wrong size)";
            argonrun_log.info(size_msg);
            return;
        },
        .allocation_failed => {
            argonrun_log.info("video: overlay alloc failed");
            return;
        },
    };
    framebuffer.overlay_spans = overlay.spans;
    framebuffer.overlay_pixels = overlay.pixels;
    var loaded_buf: [48]u8 = undefined;
    const loaded_msg = std.fmt.bufPrint(&loaded_buf, "video: overlay loaded {d}x{d}", .{ device.config.screen_width, device.config.screen_height }) catch "video: overlay loaded";
    argonrun_log.info(loaded_msg);
}

/// Frees decoded overlay storage and clears the cached layer flag.
pub fn releaseOverlay(allocator: std.mem.Allocator, layer_ready: *bool) void {
    const framebuffer = &video_state.current().framebuffer;
    layer_ready.* = false;
    if (framebuffer.overlay_spans) |spans| {
        allocator.free(spans);
        framebuffer.overlay_spans = null;
    }
    if (framebuffer.overlay_pixels) |pixels| {
        allocator.free(pixels);
        framebuffer.overlay_pixels = null;
    }
}

/// Replaces decoded overlay pixels from path.
pub fn reloadOverlay(allocator: std.mem.Allocator, path: []const u8, layer_ready: *bool) void {
    const framebuffer = &video_state.current().framebuffer;
    releaseOverlay(allocator, layer_ready);

    if (path.len == 0) return;

    const overlay = switch (overlay_ops.decodeOverlay(allocator, path.ptr)) {
        .loaded => |data| data,
        .decode_failed => {
            argonrun_log.warn("reloadOverlay: stbi_load returned null for overlay");
            return;
        },
        .wrong_size => |size| {
            var sz_buf: [80]u8 = undefined;
            const sz_msg = std.fmt.bufPrint(&sz_buf, "reloadOverlay: overlay rejected, expected {d}x{d} got {d}x{d}", .{ device.config.screen_width, device.config.screen_height, size.width, size.height }) catch "reloadOverlay: overlay rejected (wrong size)";
            argonrun_log.warn(sz_msg);
            return;
        },
        .allocation_failed => {
            argonrun_log.warn("reloadOverlay: overlay alloc failed");
            return;
        },
    };
    framebuffer.overlay_spans = overlay.spans;
    framebuffer.overlay_pixels = overlay.pixels;
}
