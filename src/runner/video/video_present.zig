//! Presents pages in software, handles hardware present failure, and settles deferred failures.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");
const dev_screenshot = @import("dev_screenshot");
const fb_mod = @import("fb");
const argonrun_log = @import("runner_log");
const requests = @import("video_requests.zig");
const screenshot = @import("video_screenshot.zig");
const video_ds = @import("video_ds.zig");
const video_state = @import("video_state.zig");

const presenter = device.FramePresenter;
const NUM_PAGES = video_state.NUM_PAGES;
const buf_size = video_state.BUF_SIZE;

/// Holds state shared with blit worker callbacks.
/// Both fields are atomics; the worker touches nothing else here.
const Shared = struct {
    /// Main stores and loads with acquire/release; the worker clears it when hardware presentation fails.
    presenter_active: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Packed `DeferredFailure` the worker records and the main thread swaps out in `settleDeferredPresentFailure`.
    deferred_failure: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
};

/// Process singleton shared with blit worker callbacks.
pub var shared: Shared = .{};

/// Marks hardware presentation inactive and logs the software fallback; safe from the blit worker.
pub fn disablePresenter() callconv(.c) void {
    shared.presenter_active.store(false, .release);
    argonrun_log.warn("video: hardware present failed; using software fallback");
}

/// Reports whether mapped, double-buffered page flipping is available.
pub fn pageFlipReady() bool {
    const framebuffer = &video_state.current().framebuffer;
    return framebuffer.mmap_ptr != null and framebuffer.db_enabled and framebuffer.active_pages >= 2;
}

/// Reports whether page flipping is available and the display is ready.
pub fn presentReady() bool {
    return pageFlipReady() and presenter.displayReady();
}

/// Reports whether hardware presentation remains active.
pub fn presenterStillActive() bool {
    return shared.presenter_active.load(.acquire);
}

/// Packs a failed hardware frame awaiting software presentation on the main thread.
const DeferredFailure = packed struct(u32) {
    page: u8 = 0,
    capture_screenshot: bool = false,
    valid: bool = false,
    _padding: u22 = 0,
};

/// Records a recovered failed frame from the blit worker without touching display state.
pub fn finishFailedFrame(job: *fb_mod.BlitJob, recovered: bool) bool {
    const page = job.hw_callback_page;
    const capture_screenshot = job.hw_callback_capture_screenshot;
    disablePresenter();
    if (!recovered) {
        argonrun_log.err("video: could not recover the failed hardware frame for software presentation");
        screenshot.restoreScreenshotClaim(job);
        return false;
    }
    // The main thread takes over any screenshot claim with the recorded frame.
    job.hw_callback_capture_screenshot = false;
    var current = shared.deferred_failure.load(.acquire);
    while (true) {
        const previous: DeferredFailure = @bitCast(current);
        const next = DeferredFailure{
            .page = @intCast(page),
            .capture_screenshot = capture_screenshot or (previous.valid and previous.capture_screenshot),
            .valid = true,
        };
        current = shared.deferred_failure.cmpxchgWeak(current, @bitCast(next), .acq_rel, .acquire) orelse return true;
    }
}

/// Presents a recorded failed frame in software; call only from the main thread.
pub fn settleDeferredPresentFailure() void {
    const framebuffer = &video_state.current().framebuffer;
    if (shared.deferred_failure.load(.acquire) == 0) return;
    if (!framebuffer.blit_thread.waitUntilIdle()) return;
    const recorded: DeferredFailure = @bitCast(shared.deferred_failure.swap(0, .acq_rel));
    if (!recorded.valid) return;
    const page: u32 = recorded.page;
    presentSoftwareBuffer(page);
    if (recorded.capture_screenshot) {
        dev_screenshot.restoreClaim();
        screenshot.capturePendingSoftwareFrame(page);
    }
}

/// Recovers a failed hardware frame on the blit worker and records it for the main thread.
pub fn handlePresentFailure(context: *anyopaque) callconv(.c) void {
    const framebuffer = video_state.workerFramebuffer();
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    const page = job.hw_callback_page;
    const frame: ?*const presenter.Frame = if (job.hw_context) |held| @ptrCast(@alignCast(held)) else null;
    const recovered = page < NUM_PAGES and presenter.recoverFrame(frame, framebuffer.pixel_bufs[page][0..]);
    _ = finishFailedFrame(job, recovered);
}

/// Returns the job's screenshot claim after completion on the blit worker.
pub fn releaseJobScreenshotClaim(context: *anyopaque) callconv(.c) void {
    const job: *fb_mod.BlitJob = @ptrCast(@alignCast(context));
    screenshot.restoreScreenshotClaim(job);
}

/// Presents page zero through hardware for transitions; disables the presenter on failure.
pub fn tryPresentTransitionFrame() bool {
    const framebuffer = &video_state.current().framebuffer;
    const ds = &video_state.current().ds;
    if (!shared.presenter_active.load(.acquire)) return false;
    if (!presenter.isInitialized()) {
        disablePresenter();
        return false;
    }
    if (!presenter.displayReady() or (framebuffer.mmap_ptr == null and framebuffer.fb_fd < 0)) {
        disablePresenter();
        return false;
    }

    const request = requests.transitionFrameRequest();
    const frame = presenter.beginFrame(&request) orelse {
        disablePresenter();
        return false;
    };

    ds.staged_preview.clear();
    if (!presenter.stageFullFrame(frame, framebuffer.pixel_bufs[0][0..])) {
        presenter.cancelFrame(frame);
        disablePresenter();
        return false;
    }
    if (presenter.present(frame) != .presented) {
        disablePresenter();
        return false;
    }

    // A presenter that shows frames itself has no page zero to pan to.
    if (presenter.composes_pages and !fb_mod.panToPageChecked(framebuffer.fb_fd, &framebuffer.db_var_info, 0)) {
        disablePresenter();
        return false;
    }
    return true;
}

/// Copies a software page to the display and pans to page zero.
pub fn presentSoftwareBuffer(back: u32) void {
    const framebuffer = &video_state.current().framebuffer;
    if (framebuffer.fb_fd < 0 or back >= NUM_PAGES) return;
    // A device whose panel is turned from the logical screen rotates the page itself.
    if (comptime @hasDecl(device, "presentLogicalFrame") and @TypeOf(device.presentLogicalFrame) != void) {
        if (device.presentLogicalFrame(framebuffer.fb_fd, framebuffer.pixel_bufs[back][0..])) |shown| framebuffer.db_page = shown;
        return;
    }
    const row_bytes = device.config.screen_width * device.config.bytes_per_pixel;
    const line_length = if (framebuffer.fb_line_length >= row_bytes)
        @as(usize, framebuffer.fb_line_length)
    else
        row_bytes;
    const mapped_bytes = std.math.mul(usize, line_length, @as(usize, device.config.screen_height)) catch return;
    if (framebuffer.mmap_ptr) |ptr| {
        if (framebuffer.mmap_size != 0 and mapped_bytes > framebuffer.mmap_size) return;
        var row: usize = 0;
        while (row < device.config.screen_height) : (row += 1) {
            const source_offset = row * row_bytes;
            const destination_offset = row * line_length;
            @memcpy(
                ptr[destination_offset..][0..row_bytes],
                framebuffer.pixel_bufs[back][source_offset..][0..row_bytes],
            );
        }
        if (comptime builtin.cpu.arch == .arm or builtin.cpu.arch == .aarch64) {
            asm volatile ("dsb sy" ::: .{ .memory = true });
        }
    } else {
        var row: usize = 0;
        while (row < device.config.screen_height) : (row += 1) {
            const source_offset = row * row_bytes;
            const destination_offset = row * line_length;
            _ = linux.pwrite(
                framebuffer.fb_fd,
                framebuffer.pixel_bufs[back][source_offset..][0..row_bytes].ptr,
                row_bytes,
                @intCast(destination_offset),
            );
        }
    }
    if (framebuffer.db_var_info.yres_virtual > framebuffer.db_var_info.yres) {
        _ = fb_mod.panToPageChecked(framebuffer.fb_fd, &framebuffer.db_var_info, 0);
    }
    framebuffer.db_page = 0;
}

/// Queues a software page for the blit worker, or presents it directly; optionally captures a screenshot.
pub fn submitVideoBuffer(back: u32, capture_screenshot: bool) void {
    const framebuffer = &video_state.current().framebuffer;
    if (capture_screenshot) screenshot.capturePendingSoftwareFrame(back);
    // The blit worker copies rows unrotated, so a turned panel presents synchronously.
    if (comptime @hasDecl(device, "presentLogicalFrame") and @TypeOf(device.presentLogicalFrame) != void) return presentSoftwareBuffer(back);
    if (framebuffer.db_enabled and framebuffer.mmap_ptr != null) {
        asm volatile ("dsb sy" ::: .{ .memory = true });
        const drain_word = @as(*volatile u32, @ptrCast(@alignCast(&framebuffer.pixel_bufs[back])));
        _ = drain_word.*;
        framebuffer.blit_thread.submit(back, .{
            .ptr = &framebuffer.pixel_bufs[back],
            .len = buf_size,
            .copy_row_bytes = device.config.screen_width * device.config.bytes_per_pixel,
            .copy_row_count = device.config.screen_height,
            .copy_dst_stride = framebuffer.fb_line_length,
        });
        framebuffer.db_page = back;
        return;
    }
    presentSoftwareBuffer(back);
}

/// Presents page zero through hardware when possible, otherwise in software.
pub fn presentFrame() void {
    const framebuffer = &video_state.current().framebuffer;
    if (framebuffer.fb_fd < 0) return;
    settleDeferredPresentFailure();
    if (tryPresentTransitionFrame()) return;
    presentSoftwareBuffer(0);
}
