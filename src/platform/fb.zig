//! Owns framebuffer ABI and blit synchronization.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

/// Describes one framebuffer color-channel bitfield.
pub const FbBitfield = extern struct {
    /// Gives the channel’s bit offset.
    offset: u32,
    /// Gives the channel’s bit length.
    length: u32,
    /// Reports reverse bit ordering.
    msb_right: u32,
};

/// Mirrors Linux variable-screen framebuffer information.
pub const FbVarScreenInfo = extern struct {
    /// Gives visible width in pixels.
    xres: u32,
    /// Gives visible height in pixels.
    yres: u32,
    /// Gives virtual width in pixels.
    xres_virtual: u32,
    /// Gives virtual height in pixels.
    yres_virtual: u32,
    /// Gives horizontal display offset.
    xoffset: u32,
    /// Gives vertical display offset.
    yoffset: u32,
    /// Gives color depth in pixel bits.
    bits_per_pixel: u32,
    /// Gives grayscale mode.
    grayscale: u32,
    /// Describes red channel layout.
    red: FbBitfield,
    /// Describes green channel layout.
    green: FbBitfield,
    /// Describes blue channel layout.
    blue: FbBitfield,
    /// Describes transparency channel layout.
    transp: FbBitfield,
    /// Gives nonstandard pixel format.
    nonstd: u32,
    /// Gives requested activation mode.
    activate: u32,
    /// Gives physical height in millimeters.
    height: u32,
    /// Gives physical width in millimeters.
    width: u32,
    /// Gives framebuffer acceleration flags.
    accel_flags: u32,
    /// Gives pixel clock period.
    pixclock: u32,
    /// Gives left margin in pixels.
    left_margin: u32,
    /// Gives right margin in pixels.
    right_margin: u32,
    /// Gives upper margin in pixels.
    upper_margin: u32,
    /// Gives lower margin in pixels.
    lower_margin: u32,
    /// Gives horizontal sync length.
    hsync_len: u32,
    /// Gives vertical sync length.
    vsync_len: u32,
    /// Gives synchronization flags.
    sync: u32,
    /// Gives video mode flags.
    vmode: u32,
    /// Gives framebuffer rotation.
    rotate: u32,
    /// Gives framebuffer color space.
    colorspace: u32,
    /// Preserves reserved kernel fields.
    reserved: [4]u32,
};

/// Mirrors Linux fixed-screen framebuffer information.
pub const FbFixScreenInfo = extern struct {
    /// Gives the framebuffer identifier.
    id: [16]u8,
    /// Gives the physical framebuffer base address.
    smem_start: usize,
    /// Gives the framebuffer memory length.
    smem_len: u32,
    /// Gives the framebuffer memory type.
    _type: u32,
    /// Gives auxiliary type data.
    type_aux: u32,
    /// Gives the framebuffer visual mode.
    visual: u32,
    /// Gives the horizontal pan step.
    xpanstep: u16,
    /// Gives the vertical pan step.
    ypanstep: u16,
    /// Gives the vertical wrap step.
    ywrapstep: u16,
    /// Aligns the following kernel word.
    _pad: [2]u8,
    /// Gives the framebuffer row stride.
    line_length: u32,
    /// Gives the memory-mapped I/O base address.
    mmio_start: usize,
    /// Gives the memory-mapped I/O length.
    mmio_len: u32,
    /// Gives framebuffer acceleration flags.
    accel: u32,
    /// Gives framebuffer capability flags.
    capabilities: u16,
    /// Preserves reserved kernel fields.
    reserved: [2]u16,
};

comptime {
    if (@sizeOf(usize) == 4) {
        std.debug.assert(@offsetOf(FbFixScreenInfo, "smem_start") == 16);
        std.debug.assert(@offsetOf(FbFixScreenInfo, "line_length") == 44);
        std.debug.assert(@sizeOf(FbFixScreenInfo) == 68);
    } else {
        std.debug.assert(@offsetOf(FbFixScreenInfo, "smem_start") == 16);
        std.debug.assert(@offsetOf(FbFixScreenInfo, "line_length") == 48);
        std.debug.assert(@sizeOf(FbFixScreenInfo) == 80);
    }
}

/// Requests current variable-screen information.
pub const FBIOGET_VSCREENINFO: u32 = 0x4600;
/// Applies variable-screen information.
pub const FBIOPUT_VSCREENINFO: u32 = 0x4601;
/// Requests fixed-screen framebuffer information.
pub const FBIOGET_FSCREENINFO: u32 = 0x4602;
/// Selects the displayed framebuffer page.
pub const FBIOPAN_DISPLAY: u32 = 0x4606;

/// Waits for the next vertical-sync event.
pub const FBIO_WAITFORVSYNC: u32 = 0x40044620;
/// Activates changes at vertical blank.
pub const FB_ACTIVATE_VBL: u32 = 8;
/// Activates changes immediately.
pub const FB_ACTIVATE_NOW: u32 = 0;

/// Configures two pages; false means failure.
pub fn setupDoubleBuffer(fd: i32, info: *FbVarScreenInfo) bool {
    return setupMultiBuffer(fd, info, 2);
}

/// Configures pages; restores height on failure.
pub fn setupMultiBuffer(fd: i32, info: *FbVarScreenInfo, pages: u32) bool {
    const r1 = linux.ioctl(fd, FBIOGET_VSCREENINFO, @intFromPtr(info));
    if (@as(isize, @bitCast(r1)) < 0) return false;
    const orig_yres_virtual = info.yres_virtual;
    info.yres_virtual = info.yres * pages;
    const r2 = linux.ioctl(fd, FBIOPUT_VSCREENINFO, @intFromPtr(info));
    if (@as(isize, @bitCast(r2)) < 0) {
        info.yres_virtual = orig_yres_virtual;
        return false;
    }
    return true;
}

/// Selects a page during vertical blank and reports whether the ioctl succeeded.
pub fn panToPageChecked(fd: i32, info: *FbVarScreenInfo, page: u1) bool {
    info.yoffset = @as(u32, page) * info.yres;
    info.activate = FB_ACTIVATE_VBL;
    const result = linux.ioctl(fd, FBIOPAN_DISPLAY, @intFromPtr(info));
    return @as(isize, @bitCast(result)) >= 0;
}

/// Selects a page during vertical blank without reporting ioctl failure.
pub fn panToPage(fd: i32, info: *FbVarScreenInfo, page: u1) void {
    _ = panToPageChecked(fd, info, page);
}

/// Reports whether a framebuffer can safely represent the requested ARGB surface and pages.
pub fn validateSurfaceLayout(
    var_info: *const FbVarScreenInfo,
    fix_info: *const FbFixScreenInfo,
    width: u32,
    height: u32,
    bytes_per_pixel: u32,
    pages: u32,
) bool {
    if (width == 0 or height == 0 or bytes_per_pixel != 4 or pages == 0) return false;
    if (var_info.xres != width or var_info.yres != height) return false;
    if (var_info.xres_virtual < width) return false;
    if (@as(u64, var_info.yres_virtual) < @as(u64, height) * pages) return false;
    if (var_info.bits_per_pixel != 32) return false;
    if (!isArgb32(var_info)) return false;

    const row_bytes = @as(u64, width) * bytes_per_pixel;
    if (@as(u64, fix_info.line_length) < row_bytes) return false;
    const page_bytes = @as(u64, height) * fix_info.line_length;
    const required_bytes = @as(u64, pages) * page_bytes;
    return @as(u64, fix_info.smem_len) >= required_bytes;
}

fn isArgb32(info: *const FbVarScreenInfo) bool {
    return info.red.offset == 16 and info.red.length == 8 and info.red.msb_right == 0 and
        info.green.offset == 8 and info.green.length == 8 and info.green.msb_right == 0 and
        info.blue.offset == 0 and info.blue.length == 8 and info.blue.msb_right == 0 and
        info.transp.offset == 24 and info.transp.length == 8 and info.transp.msb_right == 0;
}

/// Returns the mapped framebuffer size when it is non-zero and fits in the device memory.
pub fn mappedFramebufferBytes(var_info: FbVarScreenInfo, fixed: FbFixScreenInfo) ?usize {
    const bytes = std.math.mul(
        usize,
        @as(usize, @intCast(var_info.yres_virtual)),
        @as(usize, @intCast(fixed.line_length)),
    ) catch return null;
    if (bytes == 0 or bytes > @as(usize, fixed.smem_len)) return null;
    return bytes;
}

/// Returns one visible framebuffer page stride when it fits in the device memory.
pub fn pageStrideBytes(var_info: FbVarScreenInfo, fixed: FbFixScreenInfo) ?usize {
    const bytes = std.math.mul(
        usize,
        @as(usize, @intCast(var_info.yres)),
        @as(usize, @intCast(fixed.line_length)),
    ) catch return null;
    if (bytes == 0 or bytes > @as(usize, fixed.smem_len)) return null;
    return bytes;
}

/// Submits one frame to a selected physical framebuffer page.
pub const HwSubmitFn = *const fn (
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32;

/// Submits a source physical buffer into a selected physical framebuffer page.
pub const HwSubmitFromAddrFn = *const fn (
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    fence: *u16,
) callconv(.c) i32;

/// Waits for a submitted hardware fence.
pub const HwWaitFn = *const fn (fence: u16) callconv(.c) i32;

/// Flushes caller-owned source bytes before a hardware submission.
pub const HwFlushFn = *const fn (context: *anyopaque, used_bytes: u32) callconv(.c) void;

/// Notifies a caller-owned context about a hardware job event.
pub const HwContextFn = *const fn (context: *anyopaque) callconv(.c) void;

/// Executes a complete ordered hardware plan against a physical destination page.
pub const HwPlanFn = *const fn (context: *anyopaque, dst_padd: u64) callconv(.c) i32;

/// Captures worker and hardware presentation timestamps for one job.
pub const BlitTiming = struct {
    worker_start_ns: u64 = 0,
    hw_submit_done_ns: u64 = 0,
    fence_done_ns: u64 = 0,
    pan_done_ns: u64 = 0,
};

/// Disables a failed optional hardware presenter.
pub const HwErrorFn = *const fn () callconv(.c) void;

/// Releases resources owned by a completed or discarded hardware job.
pub const HwCompleteFn = *const fn () callconv(.c) void;

/// Receives a worker-owned job copy; the pointer remains valid only during the callback.
pub const HwJobFn = *const fn (job: *anyopaque) callconv(.c) void;

/// Copies `source` into one mapped framebuffer page of `page_offset` bytes in; `page.len` is the page stride.
pub const PageCopyFn = *const fn (source: []const u8, page: []u8, page_offset: usize) bool;

/// Describes one software or hardware frame submission.
pub const BlitJob = struct {
    /// Points to caller-owned source bytes.
    ptr: [*]const u8,
    /// Gives bytes to copy.
    len: usize,
    /// Gives the active source bytes in each explicitly laid-out row.
    copy_row_bytes: usize = 0,
    /// Gives the number of explicitly laid-out source rows.
    copy_row_count: usize = 0,
    /// Gives the destination stride for explicitly laid-out rows.
    copy_dst_stride: usize = 0,
    /// Turns explicitly laid-out 32 bpp rows by 180 degrees while copying: an upright logical page lands on a rotated panel in the same pass.
    copy_rotate_180: bool = false,
    /// Writes the whole source into one mapped page in its own layout (a turned panel's display copy);
    /// takes precedence over the row copy. Returns false to drop the frame.
    copy_page: ?PageCopyFn = null,
    /// Gives the source physical address for a contextual hardware submission.
    hw_src_padd: u64 = 0,
    /// Optionally executes a complete ordered hardware plan.
    hw_submit_plan: ?HwPlanFn = null,
    /// Optionally submits a source buffer into a physical destination.
    hw_submit_from_addr: ?HwSubmitFromAddrFn = null,
    /// Waits for a contextual hardware submission fence.
    hw_wait: ?HwWaitFn = null,
    /// Flushes the contextual source buffer before submission.
    hw_flush: ?HwFlushFn = null,
    /// Gives the number of source bytes to flush.
    hw_flush_bytes: u32 = 0,
    /// Supplies the context passed to contextual callbacks.
    hw_context: ?*anyopaque = null,
    /// Reports a contextual hardware failure.
    hw_on_error_ctx: ?HwContextFn = null,
    /// Reports a hardware failure with this submitted job's callback state.
    hw_on_error_job: ?HwJobFn = null,
    /// Reports successful completion of a complete plan after its final fence.
    hw_on_fence_ctx: ?HwContextFn = null,
    /// Supplies the context passed to the post-fence callback.
    hw_on_fence_context: ?*anyopaque = null,
    /// Reports the final fence with this submitted job's callback state.
    hw_on_fence_job: ?HwJobFn = null,
    /// Releases contextual hardware resources after completion or discard.
    hw_on_complete_ctx: ?HwContextFn = null,
    /// Release source ownership after the final fence, before the page flip.
    hw_release_before_pan: bool = false,
    /// The plan put the frame on screen itself; the worker records its page without panning.
    hw_presents: bool = false,
    /// Releases callback-owned state after completion or discard.
    hw_on_complete_job: ?HwJobFn = null,
    /// Identifies the framebuffer page associated with this job's callbacks.
    hw_callback_page: u32 = 0,
    /// Tracks a screenshot claim owned by this job's callbacks.
    hw_callback_capture_screenshot: bool = false,
    /// Receives worker and hardware timing points.
    timing: ?*BlitTiming = null,
    /// Optionally submits the frame through a hardware blitter.
    hw_submit_to_addr: ?HwSubmitFn = null,
    /// Gives the destination physical framebuffer address.
    hw_dst_padd: u64 = 0,
    /// Gives the staged source width.
    hw_src_w: u32 = 0,
    /// Gives the staged source height.
    hw_src_h: u32 = 0,
    /// Gives the staged source stride in bytes.
    hw_src_stride: u32 = 0,
    /// Gives the destination rectangle’s left edge.
    hw_dst_x: u32 = 0,
    /// Gives the destination rectangle’s top edge.
    hw_dst_y: u32 = 0,
    /// Gives the destination rectangle’s width.
    hw_dst_w: u32 = 0,
    /// Gives the destination rectangle’s height.
    hw_dst_h: u32 = 0,
    /// Receives hardware submission failures.
    hw_on_error: ?HwErrorFn = null,
    /// Releases hardware resources after completion or replacement.
    hw_on_complete: ?HwCompleteFn = null,
};

/// Coordinates asynchronous framebuffer blits.
/// Holds one window of page-pan timing counters.
pub const PanStats = struct {
    /// Total job-start to pan-done nanoseconds in the window.
    ns_total: u64,
    /// Total job-start to flip-queued nanoseconds in the window.
    gpu_ns_total: u64,
    /// Total pan call nanoseconds in the window.
    flip_ns_total: u64,
    /// Completed pans in the window.
    count: u32,
};

/// Shows a page some other way than an fbdev pan (the XU's DRM page flip); returns false on failure.
pub const PanHook = struct {
    context: *anyopaque,
    panFn: *const fn (context: *anyopaque, info: *const FbVarScreenInfo) bool,
};

pub const BlitThread = struct {
    /// Replaces the fbdev pan when set; survives stop and start.
    pan_hook: ?PanHook = null,
    /// Stores the framebuffer file descriptor.
    fd: i32 = -1,
    /// Stores the active framebuffer configuration.
    var_info: FbVarScreenInfo = undefined,

    /// Owns the worker thread handle.
    thread: ?std.Thread = null,
    /// Tracks worker lifecycle state atomically.
    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// Stores the next page awaiting presentation.
    pending_page: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),
    /// Stores the page currently being processed by the worker.
    in_flight_page: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),
    /// Identifies the contextual job currently being processed by the worker.
    in_flight_context: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),

    /// Stores the page drawn and awaiting flip, or -1.
    flip_page: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),
    /// Stores the page being panned right now, or -1.
    flipping_page: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),
    /// Identifies the contextual job awaiting flip, or 0.
    flip_context: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// Identifies the contextual job being panned, or 0.
    flipping_context: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// Stores the last panned page, or -1 before the first flip.
    displayed_page: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),
    /// Holds the job whose completion waits for its pan or drop.
    flip_job: BlitJob = undefined,
    /// Records when the awaiting job began; guarded by `mutex`.
    flip_start_ns: u64 = 0,
    /// Records when the awaiting job finished GPU work; guarded by `mutex`.
    flip_gpu_done_ns: u64 = 0,
    /// Records when the worker began its current job.
    job_start_ns: u64 = 0,
    /// Owns the flip thread handle.
    flip_thread: ?std.Thread = null,
    /// Keeps the flip thread alive until the worker has stopped.
    flip_running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// Stores queued source jobs.
    jobs: [3]BlitJob = undefined,

    /// Accumulates page-pan nanoseconds; access through `notePan` and `takeStats` while running.
    pan_ns_total: u64 = 0,
    /// Counts completed page pans; access through `notePan` and `takeStats` while running.
    pan_count: u32 = 0,
    /// Accumulates job start to flip queued nanoseconds; guarded by `stats_lock`.
    gpu_ns_total: u64 = 0,
    /// Accumulates pan call nanoseconds; guarded by `stats_lock`.
    flip_ns_total: u64 = 0,
    /// Guards the pan counters between worker and sampler.
    stats_lock: std.atomic.Mutex = .unlocked,

    /// Bounds each wait for the worker before it is reported as stuck.
    wait_timeout_ns: u64 = 2_000_000_000,

    /// Supplies I/O for synchronization.
    io: std.Io = undefined,
    /// Serializes pending-page access.
    mutex: std.Io.Mutex = .init,
    /// Wakes the worker for new pages.
    cond: std.Io.Condition = .init,

    /// Points to the mapped framebuffer memory.
    mmap_ptr: ?[*]u8 = null,

    /// Gives the mapped framebuffer size when known.
    mmap_size: usize = 0,

    /// Gives one mapped page’s byte stride.
    mmap_page_stride: usize = 0,

    /// Reports whether the context belongs to the job being executed, awaiting flip, or flipping.
    pub fn ownsContext(self: *BlitThread, address: usize) bool {
        if (address == 0) return false;
        return self.in_flight_context.load(.acquire) == address or
            self.flip_context.load(.acquire) == address or
            self.flipping_context.load(.acquire) == address;
    }

    fn nowNs() u64 {
        if (comptime builtin.os.tag != .linux) {
            var ts: std.c.timespec = undefined;
            _ = std.c.clock_gettime(.MONOTONIC, &ts);
            if (ts.sec < 0 or ts.nsec < 0) return 0;
            return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
        }

        var ts: linux.timespec = undefined;
        const result = linux.clock_gettime(.MONOTONIC, &ts);
        if (@as(isize, @bitCast(result)) < 0 or ts.sec < 0 or ts.nsec < 0) return 0;
        return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
    }

    fn lockStats(self: *BlitThread) void {
        while (!self.stats_lock.tryLock()) std.atomic.spinLoopHint();
    }

    fn notePan(self: *BlitThread, t0: u64, gpu_done: u64, pan_start: u64, pan_done: u64) void {
        self.lockStats();
        defer self.stats_lock.unlock();
        self.pan_ns_total += pan_done -| t0;
        self.gpu_ns_total += gpu_done -| t0;
        self.flip_ns_total += pan_done -| pan_start;
        self.pan_count += 1;
    }

    /// Reads and zeroes the pan counters as one atomic step against the worker.
    pub fn takeStats(self: *BlitThread) PanStats {
        self.lockStats();
        defer self.stats_lock.unlock();
        const stats: PanStats = .{
            .ns_total = self.pan_ns_total,
            .gpu_ns_total = self.gpu_ns_total,
            .flip_ns_total = self.flip_ns_total,
            .count = self.pan_count,
        };
        self.pan_ns_total = 0;
        self.gpu_ns_total = 0;
        self.flip_ns_total = 0;
        self.pan_count = 0;
        return stats;
    }

    // Sleeps briefly with the mutex released; false once the deadline passed.
    fn waitStep(self: *BlitThread, deadline_ns: u64) bool {
        if (nowNs() >= deadline_ns) return false;
        self.mutex.unlock(self.io);
        self.io.sleep(.fromMicroseconds(200), .awake) catch {}; // best-effort: an interrupted wait only shortens the pacing sleep
        self.mutex.lockUncancelable(self.io);
        return true;
    }

    fn panToPageIndex(self: *BlitThread, page: u32) void {
        self.var_info.yoffset = page * self.var_info.yres;
        self.var_info.activate = FB_ACTIVATE_NOW;
        if (self.pan_hook) |hook| {
            _ = hook.panFn(hook.context, &self.var_info);
            return;
        }
        if (comptime builtin.os.tag != .linux) return;
        _ = linux.ioctl(self.fd, FBIOPAN_DISPLAY, @intFromPtr(&self.var_info));
    }

    fn invokeError(job: *BlitJob) void {
        if (job.hw_on_error) |on_error| on_error();
        if (job.hw_on_error_ctx) |on_error| {
            if (job.hw_context) |context| on_error(context);
        }
        if (job.hw_on_error_job) |on_error| on_error(@ptrCast(job));
    }

    fn invokeFence(job: *BlitJob) void {
        if (job.hw_on_fence_ctx) |on_fence| {
            if (job.hw_on_fence_context) |context| on_fence(context);
        }
        if (job.hw_on_fence_job) |on_fence| on_fence(@ptrCast(job));
    }

    fn invokeComplete(job: *BlitJob) void {
        if (job.hw_on_complete) |on_complete| on_complete();
        if (job.hw_on_complete_ctx) |on_complete| {
            if (job.hw_context) |context| on_complete(context);
        }
        if (job.hw_on_complete_job) |on_complete| on_complete(@ptrCast(job));
    }

    fn executeJob(self: *BlitThread, initial_job: BlitJob, page: u32) void {
        // Keep callbacks in this worker-owned copy; callbacks must not retain its pointer.
        var job = initial_job;
        job.hw_callback_page = page;
        const t0 = nowNs();
        self.job_start_ns = t0;

        if (job.hw_submit_plan) |submit_plan| {
            if (job.hw_context == null) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            if (job.timing) |timing| timing.worker_start_ns = t0;
            const submit_rc = submit_plan(job.hw_context.?, job.hw_dst_padd);
            if (job.timing) |timing| {
                timing.hw_submit_done_ns = nowNs();
                timing.fence_done_ns = nowNs();
            }
            if (submit_rc != 0) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }
            invokeFence(&job);
            if (job.hw_release_before_pan) {
                invokeComplete(&job);
                // The source context can now be reused by the producer.
                job.hw_context = null;
                job.hw_on_complete = null;
                job.hw_on_complete_ctx = null;
                job.hw_on_complete_job = null;
            }
            self.queueFlip(page, job);
            return;
        }

        if (job.hw_submit_from_addr) |gfx_submit| {
            if (job.hw_context == null) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            if (job.timing) |timing| timing.worker_start_ns = t0;
            if (job.hw_flush) |hw_flush| hw_flush(job.hw_context.?, job.hw_flush_bytes);

            var fence: u16 = 0;
            const submit_rc = gfx_submit(
                job.hw_src_padd,
                job.hw_dst_padd,
                job.hw_src_w,
                job.hw_src_h,
                job.hw_src_stride,
                job.hw_dst_x,
                job.hw_dst_y,
                job.hw_dst_w,
                job.hw_dst_h,
                &fence,
            );
            if (job.timing) |timing| timing.hw_submit_done_ns = nowNs();
            if (submit_rc != 0) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            const wait_rc = if (job.hw_wait) |hw_wait| hw_wait(fence) else -1;
            if (job.timing) |timing| timing.fence_done_ns = nowNs();
            if (wait_rc != 0) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            self.queueFlip(page, job);
            return;
        }

        if (job.hw_submit_to_addr) |gfx_submit| {
            const rc = gfx_submit(
                job.hw_dst_padd,
                job.hw_src_w,
                job.hw_src_h,
                job.hw_src_stride,
                job.hw_dst_x,
                job.hw_dst_y,
                job.hw_dst_w,
                job.hw_dst_h,
            );
            if (rc == 0) {
                self.queueFlip(page, job);
                return;
            }
            invokeError(&job);
            invokeComplete(&job);
            return;
        }

        if (self.mmap_ptr == null) {
            invokeComplete(&job);
            return;
        }

        const mmap_base = self.mmap_ptr.?;
        const stride = self.mmap_page_stride;
        if (job.copy_page) |copy_page| {
            const page_offset = std.math.mul(usize, @as(usize, page), stride) catch {
                invokeComplete(&job);
                return;
            };
            const page_end = std.math.add(usize, page_offset, stride) catch {
                invokeComplete(&job);
                return;
            };
            if (stride == 0 or page_end > self.mmap_size or !copy_page(job.ptr[0..job.len], mmap_base[page_offset..page_end], page_offset)) {
                invokeComplete(&job);
                return;
            }
            if (comptime builtin.cpu.arch.isArm()) asm volatile ("dsb sy" ::: .{ .memory = true });
            self.queueFlip(page, job);
            _ = self.flipOnce();
            return;
        }
        const explicit_rows = job.copy_row_bytes != 0 or job.copy_row_count != 0 or job.copy_dst_stride != 0;
        if (explicit_rows) {
            if (job.copy_row_bytes == 0 or job.copy_row_count == 0 or job.copy_dst_stride < job.copy_row_bytes or
                self.mmap_size == 0 or job.copy_row_count > @as(usize, self.var_info.yres))
            {
                invokeComplete(&job);
                return;
            }

            const source_bytes = std.math.mul(usize, job.copy_row_bytes, job.copy_row_count) catch {
                invokeComplete(&job);
                return;
            };
            if (source_bytes > job.len or job.copy_dst_stride > stride) {
                invokeComplete(&job);
                return;
            }

            const page_offset = std.math.mul(usize, @as(usize, page), stride) catch {
                invokeComplete(&job);
                return;
            };
            const page_end = std.math.add(usize, page_offset, stride) catch {
                invokeComplete(&job);
                return;
            };
            if (page_end > self.mmap_size) {
                invokeComplete(&job);
                return;
            }

            const last_row_offset = std.math.mul(usize, job.copy_row_count - 1, job.copy_dst_stride) catch {
                invokeComplete(&job);
                return;
            };
            const last_row_end = std.math.add(usize, last_row_offset, job.copy_row_bytes) catch {
                invokeComplete(&job);
                return;
            };
            if (last_row_end > stride) {
                invokeComplete(&job);
                return;
            }

            if (job.copy_rotate_180 and job.copy_row_bytes % 4 != 0) {
                invokeComplete(&job);
                return;
            }
            var row: usize = 0;
            while (row < job.copy_row_count) : (row += 1) {
                const source_offset = row * job.copy_row_bytes;
                const destination_row = if (job.copy_rotate_180) job.copy_row_count - 1 - row else row;
                const destination_offset = std.math.add(usize, page_offset, destination_row * job.copy_dst_stride) catch {
                    invokeComplete(&job);
                    return;
                };
                const destination_end = std.math.add(usize, destination_offset, job.copy_row_bytes) catch {
                    invokeComplete(&job);
                    return;
                };
                if (destination_end > page_end or destination_end > self.mmap_size) {
                    invokeComplete(&job);
                    return;
                }
                if (job.copy_rotate_180) {
                    copyRowReversed(mmap_base[destination_offset..destination_end], job.ptr[source_offset..][0..job.copy_row_bytes]);
                } else {
                    @memcpy(
                        mmap_base[destination_offset..destination_end],
                        job.ptr[source_offset..][0..job.copy_row_bytes],
                    );
                }
            }
        } else {
            const page_offset = std.math.mul(usize, @as(usize, page), stride) catch {
                invokeComplete(&job);
                return;
            };
            const destination_end = std.math.add(usize, page_offset, job.len) catch {
                invokeComplete(&job);
                return;
            };
            if (job.len > stride or (self.mmap_size != 0 and destination_end > self.mmap_size)) {
                invokeComplete(&job);
                return;
            }
            @memcpy(mmap_base[page_offset..destination_end], job.ptr[0..job.len]);
        }
        if (comptime builtin.cpu.arch.isArm()) asm volatile ("dsb sy" ::: .{ .memory = true });
        self.queueFlip(page, job);
        _ = self.flipOnce();
    }

    // Hands a drawn page to the flip thread; an unflipped older page is dropped.
    fn queueFlip(self: *BlitThread, page: u32, job: BlitJob) void {
        self.mutex.lockUncancelable(self.io);
        const old_page = self.flip_page.load(.acquire);
        var old_job = self.flip_job;
        self.flip_job = job;
        self.flip_start_ns = self.job_start_ns;
        self.flip_gpu_done_ns = nowNs();
        self.flip_context.store(if (job.hw_context) |context| @intFromPtr(context) else 0, .release);
        self.flip_page.store(@intCast(page), .release);
        self.mutex.unlock(self.io);
        self.cond.broadcast(self.io);

        if (old_page >= 0) invokeComplete(&old_job);
    }

    /// Pans the awaiting page if any, then completes its job; false when nothing flipped.
    pub fn flipOnce(self: *BlitThread) bool {
        self.mutex.lockUncancelable(self.io);
        const page = self.flip_page.load(.acquire);
        if (page < 0 or self.flipping_page.load(.acquire) >= 0) {
            self.mutex.unlock(self.io);
            return false;
        }
        var job = self.flip_job;
        const start_ns = self.flip_start_ns;
        const gpu_done_ns = self.flip_gpu_done_ns;
        // Brief window: context is in neither slot, so ownsContext may miss it.
        self.flipping_context.store(self.flip_context.swap(0, .acq_rel), .release);
        self.flip_page.store(-1, .release);
        self.flipping_page.store(page, .release);
        self.mutex.unlock(self.io);

        const pan_start = nowNs();
        if (!job.hw_presents) self.panToPageIndex(@intCast(page));
        const pan_done = nowNs();
        if (job.timing) |timing| timing.pan_done_ns = pan_done;
        self.notePan(start_ns, gpu_done_ns, pan_start, pan_done);

        self.mutex.lockUncancelable(self.io);
        self.displayed_page.store(page, .release);
        self.mutex.unlock(self.io);
        self.cond.broadcast(self.io);

        invokeComplete(&job);

        self.mutex.lockUncancelable(self.io);
        self.flipping_context.store(0, .release);
        self.flipping_page.store(-1, .release);
        self.mutex.unlock(self.io);
        self.cond.broadcast(self.io);
        return true;
    }

    fn flipLoop(self: *BlitThread) void {
        while (true) {
            self.mutex.lockUncancelable(self.io);
            while (self.flip_page.load(.acquire) < 0 and self.flip_running.load(.acquire)) {
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
            const has_page = self.flip_page.load(.acquire) >= 0;
            self.mutex.unlock(self.io);
            if (!has_page) break;
            if (!self.flipOnce()) self.io.sleep(.fromMicroseconds(200), .awake) catch {}; // best-effort: an interrupted wait only shortens the pacing sleep
        }
    }

    fn loop(self: *BlitThread) void {
        while (true) {
            self.mutex.lockUncancelable(self.io);
            while (self.pending_page.load(.acquire) < 0 and self.running.load(.acquire)) {
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
            const page = self.pending_page.swap(-1, .acq_rel);
            const keep_running = self.running.load(.acquire);
            if (page >= 0) {
                self.in_flight_page.store(page, .release);
                const job = self.jobs[@intCast(page)];
                const context_address = if (job.hw_context) |context| @intFromPtr(context) else 0;
                self.in_flight_context.store(context_address, .release);
                self.mutex.unlock(self.io);
                self.executeJob(job, @intCast(page));
                self.mutex.lockUncancelable(self.io);
                self.in_flight_context.store(0, .release);
                self.in_flight_page.store(-1, .release);
                self.cond.broadcast(self.io);
                self.mutex.unlock(self.io);
            } else {
                self.mutex.unlock(self.io);
                if (!keep_running) break;
            }
        }
    }

    /// Starts worker; false means creation failed.
    pub fn start(self: *BlitThread, fd: i32, var_info: FbVarScreenInfo, io: std.Io) bool {
        self.fd = fd;
        self.var_info = var_info;
        self.io = io;
        self.in_flight_page.store(-1, .release);
        self.in_flight_context.store(0, .release);
        self.flip_page.store(-1, .release);
        self.flipping_page.store(-1, .release);
        self.flip_context.store(0, .release);
        self.flipping_context.store(0, .release);
        self.displayed_page.store(-1, .release);
        self.resetStats();
        self.running.store(true, .release);
        self.flip_running.store(true, .release);

        self.flip_thread = std.Thread.spawn(.{}, flipLoop, .{self}) catch {
            self.running.store(false, .release);
            self.flip_running.store(false, .release);
            return false;
        };
        self.thread = std.Thread.spawn(.{}, loop, .{self}) catch {
            self.running.store(false, .release);
            self.flip_running.store(false, .release);
            self.cond.broadcast(self.io);
            if (self.flip_thread) |t| t.join();
            self.flip_thread = null;
            return false;
        };
        return true;
    }

    /// Queues a page copy asynchronously.
    pub fn submit(self: *BlitThread, page: u32, job: BlitJob) void {
        self.mutex.lockUncancelable(self.io);
        const old_page = self.pending_page.load(.acquire);
        const old_job = if (old_page >= 0) self.jobs[@intCast(old_page)] else null;
        self.jobs[page] = job;
        self.pending_page.store(@intCast(page), .release);
        self.mutex.unlock(self.io);

        if (old_job) |queued_job| {
            var replaced_job = queued_job;
            invokeComplete(&replaced_job);
        }
        self.cond.broadcast(self.io);
    }

    /// Reuses a queued job's page, else takes the lowest page absent from `busy_mask`; null when all three are busy.
    pub fn chooseFreePage(queued: ?u2, busy_mask: u3) ?u2 {
        if (queued) |page| return page;
        var page: u2 = 0;
        while (page < 3) : (page += 1) {
            if (busy_mask & (@as(u3, 1) << page) == 0) return page;
        }
        return null;
    }

    // Marks pages being drawn, awaiting or undergoing a pan, or on screen; assumes the worker mutex is held.
    fn busyPageMask(self: *const BlitThread, displayed: u32) u3 {
        var mask: u3 = 0;
        const pages = [_]i32{
            self.in_flight_page.load(.acquire),
            self.flip_page.load(.acquire),
            self.flipping_page.load(.acquire),
            self.displayed_page.load(.acquire),
            if (displayed < 3) @intCast(displayed) else -1,
        };
        for (pages) |page| {
            if (page >= 0 and page < 3) mask |= @as(u3, 1) << @intCast(page);
        }
        return mask;
    }

    fn submitPage(self: *const BlitThread, displayed: u32) ?u2 {
        const queued_page = self.pending_page.load(.acquire);
        const queued: ?u2 = if (queued_page >= 0) @intCast(queued_page) else null;
        return chooseFreePage(queued, self.busyPageMask(displayed));
    }

    /// Waits until `submitChoosingPage` can pick a page; false on timeout. Call without locks a job callback takes.
    pub fn waitUntilSubmitPageAvailable(self: *BlitThread, displayed: u32) bool {
        const deadline = nowNs() +| self.wait_timeout_ns;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (self.submitPage(displayed) == null) {
            if (!self.waitStep(deadline)) return false;
        }
        return true;
    }

    /// Result of `submitChoosingPage`: the chosen page and any job it displaced.
    pub const ChosenSubmit = struct {
        /// Gives the page the new job targets.
        page: u2,
        /// Holds a queued job that the new job replaced and that still needs `finishSubmit`.
        replaced: ?BlitJob,
    };

    /// Builds the job for a page chosen under the worker lock; null rejects the submission.
    pub const ChosenJobBuilder = *const fn (context: *anyopaque, page: u2) ?BlitJob;

    /// Queues a job on a free worker-chosen page or returns null; `build` must not lock the worker; call `finishSubmit` after.
    pub fn submitChoosingPage(
        self: *BlitThread,
        displayed: u32,
        context: *anyopaque,
        build: ChosenJobBuilder,
    ) ?ChosenSubmit {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const queued = self.pending_page.load(.acquire) >= 0;
        const page = self.submitPage(displayed) orelse return null;

        const job = build(context, page) orelse return null;
        const old_job = if (queued) self.jobs[page] else null;
        self.jobs[page] = job;
        self.pending_page.store(page, .release);
        return .{ .page = page, .replaced = old_job };
    }

    /// Completes a job displaced by `submitChoosingPage` and wakes the worker; call without presenter locks.
    pub fn finishSubmit(self: *BlitThread, replaced: ?BlitJob) void {
        if (replaced) |queued_job| {
            var replaced_job = queued_job;
            invokeComplete(&replaced_job);
        }
        self.cond.broadcast(self.io);
    }

    /// Discards queued and unflipped pages and releases their source resources.
    pub fn discardPending(self: *BlitThread) void {
        self.mutex.lockUncancelable(self.io);
        const page = self.pending_page.swap(-1, .acq_rel);
        const job = if (page >= 0) self.jobs[@intCast(page)] else undefined;
        self.mutex.unlock(self.io);

        if (page >= 0) {
            var discarded_job = job;
            invokeComplete(&discarded_job);
            self.cond.broadcast(self.io);
        }

        self.mutex.lockUncancelable(self.io);
        const flip = self.flip_page.swap(-1, .acq_rel);
        self.flip_context.store(0, .release);
        var flip_discarded = self.flip_job;
        self.mutex.unlock(self.io);
        if (flip >= 0) {
            invokeComplete(&flip_discarded);
            self.cond.broadcast(self.io);
        }
    }

    /// Waits until no page is queued, being processed, or awaiting flip; false if the bounded wait expired.
    pub fn waitUntilIdle(self: *BlitThread) bool {
        const deadline = nowNs() +| self.wait_timeout_ns;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (self.pending_page.load(.acquire) >= 0 or self.in_flight_page.load(.acquire) >= 0 or
            self.flip_page.load(.acquire) >= 0 or self.flipping_page.load(.acquire) >= 0)
        {
            if (!self.waitStep(deadline)) return false;
        }
        return true;
    }

    /// Waits for the page to leave queued, active, awaiting-flip, and displayed use; false on invalid page or timeout.
    pub fn waitUntilPageAvailable(self: *BlitThread, page: u32) bool {
        if (page >= self.jobs.len) return false;
        const deadline = nowNs() +| self.wait_timeout_ns;
        const page_i: i32 = @intCast(page);
        if (!self.running.load(.acquire) and
            self.pending_page.load(.acquire) < 0 and
            self.in_flight_page.load(.acquire) < 0 and
            self.flip_page.load(.acquire) < 0 and
            self.flipping_page.load(.acquire) < 0) return true;

        self.mutex.lockUncancelable(self.io);
        while (true) {
            const pending_page = self.pending_page.load(.acquire);
            const in_flight_page = self.in_flight_page.load(.acquire);
            const flip_page = self.flip_page.load(.acquire);
            const flipping_page = self.flipping_page.load(.acquire);
            // The displayed page only blocks while newer work can replace it.
            const pipeline_busy = pending_page >= 0 or in_flight_page >= 0 or flip_page >= 0 or flipping_page >= 0;
            const busy_page = page_i == flip_page or page_i == flipping_page or
                (pipeline_busy and page_i == self.displayed_page.load(.acquire));
            if (pending_page != page_i and in_flight_page != page_i and !busy_page) break;

            if (!self.running.load(.acquire) and pending_page == page_i and in_flight_page != page_i) {
                const pending_job = self.jobs[@intCast(page)];
                _ = self.pending_page.swap(-1, .acq_rel);
                self.mutex.unlock(self.io);

                var discarded_job = pending_job;
                invokeComplete(&discarded_job);
                self.cond.broadcast(self.io);
                return true;
            }
            if (!self.waitStep(deadline)) {
                self.mutex.unlock(self.io);
                return false;
            }
        }
        self.mutex.unlock(self.io);
        return true;
    }

    /// Stops both threads, flipping the final awaiting page so the last frame shows.
    pub fn stop(self: *BlitThread) void {
        if (self.thread == null and self.pending_page.load(.acquire) < 0 and
            self.flip_page.load(.acquire) < 0) return;
        if (self.thread != null) _ = self.waitUntilIdle();

        self.mutex.lockUncancelable(self.io);
        const pending_page = self.pending_page.swap(-1, .acq_rel);
        const pending_job = if (pending_page >= 0) self.jobs[@intCast(pending_page)] else undefined;
        self.running.store(false, .release);
        const thread = self.thread;
        self.mutex.unlock(self.io);

        if (thread) |t| {
            self.cond.broadcast(self.io);
            t.join();
            self.thread = null;
        }

        self.mutex.lockUncancelable(self.io);
        self.flip_running.store(false, .release);
        const flip_thread = self.flip_thread;
        self.mutex.unlock(self.io);
        if (flip_thread) |t| {
            self.cond.broadcast(self.io);
            t.join();
            self.flip_thread = null;
        }

        if (pending_page >= 0) {
            var stopped_job = pending_job;
            invokeComplete(&stopped_job);
        }
        _ = self.flipOnce();
    }

    /// Drains active work before stopping, while preserving cleanup for an
    /// inactive worker that cannot execute a queued job.
    pub fn drainAndStop(self: *BlitThread) void {
        if (self.thread != null) _ = self.waitUntilIdle();
        self.stop();
    }

    /// Clears accumulated pan timing counters.
    pub fn resetStats(self: *BlitThread) void {
        _ = self.takeStats();
    }
};

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Executes the original worker job against its existing storage.
    pub const executeJob = ModuleTestOwner.BlitThread.executeJob;
    /// Queues a drawn page for the flip thread.
    pub const queueFlip = ModuleTestOwner.BlitThread.queueFlip;
} else struct {};

/// Copies one row of 32 bpp pixels with their order reversed; both slices hold the same whole number of pixels.
pub fn copyRowReversed(destination: []u8, source: []const u8) void {
    const count = source.len / 4;
    std.debug.assert(destination.len == source.len and source.len % 4 == 0);
    var index: usize = 0;
    // Four pixels per step: load, reverse lanes, store mirrored (NEON vrev on the target).
    while (index + 4 <= count) : (index += 4) {
        const pixels: @Vector(4, u32) = @bitCast(source[index * 4 ..][0..16].*);
        const reversed = @shuffle(u32, pixels, undefined, [4]i32{ 3, 2, 1, 0 });
        destination[(count - index - 4) * 4 ..][0..16].* = @bitCast(reversed);
    }
    while (index < count) : (index += 1) {
        const value = std.mem.readInt(u32, source[index * 4 ..][0..4], .little);
        std.mem.writeInt(u32, destination[(count - 1 - index) * 4 ..][0..4], value, .little);
    }
}
