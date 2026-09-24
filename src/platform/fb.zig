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

test "checked page pan exposes an observable result" {
    const pan_fn: *const fn (i32, *FbVarScreenInfo, u1) bool = panToPageChecked;
    _ = pan_fn;
}

test "surface layout validation rejects incompatible framebuffer geometry" {
    var var_info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    var_info.xres = 752;
    var_info.yres = 560;
    var_info.xres_virtual = 752;
    var_info.yres_virtual = 1120;
    var_info.bits_per_pixel = 32;
    var_info.red = .{ .offset = 16, .length = 8, .msb_right = 0 };
    var_info.green = .{ .offset = 8, .length = 8, .msb_right = 0 };
    var_info.blue = .{ .offset = 0, .length = 8, .msb_right = 0 };
    var_info.transp = .{ .offset = 24, .length = 8, .msb_right = 0 };

    var fixed_info: FbFixScreenInfo = std.mem.zeroes(FbFixScreenInfo);
    fixed_info.line_length = 752 * 4;
    fixed_info.smem_len = 560 * fixed_info.line_length * 2;

    try std.testing.expect(validateSurfaceLayout(&var_info, &fixed_info, 752, 560, 4, 2));

    var_info.bits_per_pixel = 24;
    try std.testing.expect(!validateSurfaceLayout(&var_info, &fixed_info, 752, 560, 4, 2));
    var_info.bits_per_pixel = 32;
    var_info.yres_virtual = 560;
    try std.testing.expect(!validateSurfaceLayout(&var_info, &fixed_info, 752, 560, 4, 2));
    var_info.yres_virtual = 1120;
    fixed_info.smem_len = 560 * fixed_info.line_length;
    try std.testing.expect(!validateSurfaceLayout(&var_info, &fixed_info, 752, 560, 4, 2));
    fixed_info.smem_len = 560 * fixed_info.line_length * 2;
    fixed_info.line_length = 752 * 4 - 1;
    try std.testing.expect(!validateSurfaceLayout(&var_info, &fixed_info, 752, 560, 4, 1));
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
pub const GfxSubmitFn = *const fn (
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
pub const GfxSubmitFromAddrFn = *const fn (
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
pub const GfxWaitFn = *const fn (fence: u16) callconv(.c) i32;

/// Flushes caller-owned source bytes before a hardware submission.
pub const GfxFlushFn = *const fn (context: *anyopaque, used_bytes: u32) callconv(.c) void;

/// Notifies a caller-owned context about a hardware job event.
pub const GfxContextFn = *const fn (context: *anyopaque) callconv(.c) void;

/// Executes a complete ordered hardware plan against a physical destination page.
pub const GfxPlanFn = *const fn (context: *anyopaque, dst_padd: u64) callconv(.c) i32;

/// Captures worker and hardware presentation timestamps for one job.
pub const BlitTiming = struct {
    worker_start_ns: u64 = 0,
    gfx_submit_done_ns: u64 = 0,
    fence_done_ns: u64 = 0,
    pan_done_ns: u64 = 0,
};

/// Disables a failed optional hardware presenter.
pub const GfxErrorFn = *const fn () callconv(.c) void;

/// Releases resources owned by a completed or discarded hardware job.
pub const GfxCompleteFn = *const fn () callconv(.c) void;

/// Receives a worker-owned copy of a hardware job at an event boundary.
/// The pointer is valid only for the duration of the callback.
pub const GfxJobFn = *const fn (job: *anyopaque) callconv(.c) void;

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
    /// Gives the source physical address for a contextual hardware submission.
    gfx_src_padd: u64 = 0,
    /// Optionally executes a complete ordered hardware plan.
    gfx_submit_plan: ?GfxPlanFn = null,
    /// Optionally submits a source buffer into a physical destination.
    gfx_submit_from_addr: ?GfxSubmitFromAddrFn = null,
    /// Waits for a contextual hardware submission fence.
    gfx_wait: ?GfxWaitFn = null,
    /// Flushes the contextual source buffer before submission.
    gfx_flush: ?GfxFlushFn = null,
    /// Gives the number of source bytes to flush.
    gfx_flush_bytes: u32 = 0,
    /// Supplies the context passed to contextual callbacks.
    gfx_context: ?*anyopaque = null,
    /// Reports a contextual hardware failure.
    gfx_on_error_ctx: ?GfxContextFn = null,
    /// Reports a hardware failure with this submitted job's callback state.
    gfx_on_error_job: ?GfxJobFn = null,
    /// Reports successful completion of a complete plan after its final fence.
    gfx_on_fence_ctx: ?GfxContextFn = null,
    /// Supplies the context passed to the post-fence callback.
    gfx_on_fence_context: ?*anyopaque = null,
    /// Reports the final fence with this submitted job's callback state.
    gfx_on_fence_job: ?GfxJobFn = null,
    /// Releases contextual hardware resources after completion or discard.
    gfx_on_complete_ctx: ?GfxContextFn = null,
    /// Releases callback-owned state after completion or discard.
    gfx_on_complete_job: ?GfxJobFn = null,
    /// Identifies the framebuffer page associated with this job's callbacks.
    gfx_callback_page: u32 = 0,
    /// Tracks a screenshot claim owned by this job's callbacks.
    gfx_callback_capture_screenshot: bool = false,
    /// Receives worker and hardware timing points.
    timing: ?*BlitTiming = null,
    /// Optionally submits the frame through a hardware blitter.
    gfx_submit_to_addr: ?GfxSubmitFn = null,
    /// Gives the destination physical framebuffer address.
    gfx_dst_padd: u64 = 0,
    /// Gives the staged source width.
    gfx_src_w: u32 = 0,
    /// Gives the staged source height.
    gfx_src_h: u32 = 0,
    /// Gives the staged source stride in bytes.
    gfx_src_stride: u32 = 0,
    /// Gives the destination rectangle’s left edge.
    gfx_dst_x: u32 = 0,
    /// Gives the destination rectangle’s top edge.
    gfx_dst_y: u32 = 0,
    /// Gives the destination rectangle’s width.
    gfx_dst_w: u32 = 0,
    /// Gives the destination rectangle’s height.
    gfx_dst_h: u32 = 0,
    /// Receives hardware submission failures.
    gfx_on_error: ?GfxErrorFn = null,
    /// Releases hardware resources after completion or replacement.
    gfx_on_complete: ?GfxCompleteFn = null,
};

test "BlitJob defaults to the software copy path" {
    const source = [_]u8{0};
    const job = BlitJob{ .ptr = &source, .len = source.len };

    try std.testing.expect(job.gfx_submit_to_addr == null);
    try std.testing.expectEqual(@as(u64, 0), job.gfx_dst_padd);
    try std.testing.expect(job.gfx_on_error == null);
    try std.testing.expect(job.gfx_on_complete == null);
}

test "BlitThread copies explicit software rows without copying destination padding" {
    const source = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    var mapped = [_]u8{0xee} ** 24;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 2;
    var worker = BlitThread{
        .fd = -1,
        .var_info = info,
        .mmap_ptr = &mapped,
        .mmap_size = mapped.len,
        .mmap_page_stride = 12,
    };

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .copy_row_bytes = 4,
        .copy_row_count = 2,
        .copy_dst_stride = 6,
    }, 1);

    try std.testing.expectEqualSlices(u8, source[0..4], mapped[12..16]);
    try std.testing.expectEqualSlices(u8, source[4..8], mapped[18..22]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xee} ** 2), mapped[16..18]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xee} ** 2), mapped[22..24]);
}

var test_gfx_submit_calls: u32 = 0;
var test_gfx_complete_calls: u32 = 0;
var test_gfx_error_calls: u32 = 0;

const TestCallbackState = struct {
    errors: u32 = 0,
    completions: u32 = 0,
    submits: u32 = 0,
    waits: u32 = 0,
    fences: u32 = 0,
    events: [8]u8 = undefined,
    event_count: usize = 0,
    pan_yoffset: ?*const u32 = null,
    pan_yoffset_value: u32 = 0,

    fn recordEvent(self: *TestCallbackState, event: u8) void {
        self.events[self.event_count] = event;
        self.event_count += 1;
    }
};

var test_callback_state: TestCallbackState = .{};

fn testGfxSubmit(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    _ = dst_padd;
    _ = src_w;
    _ = src_h;
    _ = src_stride_bytes;
    _ = dst_x;
    _ = dst_y;
    _ = dst_w;
    _ = dst_h;
    test_gfx_submit_calls += 1;
    return 0;
}

fn testGfxComplete() callconv(.c) void {
    test_gfx_complete_calls += 1;
}

fn testGfxSubmitFailure(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    _ = dst_padd;
    _ = src_w;
    _ = src_h;
    _ = src_stride_bytes;
    _ = dst_x;
    _ = dst_y;
    _ = dst_w;
    _ = dst_h;
    return -1;
}

fn testGfxError() callconv(.c) void {
    test_gfx_error_calls += 1;
}

var test_gfx_job_page: u32 = 0;

fn testGfxJobError(job_context: *anyopaque) callconv(.c) void {
    const job: *BlitJob = @ptrCast(@alignCast(job_context));
    test_gfx_job_page = job.gfx_callback_page;
}

const LeaseFailureCallbackState = struct {
    lease_held: bool = true,
    fallback_saw_lease_held: bool = false,
    lease_released_after_fallback: bool = false,
};

fn testFallbackWhileLeaseHeld(context: *anyopaque) callconv(.c) void {
    const state: *LeaseFailureCallbackState = @ptrCast(@alignCast(context));
    state.fallback_saw_lease_held = state.lease_held;
}

fn testReleaseLeaseAfterFallback(context: *anyopaque) callconv(.c) void {
    const state: *LeaseFailureCallbackState = @ptrCast(@alignCast(context));
    state.lease_released_after_fallback = state.fallback_saw_lease_held;
    state.lease_held = false;
}

const JobCallbackRaceState = struct {
    id: u32,
    started: ?*std.atomic.Value(bool) = null,
    release: ?*std.atomic.Value(bool) = null,
    fail: bool = false,
    error_id: *std.atomic.Value(u32),
    error_capture: *std.atomic.Value(bool),
    fence_id: *std.atomic.Value(u32),
    complete_id: *std.atomic.Value(u32),
};

fn jobCallbackRaceState(job: *BlitJob) *JobCallbackRaceState {
    return @ptrCast(@alignCast(job.gfx_context.?));
}

fn testJobCallbackPlan(context: *anyopaque, dst_padd: u64) callconv(.c) i32 {
    _ = dst_padd;
    const state: *JobCallbackRaceState = @ptrCast(@alignCast(context));
    if (state.started) |started| {
        started.store(true, .release);
        while (!state.release.?.load(.acquire)) std.atomic.spinLoopHint();
    }
    return if (state.fail) -1 else 0;
}

fn testJobCallbackError(job_context: *anyopaque) callconv(.c) void {
    const job: *BlitJob = @ptrCast(@alignCast(job_context));
    const state = jobCallbackRaceState(job);
    state.error_id.store(state.id, .release);
    state.error_capture.store(job.gfx_callback_capture_screenshot, .release);
}

fn testJobCallbackFence(job_context: *anyopaque) callconv(.c) void {
    const job: *BlitJob = @ptrCast(@alignCast(job_context));
    const state = jobCallbackRaceState(job);
    state.fence_id.store(state.id, .release);
}

fn testJobCallbackComplete(job_context: *anyopaque) callconv(.c) void {
    const job: *BlitJob = @ptrCast(@alignCast(job_context));
    const state = jobCallbackRaceState(job);
    state.complete_id.store(state.id, .release);
}

const PageReusePlanState = struct {
    started: *std.atomic.Value(bool),
    release: *std.atomic.Value(bool),
    observed_byte: *std.atomic.Value(u8),
    target: *u8,
};

fn testPageReusePlan(context: *anyopaque, dst_padd: u64) callconv(.c) i32 {
    _ = dst_padd;
    const state: *PageReusePlanState = @ptrCast(@alignCast(context));
    state.started.store(true, .release);
    while (!state.release.load(.acquire)) std.atomic.spinLoopHint();
    state.observed_byte.store(state.target.*, .release);
    return 0;
}

fn testSubmitFromAddr(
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
) callconv(.c) i32 {
    _ = src_padd;
    _ = dst_padd;
    _ = src_w;
    _ = src_h;
    _ = src_stride_bytes;
    _ = dst_x;
    _ = dst_y;
    _ = dst_w;
    _ = dst_h;
    test_callback_state.submits += 1;
    fence.* = 7;
    return 0;
}

fn testSubmitFromAddrFailure(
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
) callconv(.c) i32 {
    _ = src_padd;
    _ = dst_padd;
    _ = src_w;
    _ = src_h;
    _ = src_stride_bytes;
    _ = dst_x;
    _ = dst_y;
    _ = dst_w;
    _ = dst_h;
    _ = fence;
    test_callback_state.submits += 1;
    return -1;
}

fn testPlanSubmit(context: *anyopaque, dst_padd: u64) callconv(.c) i32 {
    _ = dst_padd;
    const state: *TestCallbackState = @ptrCast(@alignCast(context));
    state.submits += 1;
    state.recordEvent('s');
    return 0;
}

fn testPlanSubmitFailure(context: *anyopaque, dst_padd: u64) callconv(.c) i32 {
    _ = dst_padd;
    const state: *TestCallbackState = @ptrCast(@alignCast(context));
    state.submits += 1;
    state.recordEvent('s');
    return -1;
}

fn testFenceCallback(context: *anyopaque) callconv(.c) void {
    const state: *TestCallbackState = @ptrCast(@alignCast(context));
    state.fences += 1;
    state.recordEvent('f');
}

fn testWait(fence: u16) callconv(.c) i32 {
    _ = fence;
    test_callback_state.waits += 1;
    return 0;
}

fn testContextError(context: *anyopaque) callconv(.c) void {
    const state: *TestCallbackState = @ptrCast(@alignCast(context));
    state.errors += 1;
    state.recordEvent('e');
}

fn testContextComplete(context: *anyopaque) callconv(.c) void {
    const state: *TestCallbackState = @ptrCast(@alignCast(context));
    if (state.pan_yoffset) |pan_yoffset| {
        if (pan_yoffset.* == state.pan_yoffset_value) state.recordEvent('p');
    }
    state.completions += 1;
    state.recordEvent('c');
}

fn testContextFlush(context: *anyopaque, used_bytes: u32) callconv(.c) void {
    _ = context;
    _ = used_bytes;
}

test "BlitThread pans after a successful hardware submission" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var mapped = [_]u8{0xaa} ** source.len;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .fd = -1,
        .var_info = info,
        .mmap_ptr = mapped[0..].ptr,
        .mmap_page_stride = mapped.len,
    };
    test_gfx_submit_calls = 0;
    test_gfx_complete_calls = 0;
    defer {
        test_gfx_submit_calls = 0;
        test_gfx_complete_calls = 0;
    }

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_to_addr = testGfxSubmit,
        .gfx_on_complete = testGfxComplete,
    }, 0);

    try std.testing.expectEqual(@as(u32, 1), test_gfx_submit_calls);
    try std.testing.expectEqual(@as(u32, 1), test_gfx_complete_calls);
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xaa} ** source.len), mapped[0..]);
}

test "BlitThread does not pan an unrendered fallback after hardware failure" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var mapped = [_]u8{0xaa} ** source.len;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .fd = -1,
        .var_info = info,
        .mmap_ptr = mapped[0..].ptr,
        .mmap_page_stride = mapped.len,
    };
    test_gfx_error_calls = 0;
    test_gfx_complete_calls = 0;
    defer {
        test_gfx_error_calls = 0;
        test_gfx_complete_calls = 0;
    }

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_to_addr = testGfxSubmitFailure,
        .gfx_on_error = testGfxError,
        .gfx_on_complete = testGfxComplete,
    }, 0);

    try std.testing.expectEqual(@as(u32, 1), test_gfx_error_calls);
    try std.testing.expectEqual(@as(u32, 1), test_gfx_complete_calls);
    try std.testing.expectEqual(@as(u32, 0), worker.pan_count);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xaa} ** source.len), mapped[0..]);
}

test "BlitThread runs staged fallback callback before releasing its frame lease" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{ .fd = -1, .var_info = info };
    var state = LeaseFailureCallbackState{};

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_to_addr = testGfxSubmitFailure,
        .gfx_context = @ptrCast(&state),
        .gfx_on_error_ctx = testFallbackWhileLeaseHeld,
        .gfx_on_complete_ctx = testReleaseLeaseAfterFallback,
    }, 0);

    try std.testing.expect(state.fallback_saw_lease_held);
    try std.testing.expect(state.lease_released_after_fallback);
    try std.testing.expect(!state.lease_held);
}

test "BlitThread job failure callback receives the executing page" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{ .fd = -1, .var_info = info };
    test_gfx_job_page = 99;
    defer test_gfx_job_page = 0;

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_to_addr = testGfxSubmitFailure,
        .gfx_on_error_job = testGfxJobError,
        .gfx_callback_page = 1,
    }, 2);

    try std.testing.expectEqual(@as(u32, 2), test_gfx_job_page);
}

test "BlitThread preserves in-flight callback state when a later job reuses its slot" {
    const source = [_]u8{1};
    var first_started = std.atomic.Value(bool).init(false);
    var first_release = std.atomic.Value(bool).init(false);
    var first_error_id = std.atomic.Value(u32).init(0);
    var first_error_capture = std.atomic.Value(bool).init(false);
    var first_fence_id = std.atomic.Value(u32).init(0);
    var first_complete_id = std.atomic.Value(u32).init(0);
    var second_error_id = std.atomic.Value(u32).init(0);
    var second_error_capture = std.atomic.Value(bool).init(false);
    var second_fence_id = std.atomic.Value(u32).init(0);
    var second_complete_id = std.atomic.Value(u32).init(0);
    var first_state = JobCallbackRaceState{
        .id = 1,
        .started = &first_started,
        .release = &first_release,
        .fail = true,
        .error_id = &first_error_id,
        .error_capture = &first_error_capture,
        .fence_id = &first_fence_id,
        .complete_id = &first_complete_id,
    };
    var second_state = JobCallbackRaceState{
        .id = 2,
        .error_id = &second_error_id,
        .error_capture = &second_error_capture,
        .fence_id = &second_fence_id,
        .complete_id = &second_complete_id,
    };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{ .io = std.testing.io };
    try std.testing.expect(worker.start(-1, info, std.testing.io));
    defer worker.stop();
    defer first_release.store(true, .release);

    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_plan = testJobCallbackPlan,
        .gfx_context = @ptrCast(&first_state),
        .gfx_on_error_job = testJobCallbackError,
        .gfx_on_complete_job = testJobCallbackComplete,
        .gfx_callback_capture_screenshot = true,
    });

    while (!first_started.load(.acquire)) std.atomic.spinLoopHint();

    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_plan = testJobCallbackPlan,
        .gfx_context = @ptrCast(&second_state),
        .gfx_on_error_job = testJobCallbackError,
        .gfx_on_fence_job = testJobCallbackFence,
        .gfx_on_complete_job = testJobCallbackComplete,
    });
    first_release.store(true, .release);
    worker.waitUntilIdle();

    try std.testing.expectEqual(@as(u32, 1), first_error_id.load(.acquire));
    try std.testing.expect(first_error_capture.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), first_fence_id.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), first_complete_id.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), second_error_id.load(.acquire));
    try std.testing.expectEqual(@as(u32, 2), second_fence_id.load(.acquire));
    try std.testing.expectEqual(@as(u32, 2), second_complete_id.load(.acquire));
}

test "BlitThread does not allow an in-flight page to be reused" {
    const source = [_]u8{1};
    var target: u8 = 1;
    var job_started = std.atomic.Value(bool).init(false);
    var job_release = std.atomic.Value(bool).init(false);
    var observed_byte = std.atomic.Value(u8).init(0);
    var waiter_started = std.atomic.Value(bool).init(false);
    var waiter_done = std.atomic.Value(bool).init(false);
    var job_state = PageReusePlanState{
        .started = &job_started,
        .release = &job_release,
        .observed_byte = &observed_byte,
        .target = &target,
    };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{ .io = std.testing.io };
    try std.testing.expect(worker.start(-1, info, std.testing.io));
    defer worker.stop();
    defer job_release.store(true, .release);

    worker.submit(1, .{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_plan = testPageReusePlan,
        .gfx_context = @ptrCast(&job_state),
    });
    while (!job_started.load(.acquire)) std.atomic.spinLoopHint();

    var waiter_context = WaitForPageTestContext{
        .worker = &worker,
        .page = 1,
        .target = &target,
        .started = &waiter_started,
        .done = &waiter_done,
    };
    const waiter = try std.Thread.spawn(.{}, testWaitForPage, .{&waiter_context});
    while (!waiter_started.load(.acquire)) std.atomic.spinLoopHint();
    std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(10), .awake) catch {};
    try std.testing.expect(!waiter_done.load(.acquire));

    job_release.store(true, .release);
    worker.waitUntilIdle();
    waiter.join();

    try std.testing.expectEqual(@as(u8, 1), observed_byte.load(.acquire));
    try std.testing.expectEqual(@as(u8, 2), target);
}

test "BlitThread releases an inactive pending page without waiting" {
    const source = [_]u8{1};
    var worker = BlitThread{ .io = std.testing.io };
    test_gfx_complete_calls = 0;
    defer test_gfx_complete_calls = 0;

    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .gfx_on_complete = testGfxComplete,
    });
    worker.waitUntilPageAvailable(0);

    try std.testing.expectEqual(@as(u32, 1), test_gfx_complete_calls);
}

test "BlitThread stop drains a queued job before returning" {
    const source = [_]u8{1};
    var first_started = std.atomic.Value(bool).init(false);
    var first_release = std.atomic.Value(bool).init(false);
    var target: u8 = 0;
    var observed = std.atomic.Value(u8).init(0);
    var first_state = PageReusePlanState{
        .started = &first_started,
        .release = &first_release,
        .observed_byte = &observed,
        .target = &target,
    };
    var queued_state: TestCallbackState = .{};
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{ .io = std.testing.io };
    try std.testing.expect(worker.start(-1, info, std.testing.io));
    defer first_release.store(true, .release);

    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_plan = testPageReusePlan,
        .gfx_context = @ptrCast(&first_state),
    });
    while (!first_started.load(.acquire)) std.atomic.spinLoopHint();

    worker.submit(1, .{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_plan = testPlanSubmit,
        .gfx_context = @ptrCast(&queued_state),
        .gfx_on_error_ctx = testContextError,
        .gfx_on_complete_ctx = testContextComplete,
    });
    first_release.store(true, .release);
    worker.stop();

    try std.testing.expectEqual(@as(u32, 1), queued_state.submits);
    try std.testing.expectEqual(@as(u32, 0), queued_state.errors);
    try std.testing.expectEqual(@as(u32, 1), queued_state.completions);
}

test "BlitThread drainAndStop cleans up an inactive pending job" {
    const source = [_]u8{1};
    var completed: u32 = 0;
    const complete = struct {
        fn call(context: *anyopaque) callconv(.c) void {
            const count: *u32 = @ptrCast(@alignCast(context));
            count.* += 1;
        }
    }.call;
    var worker = BlitThread{ .io = std.testing.io };

    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .gfx_context = @ptrCast(&completed),
        .gfx_on_complete_ctx = complete,
    });
    worker.drainAndStop();

    try std.testing.expectEqual(@as(u32, 1), completed);
}

test "BlitThread completes a successful contextual hardware job with timing" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var mapped = [_]u8{0xaa} ** source.len;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var timing: BlitTiming = .{};
    var worker = BlitThread{
        .fd = -1,
        .var_info = info,
        .mmap_ptr = mapped[0..].ptr,
        .mmap_page_stride = mapped.len,
    };
    test_callback_state = .{};
    defer test_callback_state = .{};

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_src_padd = 0x1000,
        .gfx_submit_from_addr = testSubmitFromAddr,
        .gfx_wait = testWait,
        .gfx_flush = testContextFlush,
        .gfx_flush_bytes = source.len,
        .gfx_context = @ptrCast(&test_callback_state),
        .gfx_on_error_ctx = testContextError,
        .gfx_on_complete_ctx = testContextComplete,
        .timing = &timing,
    }, 0);

    try std.testing.expectEqual(@as(u32, 1), test_callback_state.submits);
    try std.testing.expectEqual(@as(u32, 1), test_callback_state.waits);
    try std.testing.expectEqual(@as(u32, 1), test_callback_state.completions);
    try std.testing.expectEqual(@as(u32, 0), test_callback_state.errors);
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
    try std.testing.expect(timing.worker_start_ns <= timing.gfx_submit_done_ns);
    try std.testing.expect(timing.gfx_submit_done_ns <= timing.fence_done_ns);
    try std.testing.expect(timing.fence_done_ns <= timing.pan_done_ns);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xaa} ** source.len), mapped[0..]);
}

test "BlitThread releases a failed contextual hardware job without panning" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var mapped = [_]u8{0xaa} ** source.len;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .fd = -1,
        .var_info = info,
        .mmap_ptr = mapped[0..].ptr,
        .mmap_page_stride = mapped.len,
    };
    test_callback_state = .{};
    defer test_callback_state = .{};

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_src_padd = 0x1000,
        .gfx_submit_from_addr = testSubmitFromAddrFailure,
        .gfx_wait = testWait,
        .gfx_context = @ptrCast(&test_callback_state),
        .gfx_on_error_ctx = testContextError,
        .gfx_on_complete_ctx = testContextComplete,
    }, 0);

    try std.testing.expectEqual(@as(u32, 1), test_callback_state.submits);
    try std.testing.expectEqual(@as(u32, 0), test_callback_state.waits);
    try std.testing.expectEqual(@as(u32, 1), test_callback_state.errors);
    try std.testing.expectEqual(@as(u32, 1), test_callback_state.completions);
    try std.testing.expectEqual(@as(u32, 0), worker.pan_count);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xaa} ** source.len), mapped[0..]);
}

test "BlitThread fences a successful plan before panning and completing" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var timing: BlitTiming = .{};
    var worker = BlitThread{
        .fd = -1,
        .var_info = info,
    };
    var state = TestCallbackState{
        .pan_yoffset = &worker.var_info.yoffset,
        .pan_yoffset_value = 1,
    };

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_plan = testPlanSubmit,
        .gfx_dst_padd = 0x2000,
        .gfx_context = @ptrCast(&state),
        .gfx_on_fence_ctx = testFenceCallback,
        .gfx_on_fence_context = @ptrCast(&state),
        .gfx_on_complete_ctx = testContextComplete,
        .timing = &timing,
    }, 1);

    try std.testing.expectEqual(@as(u32, 1), state.submits);
    try std.testing.expectEqual(@as(u32, 1), state.fences);
    try std.testing.expectEqual(@as(u32, 1), state.completions);
    try std.testing.expectEqual(@as(u32, 0), state.errors);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 's', 'f', 'p', 'c' }, state.events[0..state.event_count]);
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
    try std.testing.expect(timing.worker_start_ns <= timing.gfx_submit_done_ns);
    try std.testing.expect(timing.gfx_submit_done_ns <= timing.fence_done_ns);
    try std.testing.expect(timing.fence_done_ns <= timing.pan_done_ns);
}

test "BlitThread releases a failed plan without fencing or panning" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .fd = -1,
        .var_info = info,
    };
    var state = TestCallbackState{};

    worker.executeJob(.{
        .ptr = &source,
        .len = source.len,
        .gfx_submit_plan = testPlanSubmitFailure,
        .gfx_dst_padd = 0x2000,
        .gfx_context = @ptrCast(&state),
        .gfx_on_fence_ctx = testFenceCallback,
        .gfx_on_fence_context = @ptrCast(&state),
        .gfx_on_error_ctx = testContextError,
        .gfx_on_complete_ctx = testContextComplete,
    }, 1);

    try std.testing.expectEqual(@as(u32, 1), state.submits);
    try std.testing.expectEqual(@as(u32, 0), state.fences);
    try std.testing.expectEqual(@as(u32, 1), state.errors);
    try std.testing.expectEqual(@as(u32, 1), state.completions);
    try std.testing.expectEqual(@as(u32, 0), worker.pan_count);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 's', 'e', 'c' }, state.events[0..state.event_count]);
}

test "BlitThread completes a replaced pending contextual job once" {
    const first_source = [_]u8{1};
    const second_source = [_]u8{2};
    var first_state: TestCallbackState = .{};
    var second_state: TestCallbackState = .{};
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{ .io = std.testing.io };

    test_callback_state = .{};
    defer test_callback_state = .{};

    worker.submit(0, .{
        .ptr = &first_source,
        .len = first_source.len,
        .gfx_src_padd = 0x1000,
        .gfx_submit_from_addr = testSubmitFromAddr,
        .gfx_wait = testWait,
        .gfx_context = @ptrCast(&first_state),
        .gfx_on_error_ctx = testContextError,
        .gfx_on_complete_ctx = testContextComplete,
    });
    worker.submit(1, .{
        .ptr = &second_source,
        .len = second_source.len,
        .gfx_src_padd = 0x2000,
        .gfx_submit_from_addr = testSubmitFromAddrFailure,
        .gfx_wait = testWait,
        .gfx_context = @ptrCast(&second_state),
        .gfx_on_error_ctx = testContextError,
        .gfx_on_complete_ctx = testContextComplete,
    });

    try std.testing.expectEqual(@as(u32, 1), first_state.completions);
    try std.testing.expectEqual(@as(u32, 0), first_state.errors);
    try std.testing.expect(worker.start(-1, info, std.testing.io));
    worker.waitUntilIdle();
    worker.stop();

    try std.testing.expectEqual(@as(u32, 1), first_state.completions);
    try std.testing.expectEqual(@as(u32, 0), first_state.errors);
    try std.testing.expectEqual(@as(u32, 1), second_state.completions);
    try std.testing.expectEqual(@as(u32, 1), second_state.errors);
}

test "BlitThread completes a replaced pending plan once without fencing" {
    const first_source = [_]u8{1};
    const second_source = [_]u8{2};
    var first_state: TestCallbackState = .{};
    var second_state: TestCallbackState = .{};
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{ .io = std.testing.io };

    worker.submit(0, .{
        .ptr = &first_source,
        .len = first_source.len,
        .gfx_submit_plan = testPlanSubmit,
        .gfx_dst_padd = 0x1000,
        .gfx_context = @ptrCast(&first_state),
        .gfx_on_fence_ctx = testFenceCallback,
        .gfx_on_fence_context = @ptrCast(&first_state),
        .gfx_on_complete_ctx = testContextComplete,
    });
    worker.submit(1, .{
        .ptr = &second_source,
        .len = second_source.len,
        .gfx_submit_plan = testPlanSubmit,
        .gfx_dst_padd = 0x2000,
        .gfx_context = @ptrCast(&second_state),
        .gfx_on_fence_ctx = testFenceCallback,
        .gfx_on_fence_context = @ptrCast(&second_state),
        .gfx_on_complete_ctx = testContextComplete,
    });

    try std.testing.expectEqual(@as(u32, 0), first_state.submits);
    try std.testing.expectEqual(@as(u32, 0), first_state.fences);
    try std.testing.expectEqual(@as(u32, 1), first_state.completions);
    try std.testing.expectEqualSlices(u8, &[_]u8{'c'}, first_state.events[0..first_state.event_count]);

    try std.testing.expect(worker.start(-1, info, std.testing.io));
    worker.waitUntilIdle();
    worker.stop();

    try std.testing.expectEqual(@as(u32, 1), first_state.completions);
    try std.testing.expectEqual(@as(u32, 0), first_state.fences);
    try std.testing.expectEqual(@as(u32, 1), second_state.submits);
    try std.testing.expectEqual(@as(u32, 1), second_state.fences);
    try std.testing.expectEqual(@as(u32, 1), second_state.completions);
}

test "framebuffer size helpers reject zero, overflow, and out of bounds sizes" {
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    var fixed: FbFixScreenInfo = std.mem.zeroes(FbFixScreenInfo);
    fixed.line_length = 16;
    fixed.smem_len = 48;
    info.yres = 1;

    info.yres_virtual = 3;
    try std.testing.expectEqual(@as(?usize, 48), mappedFramebufferBytes(info, fixed));
    try std.testing.expectEqual(@as(?usize, 16), pageStrideBytes(info, fixed));

    info.yres_virtual = 0;
    try std.testing.expectEqual(@as(?usize, null), mappedFramebufferBytes(info, fixed));
    info.yres = 0;
    try std.testing.expectEqual(@as(?usize, null), pageStrideBytes(info, fixed));

    info.yres_virtual = 4;
    info.yres = 4;
    try std.testing.expectEqual(@as(?usize, null), mappedFramebufferBytes(info, fixed));
    try std.testing.expectEqual(@as(?usize, null), pageStrideBytes(info, fixed));
}

/// Coordinates asynchronous framebuffer blits.
pub const BlitThread = struct {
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

    /// Stores queued source jobs.
    jobs: [3]BlitJob = undefined,

    /// Accumulates page-pan nanoseconds.
    pan_ns_total: u64 = 0,
    /// Counts completed page pans.
    pan_count: u32 = 0,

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

    fn panToPageIndex(self: *BlitThread, page: u32) void {
        self.var_info.yoffset = page * self.var_info.yres;
        self.var_info.activate = FB_ACTIVATE_NOW;
        if (comptime builtin.os.tag != .linux) return;
        _ = linux.ioctl(self.fd, FBIOPAN_DISPLAY, @intFromPtr(&self.var_info));
    }

    fn invokeError(job: *BlitJob) void {
        if (job.gfx_on_error) |on_error| on_error();
        if (job.gfx_on_error_ctx) |on_error| {
            if (job.gfx_context) |context| on_error(context);
        }
        if (job.gfx_on_error_job) |on_error| on_error(@ptrCast(job));
    }

    fn invokeFence(job: *BlitJob) void {
        if (job.gfx_on_fence_ctx) |on_fence| {
            if (job.gfx_on_fence_context) |context| on_fence(context);
        }
        if (job.gfx_on_fence_job) |on_fence| on_fence(@ptrCast(job));
    }

    fn invokeComplete(job: *BlitJob) void {
        if (job.gfx_on_complete) |on_complete| on_complete();
        if (job.gfx_on_complete_ctx) |on_complete| {
            if (job.gfx_context) |context| on_complete(context);
        }
        if (job.gfx_on_complete_job) |on_complete| on_complete(@ptrCast(job));
    }

    fn executeJob(self: *BlitThread, initial_job: BlitJob, page: u32) void {
        // Keep callback state in this worker-owned copy for the complete
        // synchronous submit/error/fence/complete sequence. Job callbacks must
        // not retain the pointer beyond their invocation.
        var job = initial_job;
        job.gfx_callback_page = page;
        const t0 = nowNs();

        if (job.gfx_submit_plan) |submit_plan| {
            if (job.gfx_context == null) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            if (job.timing) |timing| timing.worker_start_ns = t0;
            const submit_rc = submit_plan(job.gfx_context.?, job.gfx_dst_padd);
            if (job.timing) |timing| {
                timing.gfx_submit_done_ns = nowNs();
                timing.fence_done_ns = nowNs();
            }
            if (submit_rc != 0) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }
            invokeFence(&job);
            self.panToPageIndex(page);
            self.pan_ns_total += nowNs() - t0;
            self.pan_count += 1;
            if (job.timing) |timing| timing.pan_done_ns = nowNs();
            invokeComplete(&job);
            return;
        }

        if (job.gfx_submit_from_addr) |gfx_submit| {
            if (job.gfx_context == null) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            if (job.timing) |timing| timing.worker_start_ns = t0;
            if (job.gfx_flush) |gfx_flush| gfx_flush(job.gfx_context.?, job.gfx_flush_bytes);

            var fence: u16 = 0;
            const submit_rc = gfx_submit(
                job.gfx_src_padd,
                job.gfx_dst_padd,
                job.gfx_src_w,
                job.gfx_src_h,
                job.gfx_src_stride,
                job.gfx_dst_x,
                job.gfx_dst_y,
                job.gfx_dst_w,
                job.gfx_dst_h,
                &fence,
            );
            if (job.timing) |timing| timing.gfx_submit_done_ns = nowNs();
            if (submit_rc != 0) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            const wait_rc = if (job.gfx_wait) |gfx_wait| gfx_wait(fence) else -1;
            if (job.timing) |timing| timing.fence_done_ns = nowNs();
            if (wait_rc != 0) {
                invokeError(&job);
                invokeComplete(&job);
                return;
            }

            self.panToPageIndex(page);
            self.pan_ns_total += nowNs() - t0;
            self.pan_count += 1;
            if (job.timing) |timing| timing.pan_done_ns = nowNs();
            invokeComplete(&job);
            return;
        }

        if (job.gfx_submit_to_addr) |gfx_submit| {
            const rc = gfx_submit(
                job.gfx_dst_padd,
                job.gfx_src_w,
                job.gfx_src_h,
                job.gfx_src_stride,
                job.gfx_dst_x,
                job.gfx_dst_y,
                job.gfx_dst_w,
                job.gfx_dst_h,
            );
            if (rc == 0) {
                self.panToPageIndex(page);
                self.pan_ns_total += nowNs() - t0;
                self.pan_count += 1;
                invokeComplete(&job);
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

            var row: usize = 0;
            while (row < job.copy_row_count) : (row += 1) {
                const source_offset = row * job.copy_row_bytes;
                const destination_offset = std.math.add(usize, page_offset, row * job.copy_dst_stride) catch {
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
                @memcpy(
                    mmap_base[destination_offset..destination_end],
                    job.ptr[source_offset..][0..job.copy_row_bytes],
                );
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
        asm volatile ("dsb sy" ::: .{ .memory = true });
        self.panToPageIndex(page);
        self.pan_ns_total += nowNs() - t0;
        self.pan_count += 1;
        invokeComplete(&job);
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
                const context_address = if (job.gfx_context) |context| @intFromPtr(context) else 0;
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
        self.pan_ns_total = 0;
        self.pan_count = 0;
        self.running.store(true, .release);

        self.thread = std.Thread.spawn(.{}, loop, .{self}) catch {
            self.running.store(false, .release);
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

    /// Discards a queued page and releases its source resources.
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
    }

    /// Waits until no page is queued or being processed.
    pub fn waitUntilIdle(self: *BlitThread) void {
        self.mutex.lockUncancelable(self.io);
        while (self.pending_page.load(.acquire) >= 0 or self.in_flight_page.load(.acquire) >= 0) {
            self.cond.waitUncancelable(self.io, &self.mutex);
        }
        self.mutex.unlock(self.io);
    }

    /// Waits until a page is neither queued nor being processed by the worker.
    /// An inactive worker cannot make a queued page in-flight, so release that
    /// exact pending job rather than waiting forever for a signal.
    pub fn waitUntilPageAvailable(self: *BlitThread, page: u32) void {
        if (page >= self.jobs.len) return;
        const page_i: i32 = @intCast(page);
        if (!self.running.load(.acquire) and
            self.pending_page.load(.acquire) < 0 and
            self.in_flight_page.load(.acquire) < 0) return;

        self.mutex.lockUncancelable(self.io);
        while (true) {
            const pending_page = self.pending_page.load(.acquire);
            const in_flight_page = self.in_flight_page.load(.acquire);
            if (pending_page != page_i and in_flight_page != page_i) break;

            if (!self.running.load(.acquire) and pending_page == page_i and in_flight_page != page_i) {
                const pending_job = self.jobs[@intCast(page)];
                _ = self.pending_page.swap(-1, .acq_rel);
                self.mutex.unlock(self.io);

                var discarded_job = pending_job;
                invokeComplete(&discarded_job);
                self.cond.broadcast(self.io);
                return;
            }
            self.cond.waitUncancelable(self.io, &self.mutex);
        }
        self.mutex.unlock(self.io);
    }

    /// Stops worker and waits for completion.
    pub fn stop(self: *BlitThread) void {
        if (self.thread == null and self.pending_page.load(.acquire) < 0) return;
        if (self.thread != null) self.waitUntilIdle();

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

        if (pending_page >= 0) {
            var stopped_job = pending_job;
            invokeComplete(&stopped_job);
        }
    }

    /// Drains active work before stopping, while preserving cleanup for an
    /// inactive worker that cannot execute a queued job.
    pub fn drainAndStop(self: *BlitThread) void {
        if (self.thread != null) self.waitUntilIdle();
        self.stop();
    }

    /// Clears accumulated pan timing counters.
    pub fn resetStats(self: *BlitThread) void {
        self.pan_ns_total = 0;
        self.pan_count = 0;
    }
};

const WaitForPageTestContext = struct {
    worker: *BlitThread,
    page: u32,
    target: *u8,
    started: *std.atomic.Value(bool),
    done: *std.atomic.Value(bool),
};

fn testWaitForPage(context: *WaitForPageTestContext) void {
    context.started.store(true, .release);
    context.worker.waitUntilPageAvailable(context.page);
    context.target.* = 2;
    context.done.store(true, .release);
}

const WaitUntilIdleTestContext = struct {
    worker: *BlitThread,
    started: *std.atomic.Value(bool),
    done: *std.atomic.Value(bool),
};

fn testWaitUntilIdleThread(context: *WaitUntilIdleTestContext) void {
    context.started.store(true, .release);
    context.worker.waitUntilIdle();
    context.done.store(true, .release);
}

test "discardPending wakes an idle waiter after releasing a contextual job" {
    const source = [_]u8{1};
    var state: TestCallbackState = .{};
    var worker = BlitThread{ .io = std.testing.io };
    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .gfx_src_padd = 0x1000,
        .gfx_submit_from_addr = testSubmitFromAddr,
        .gfx_wait = testWait,
        .gfx_context = @ptrCast(&state),
        .gfx_on_error_ctx = testContextError,
        .gfx_on_complete_ctx = testContextComplete,
    });

    var started = std.atomic.Value(bool).init(false);
    var done = std.atomic.Value(bool).init(false);
    var waiter_context = WaitUntilIdleTestContext{
        .worker = &worker,
        .started = &started,
        .done = &done,
    };
    const waiter = try std.Thread.spawn(.{}, testWaitUntilIdleThread, .{&waiter_context});

    while (!started.load(.acquire)) std.Thread.yield() catch {};
    std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(10), .awake) catch {};
    worker.discardPending();

    var attempts: usize = 0;
    while (!done.load(.acquire) and attempts < 100) : (attempts += 1) {
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
    }
    const woke_before_cleanup = done.load(.acquire);
    if (!woke_before_cleanup) worker.cond.signal(std.testing.io);
    waiter.join();

    try std.testing.expect(woke_before_cleanup);
    try std.testing.expectEqual(@as(u32, 1), state.completions);
    try std.testing.expectEqual(@as(u32, 0), state.errors);
}
