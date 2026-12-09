//! Captures development screenshots from upright logical sources: software pages, or frames a
//! non-composing presenter rebuilds. Never reads the panel-order framebuffer for a screenshot.

const std = @import("std");
const device = @import("device");
const dev_screenshot = @import("dev_screenshot");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const argonrun_log = @import("runner_log");
const video_state = @import("video_state.zig");

const NUM_PAGES = video_state.NUM_PAGES;
const buf_size = video_state.BUF_SIZE;

/// Wraps a software page as a capture surface.
pub fn softwareCaptureSurface(back: u32) z2d.Surface {
    const framebuffer = &video_state.current().framebuffer;
    const pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, framebuffer.pixel_bufs[back][0..]);
    return .{ .image_surface_argb = .{
        .buf = pixels,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    } };
}

/// Captures a software page when a screenshot claim is pending; restores the claim on failure.
pub fn capturePendingSoftwareFrame(back: u32) void {
    const framebuffer = &video_state.current().framebuffer;
    if (!dev_screenshot.claim()) return;
    dev_screenshot.capture(framebuffer.g_io, softwareCaptureSurface(back), .logical) catch {
        argonrun_log.err("video: development screenshot capture failed");
        dev_screenshot.restoreClaim();
        return;
    };
    dev_screenshot.completeClaim();
}

/// Reads a mapped panel-order display page back into a tight upright buffer; returns false on bounds failure.
pub fn copyMappedPageToTightBuffer(framebuffer: *const video_state.FramebufferState, page: u32, destination: []u8) bool {
    const mapped = framebuffer.mmap_ptr orelse return false;
    if (destination.len < buf_size or page >= framebuffer.active_pages or page >= NUM_PAGES) return false;

    // Panel geometry: a quarter-turned page holds `screen_height`-pixel rows.
    const physical = device.panel_order.physicalSize(device.config.panel_orientation, device.config.screen_width, device.config.screen_height);
    const row_bytes = std.math.mul(usize, @as(usize, physical.w), device.config.bytes_per_pixel) catch return false;
    const line_length = @as(usize, framebuffer.fb_line_length);
    const page_stride = framebuffer.mmap_page_stride;
    if (framebuffer.mmap_size == 0 or line_length < row_bytes or page_stride < row_bytes or line_length % 4 != 0) return false;

    const page_offset = std.math.mul(usize, @as(usize, page), page_stride) catch return false;
    const page_end = std.math.add(usize, page_offset, page_stride) catch return false;
    if (page_end > framebuffer.mmap_size) return false;
    const used = std.math.add(usize, (@as(usize, physical.h) - 1) * line_length, row_bytes) catch return false;
    if (used > page_stride) return false;

    const source_bytes: []align(4) const u8 = @alignCast(mapped[page_offset..][0..used]);
    const destination_bytes: []align(4) u8 = @alignCast(destination[0..buf_size]);
    // One pass: the display's inverse copy turns the panel-order page upright.
    device.display.rotate.copyBack(
        device.config.panel_orientation,
        std.mem.bytesAsSlice(u32, source_bytes),
        @intCast(line_length / 4),
        std.mem.bytesAsSlice(u32, destination_bytes),
        device.config.screen_width,
        device.config.screen_height,
    );
    return true;
}

/// Returns the capture surface for a hardware frame, or null. Only a presenter whose frames never
/// land in framebuffer pages has a logical source: `recover` rebuilds the frame into the page's
/// software buffer. A composing presenter's frame exists only in panel order on the fb, so its
/// screenshots are taken from a software composition instead (see `hardwareMayCaptureScreenshot`).
pub fn capturedFrameSurfaceFor(
    comptime composes_pages: bool,
    comptime recover: fn (frame: ?*const anyopaque, page: []u8) bool,
    page: u32,
    frame: ?*const anyopaque,
) ?z2d.Surface {
    if (composes_pages) return null;
    if (page >= NUM_PAGES) return null;
    const framebuffer = video_state.workerFramebuffer();
    if (!recover(frame, framebuffer.pixel_bufs[page][0..])) return null;
    const pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, framebuffer.pixel_bufs[page][0..]);
    return .{ .image_surface_argb = .{
        .buf = pixels,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    } };
}

/// Reports whether a hardware frame may carry a pending screenshot or recording; a composing
/// presenter's frame has no logical source, so those frames compose in software.
pub fn hardwareMayCapture() bool {
    return !device.FramePresenter.composes_pages;
}

fn recoverPresenterFrame(frame: ?*const anyopaque, page: []u8) bool {
    const held: ?*const device.FramePresenter.Frame = if (frame) |f| @ptrCast(@alignCast(f)) else null;
    return device.FramePresenter.recoverFrame(held, page);
}

/// Captures the job's frame after hardware presentation; runs on the blit worker.
pub fn capturePendingHardwareFrame(context: *anyopaque) callconv(.c) void {
    const framebuffer = video_state.workerFramebuffer();
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    if (!job.hw_callback_capture_screenshot) return;
    const page = job.hw_callback_page;

    if (capturedFrameSurfaceFor(device.FramePresenter.composes_pages, recoverPresenterFrame, page, job.hw_context)) |surface| {
        dev_screenshot.capture(framebuffer.g_io, surface, .logical) catch {
            argonrun_log.err("video: development screenshot capture failed");
            restoreScreenshotClaim(job);
            return;
        };
    } else {
        argonrun_log.err("video: development screenshot capture failed; mapped page unavailable");
        dev_screenshot.completeClaim();
        job.hw_callback_capture_screenshot = false;
        return;
    }
    dev_screenshot.completeClaim();
    job.hw_callback_capture_screenshot = false;
}

/// Copies the displayed frame into animation storage: the mapped page, or the frame
/// `recover_shown` rebuilds on a presenter whose frames never land in framebuffer pages.
pub fn copyDisplayedFrameToAnimSourceFor(comptime composes_pages: bool, comptime recover_shown: fn (page: []u8) bool) bool {
    if (composes_pages) return copyDisplayedMappedPageToAnimSource();
    const framebuffer = &video_state.current().framebuffer;
    return recover_shown(framebuffer.anim_source[0..buf_size]);
}

fn noShownFrame(_: []u8) bool {
    return false;
}

/// Copies the displayed frame into animation storage for the build's presenter.
pub fn copyDisplayedFrameToAnimSource() bool {
    const frame_presenter = device.FramePresenter;
    const composes = frame_presenter.composes_pages;
    // Only a presenter without composed pages has to rebuild the shown frame.
    return copyDisplayedFrameToAnimSourceFor(composes, if (composes) noShownFrame else frame_presenter.recoverShownFrame);
}

/// Reads the displayed mapped page upright into animation storage, for the CRT transition.
pub fn copyDisplayedMappedPageToAnimSource() bool {
    const framebuffer = &video_state.current().framebuffer;
    return copyMappedPageToTightBuffer(framebuffer, framebuffer.db_page, framebuffer.anim_source[0..]);
}

/// Claims a pending development screenshot at a frame boundary.
pub fn claimScreenshotAtFrameBoundary() bool {
    return dev_screenshot.claim();
}

/// Returns the job's screenshot claim and clears its capture flag.
pub fn restoreScreenshotClaim(job: *fb_mod.BlitJob) void {
    if (!job.hw_callback_capture_screenshot) return;
    dev_screenshot.restoreClaim();
    job.hw_callback_capture_screenshot = false;
}
