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
const video_display = @import("video_display.zig");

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

/// Reports whether the presenter draws core frames synchronously onto the one shown page because the
/// framebuffer could not be set up for page flipping; only presenters that set `presents_single_page` do this.
pub fn singlePageReady() bool {
    if (comptime !presenter.presents_single_page) return false;
    const framebuffer = &video_state.current().framebuffer;
    return framebuffer.mmap_ptr != null and !framebuffer.db_enabled and presenter.displayReady();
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
    // display-owner-exception: debt: runner pans page 0 for a page-composing presenter on the shared fd
    if (presenter.composes_pages and !video_display.panToPageZero()) {
        disablePresenter();
        return false;
    }
    return true;
}

/// Turn the display applies to an upright runner page on its way to the panel.
const panel_orientation = device.config.panel_orientation;
const logical_width: u32 = device.config.screen_width;
const logical_height: u32 = device.config.screen_height;
/// Panel geometry of one framebuffer page; a quarter turn swaps the logical width and height.
const physical = device.panel_order.physicalSize(panel_orientation, logical_width, logical_height);

/// How the panel turn reaches a framebuffer page.
const PageCopy = enum {
    /// Row copies: the panel is upright.
    rows,
    /// Reversed row copies, bottom row first: a half turn folds into the row copy.
    rows_reversed,
    /// The display's page writer: its hardware rotator, or one CPU pass if that fails.
    display,
};

const page_copy: PageCopy = switch (panel_orientation) {
    .upright => .rows,
    .rotated_180 => .rows_reversed,
    .rotated_90, .rotated_270 => .display,
};

/// Writes an upright logical page into a mapped framebuffer page through the display.
fn displayPageCopy(source: []const u8, page: []u8, page_offset: usize) bool {
    const pixels: usize = @as(usize, logical_width) * logical_height;
    if (source.len < pixels * 4 or page.len % 4 != 0) return false;
    const line_length = video_state.current().framebuffer.fb_line_length;
    if (line_length < physical.w * 4 or line_length % 4 != 0) return false;
    const stride_px = line_length / 4;
    if (page.len < @as(usize, line_length) * physical.h) return false;
    const src: []const u32 = @alignCast(std.mem.bytesAsSlice(u32, source[0 .. pixels * 4]));
    const dst: []u32 = @alignCast(std.mem.bytesAsSlice(u32, page));
    device.display.writePage(panel_orientation, device.displayRotator(), src, logical_width, logical_height, dst, stride_px, page_offset);
    return true;
}

/// Copies an upright logical software page to the display in panel order and pans to page zero.
pub fn presentSoftwareBuffer(back: u32) void {
    const framebuffer = &video_state.current().framebuffer;
    if (framebuffer.fb_fd < 0 or back >= NUM_PAGES) return;
    const logical_row_bytes = logical_width * device.config.bytes_per_pixel;
    const row_bytes = physical.w * device.config.bytes_per_pixel;
    const line_length = if (framebuffer.fb_line_length >= row_bytes)
        @as(usize, framebuffer.fb_line_length)
    else
        row_bytes;
    const mapped_bytes = std.math.mul(usize, line_length, @as(usize, physical.h)) catch return;
    const source = framebuffer.pixel_bufs[back][0..];
    if (framebuffer.mmap_ptr) |ptr| {
        if (framebuffer.mmap_size != 0 and mapped_bytes > framebuffer.mmap_size) return;
        switch (page_copy) {
            .rows => for (0..logical_height) |row| {
                @memcpy(ptr[row * line_length ..][0..row_bytes], source[row * logical_row_bytes ..][0..logical_row_bytes]);
            },
            // One pass: each row lands reversed on the mirrored row, four pixels per step.
            .rows_reversed => for (0..logical_height) |row| {
                fb_mod.copyRowReversed(ptr[(logical_height - 1 - row) * line_length ..][0..row_bytes], source[row * logical_row_bytes ..][0..logical_row_bytes]);
            },
            .display => if (!displayPageCopy(source, ptr[0..mapped_bytes], 0)) return,
        }
        if (comptime builtin.cpu.arch == .arm or builtin.cpu.arch == .aarch64) {
            asm volatile ("dsb sy" ::: .{ .memory = true });
        }
    } else {
        var panel_row: [@as(usize, @max(logical_width, logical_height)) * 4]u8 align(4) = undefined;
        for (0..physical.h) |row| {
            const bytes: []const u8 = switch (page_copy) {
                .rows => source[row * row_bytes ..][0..row_bytes],
                .rows_reversed => blk: {
                    fb_mod.copyRowReversed(panel_row[0..row_bytes], source[(physical.h - 1 - row) * row_bytes ..][0..row_bytes]);
                    break :blk panel_row[0..row_bytes];
                },
                .display => blk: {
                    const words: []u32 = @alignCast(std.mem.bytesAsSlice(u32, panel_row[0..row_bytes]));
                    const pixels: []const u32 = @alignCast(std.mem.bytesAsSlice(u32, source));
                    device.display.rotate.panelRow(panel_orientation, pixels, logical_width, logical_height, @intCast(row), words);
                    break :blk panel_row[0..row_bytes];
                },
            };
            _ = linux.pwrite(framebuffer.fb_fd, bytes.ptr, row_bytes, @intCast(row * line_length));
        }
    }
    if (framebuffer.db_var_info.yres_virtual > framebuffer.db_var_info.yres) {
        // display-owner-exception: debt: runner pan back to page 0 on the shared fd
        _ = video_display.panToPageZero();
    }
    framebuffer.db_page = 0;
}

/// Queues an upright software page for the blit worker, which turns it to panel order while copying, or presents it directly; optionally captures a screenshot.
pub fn submitVideoBuffer(back: u32, capture_screenshot: bool) void {
    const framebuffer = &video_state.current().framebuffer;
    if (capture_screenshot) screenshot.capturePendingSoftwareFrame(back);
    if (framebuffer.db_enabled and framebuffer.mmap_ptr != null) {
        if (comptime builtin.cpu.arch == .arm or builtin.cpu.arch == .aarch64) {
            asm volatile ("dsb sy" ::: .{ .memory = true });
        }
        const drain_word = @as(*volatile u32, @ptrCast(@alignCast(&framebuffer.pixel_bufs[back])));
        _ = drain_word.*;
        var job: fb_mod.BlitJob = .{ .ptr = &framebuffer.pixel_bufs[back], .len = buf_size };
        switch (page_copy) {
            .rows, .rows_reversed => {
                job.copy_row_bytes = logical_width * device.config.bytes_per_pixel;
                job.copy_row_count = logical_height;
                job.copy_dst_stride = framebuffer.fb_line_length;
                job.copy_rotate_180 = page_copy == .rows_reversed;
            },
            // The worker hands the whole page to the display, which turns it in one rotator pass.
            .display => job.copy_page = displayPageCopy,
        }
        framebuffer.blit_thread.submit(back, job);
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
