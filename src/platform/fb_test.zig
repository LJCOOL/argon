//! Exercises fb behavior and regression cases.

const subject = @import("fb.zig");
const executeJob = subject.TestAccess.executeJob;
const queueFlip = subject.TestAccess.queueFlip;
const BlitJob = subject.BlitJob;
const BlitThread = subject.BlitThread;
const BlitTiming = subject.BlitTiming;
const FbFixScreenInfo = subject.FbFixScreenInfo;
const FbVarScreenInfo = subject.FbVarScreenInfo;
const mappedFramebufferBytes = subject.mappedFramebufferBytes;
const pageStrideBytes = subject.pageStrideBytes;
const std = @import("std");
const validateSurfaceLayout = subject.validateSurfaceLayout;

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

test "BlitJob defaults to the software copy path" {
    const source = [_]u8{0};
    const job = BlitJob{ .ptr = &source, .len = source.len };

    try std.testing.expect(job.hw_submit_to_addr == null);
    try std.testing.expectEqual(@as(u64, 0), job.hw_dst_padd);
    try std.testing.expect(job.hw_on_error == null);
    try std.testing.expect(job.hw_on_complete == null);
}

test "BlitThread copies explicit software rows without copying destination padding" {
    const source = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    var mapped = [_]u8{0xee} ** 24;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 2;
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
        .mmap_ptr = &mapped,
        .mmap_size = mapped.len,
        .mmap_page_stride = 12,
    };

    executeJob(&worker, .{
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

test "BlitThread turns an upright page by a half turn in the same row copy" {
    // Two rows of two pixels: A B / C D.
    const source = [_]u8{ 0xa, 0, 0, 0, 0xb, 0, 0, 0, 0xc, 0, 0, 0, 0xd, 0, 0, 0 };
    var mapped = [_]u8{0xee} ** 40;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 2;
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
        .mmap_ptr = &mapped,
        .mmap_size = mapped.len,
        .mmap_page_stride = 20,
    };

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .copy_row_bytes = 8,
        .copy_row_count = 2,
        .copy_dst_stride = 10,
        .copy_rotate_180 = true,
    }, 1);

    // Panel rows: D C / B A, padding untouched.
    try std.testing.expectEqualSlices(u8, &.{ 0xd, 0, 0, 0, 0xc, 0, 0, 0 }, mapped[20..28]);
    try std.testing.expectEqualSlices(u8, &.{ 0xb, 0, 0, 0, 0xa, 0, 0, 0 }, mapped[30..38]);
    try std.testing.expectEqualSlices(u8, &.{ 0xee, 0xee }, mapped[28..30]);
    try std.testing.expectEqualSlices(u8, &.{ 0xee, 0xee }, mapped[38..40]);
}

var test_page_copy_offset: usize = 0;

fn testPageCopy(source: []const u8, page: []u8, page_offset: usize) bool {
    test_page_copy_offset = page_offset;
    // Stands in for a display turn: writes the source reversed bytewise into the page.
    for (source, 0..) |byte, i| page[page.len - 1 - i] = byte;
    return true;
}

fn refusePageCopy(source: []const u8, page: []u8, page_offset: usize) bool {
    _ = .{ source, page, page_offset };
    return false;
}

test "BlitThread hands the whole page to a page copy instead of copying rows" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var mapped = [_]u8{0xee} ** 16;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 2;
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
        .mmap_ptr = &mapped,
        .mmap_size = mapped.len,
        .mmap_page_stride = 8,
    };

    executeJob(&worker, .{ .ptr = &source, .len = source.len, .copy_page = testPageCopy }, 1);
    try std.testing.expectEqual(@as(usize, 8), test_page_copy_offset);
    try std.testing.expectEqualSlices(u8, &.{ 0xee, 0xee, 0xee, 0xee, 4, 3, 2, 1 }, mapped[8..16]);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xee} ** 8), mapped[0..8]);

    // A refused copy drops the frame without touching the page.
    @memset(&mapped, 0xee);
    executeJob(&worker, .{ .ptr = &source, .len = source.len, .copy_page = refusePageCopy }, 0);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xee} ** 16), &mapped);
}

test "row reversal covers the four-pixel steps and the tail" {
    const source = [_]u32{ 1, 2, 3, 4, 5, 6, 7 };
    var destination = [_]u32{0} ** 7;
    subject.copyRowReversed(std.mem.sliceAsBytes(&destination), std.mem.sliceAsBytes(&source));
    try std.testing.expectEqualSlices(u32, &.{ 7, 6, 5, 4, 3, 2, 1 }, &destination);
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
    test_gfx_job_page = job.hw_callback_page;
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
    return @ptrCast(@alignCast(job.hw_context.?));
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
    state.error_capture.store(job.hw_callback_capture_screenshot, .release);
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
        .io = std.testing.io,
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

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_to_addr = testGfxSubmit,
        .hw_on_complete = testGfxComplete,
    }, 0);
    try std.testing.expect(worker.flipOnce());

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
        .io = std.testing.io,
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

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_to_addr = testGfxSubmitFailure,
        .hw_on_error = testGfxError,
        .hw_on_complete = testGfxComplete,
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

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_to_addr = testGfxSubmitFailure,
        .hw_context = @ptrCast(&state),
        .hw_on_error_ctx = testFallbackWhileLeaseHeld,
        .hw_on_complete_ctx = testReleaseLeaseAfterFallback,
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

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_to_addr = testGfxSubmitFailure,
        .hw_on_error_job = testGfxJobError,
        .hw_callback_page = 1,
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
        .hw_submit_plan = testJobCallbackPlan,
        .hw_context = @ptrCast(&first_state),
        .hw_on_error_job = testJobCallbackError,
        .hw_on_complete_job = testJobCallbackComplete,
        .hw_callback_capture_screenshot = true,
    });

    while (!first_started.load(.acquire)) std.atomic.spinLoopHint();

    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testJobCallbackPlan,
        .hw_context = @ptrCast(&second_state),
        .hw_on_error_job = testJobCallbackError,
        .hw_on_fence_job = testJobCallbackFence,
        .hw_on_complete_job = testJobCallbackComplete,
    });
    first_release.store(true, .release);
    _ = worker.waitUntilIdle();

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
        .hw_submit_plan = testPageReusePlan,
        .hw_context = @ptrCast(&job_state),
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
    _ = worker.waitUntilIdle();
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
        .hw_on_complete = testGfxComplete,
    });
    _ = worker.waitUntilPageAvailable(0);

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
        .hw_submit_plan = testPageReusePlan,
        .hw_context = @ptrCast(&first_state),
    });
    while (!first_started.load(.acquire)) std.atomic.spinLoopHint();

    worker.submit(1, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_context = @ptrCast(&queued_state),
        .hw_on_error_ctx = testContextError,
        .hw_on_complete_ctx = testContextComplete,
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
        .hw_context = @ptrCast(&completed),
        .hw_on_complete_ctx = complete,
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
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
        .mmap_ptr = mapped[0..].ptr,
        .mmap_page_stride = mapped.len,
    };
    test_callback_state = .{};
    defer test_callback_state = .{};

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_src_padd = 0x1000,
        .hw_submit_from_addr = testSubmitFromAddr,
        .hw_wait = testWait,
        .hw_flush = testContextFlush,
        .hw_flush_bytes = source.len,
        .hw_context = @ptrCast(&test_callback_state),
        .hw_on_error_ctx = testContextError,
        .hw_on_complete_ctx = testContextComplete,
        .timing = &timing,
    }, 0);
    try std.testing.expect(worker.flipOnce());

    try std.testing.expectEqual(@as(u32, 1), test_callback_state.submits);
    try std.testing.expectEqual(@as(u32, 1), test_callback_state.waits);
    try std.testing.expectEqual(@as(u32, 1), test_callback_state.completions);
    try std.testing.expectEqual(@as(u32, 0), test_callback_state.errors);
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
    try std.testing.expect(timing.worker_start_ns <= timing.hw_submit_done_ns);
    try std.testing.expect(timing.hw_submit_done_ns <= timing.fence_done_ns);
    try std.testing.expect(timing.fence_done_ns <= timing.pan_done_ns);
    try std.testing.expectEqualSlices(u8, &([_]u8{0xaa} ** source.len), mapped[0..]);
}

test "BlitThread releases a failed contextual hardware job without panning" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var mapped = [_]u8{0xaa} ** source.len;
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
        .mmap_ptr = mapped[0..].ptr,
        .mmap_page_stride = mapped.len,
    };
    test_callback_state = .{};
    defer test_callback_state = .{};

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_src_padd = 0x1000,
        .hw_submit_from_addr = testSubmitFromAddrFailure,
        .hw_wait = testWait,
        .hw_context = @ptrCast(&test_callback_state),
        .hw_on_error_ctx = testContextError,
        .hw_on_complete_ctx = testContextComplete,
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
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
    };
    var state = TestCallbackState{
        .pan_yoffset = &worker.var_info.yoffset,
        .pan_yoffset_value = 1,
    };

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_dst_padd = 0x2000,
        .hw_context = @ptrCast(&state),
        .hw_on_fence_ctx = testFenceCallback,
        .hw_on_fence_context = @ptrCast(&state),
        .hw_on_complete_ctx = testContextComplete,
        .timing = &timing,
    }, 1);
    try std.testing.expect(worker.flipOnce());

    try std.testing.expectEqual(@as(u32, 1), state.submits);
    try std.testing.expectEqual(@as(u32, 1), state.fences);
    try std.testing.expectEqual(@as(u32, 1), state.completions);
    try std.testing.expectEqual(@as(u32, 0), state.errors);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 's', 'f', 'p', 'c' }, state.events[0..state.event_count]);
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
    try std.testing.expect(timing.worker_start_ns <= timing.hw_submit_done_ns);
    try std.testing.expect(timing.hw_submit_done_ns <= timing.fence_done_ns);
    try std.testing.expect(timing.fence_done_ns <= timing.pan_done_ns);
}

test "BlitThread releases a plan job before panning when requested" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
    };
    var state = TestCallbackState{
        .pan_yoffset = &worker.var_info.yoffset,
        .pan_yoffset_value = 1,
    };

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_release_before_pan = true,
        .hw_dst_padd = 0x2000,
        .hw_context = @ptrCast(&state),
        .hw_on_fence_ctx = testFenceCallback,
        .hw_on_fence_context = @ptrCast(&state),
        .hw_on_complete_ctx = testContextComplete,
    }, 1);
    try std.testing.expect(worker.flipOnce());

    try std.testing.expectEqual(@as(u32, 1), state.completions);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 's', 'f', 'c' }, state.events[0..state.event_count]);
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
}

test "BlitThread does not pan a plan that presented itself" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
    };
    var state = TestCallbackState{};

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_presents = true,
        .hw_dst_padd = 0x2000,
        .hw_context = @ptrCast(&state),
        .hw_on_complete_ctx = testContextComplete,
    }, 1);
    try std.testing.expect(worker.flipOnce());

    try std.testing.expectEqual(@as(u32, 1), state.completions);
    // The frame still counts as shown in the pan statistics; only the pan itself is skipped.
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
    try std.testing.expectEqual(@as(u32, 0), worker.var_info.yoffset);
    try std.testing.expectEqual(@as(i32, 1), worker.displayed_page.load(.acquire));
}

test "BlitThread releases a failed plan without fencing or panning" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
    };
    var state = TestCallbackState{};

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmitFailure,
        .hw_release_before_pan = true,
        .hw_dst_padd = 0x2000,
        .hw_context = @ptrCast(&state),
        .hw_on_fence_ctx = testFenceCallback,
        .hw_on_fence_context = @ptrCast(&state),
        .hw_on_error_ctx = testContextError,
        .hw_on_complete_ctx = testContextComplete,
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
        .hw_src_padd = 0x1000,
        .hw_submit_from_addr = testSubmitFromAddr,
        .hw_wait = testWait,
        .hw_context = @ptrCast(&first_state),
        .hw_on_error_ctx = testContextError,
        .hw_on_complete_ctx = testContextComplete,
    });
    worker.submit(1, .{
        .ptr = &second_source,
        .len = second_source.len,
        .hw_src_padd = 0x2000,
        .hw_submit_from_addr = testSubmitFromAddrFailure,
        .hw_wait = testWait,
        .hw_context = @ptrCast(&second_state),
        .hw_on_error_ctx = testContextError,
        .hw_on_complete_ctx = testContextComplete,
    });

    try std.testing.expectEqual(@as(u32, 1), first_state.completions);
    try std.testing.expectEqual(@as(u32, 0), first_state.errors);
    try std.testing.expect(worker.start(-1, info, std.testing.io));
    _ = worker.waitUntilIdle();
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
        .hw_submit_plan = testPlanSubmit,
        .hw_dst_padd = 0x1000,
        .hw_context = @ptrCast(&first_state),
        .hw_on_fence_ctx = testFenceCallback,
        .hw_on_fence_context = @ptrCast(&first_state),
        .hw_on_complete_ctx = testContextComplete,
    });
    worker.submit(1, .{
        .ptr = &second_source,
        .len = second_source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_dst_padd = 0x2000,
        .hw_context = @ptrCast(&second_state),
        .hw_on_fence_ctx = testFenceCallback,
        .hw_on_fence_context = @ptrCast(&second_state),
        .hw_on_complete_ctx = testContextComplete,
    });

    try std.testing.expectEqual(@as(u32, 0), first_state.submits);
    try std.testing.expectEqual(@as(u32, 0), first_state.fences);
    try std.testing.expectEqual(@as(u32, 1), first_state.completions);
    try std.testing.expectEqualSlices(u8, &[_]u8{'c'}, first_state.events[0..first_state.event_count]);

    try std.testing.expect(worker.start(-1, info, std.testing.io));
    _ = worker.waitUntilIdle();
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

const WaitForPageTestContext = struct {
    worker: *BlitThread,
    page: u32,
    target: *u8,
    started: *std.atomic.Value(bool),
    done: *std.atomic.Value(bool),
};

fn testWaitForPage(context: *WaitForPageTestContext) void {
    context.started.store(true, .release);
    _ = context.worker.waitUntilPageAvailable(context.page);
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
    _ = context.worker.waitUntilIdle();
    context.done.store(true, .release);
}

test "discardPending wakes an idle waiter after releasing a contextual job" {
    const source = [_]u8{1};
    var state: TestCallbackState = .{};
    var worker = BlitThread{ .io = std.testing.io };
    worker.submit(0, .{
        .ptr = &source,
        .len = source.len,
        .hw_src_padd = 0x1000,
        .hw_submit_from_addr = testSubmitFromAddr,
        .hw_wait = testWait,
        .hw_context = @ptrCast(&state),
        .hw_on_error_ctx = testContextError,
        .hw_on_complete_ctx = testContextComplete,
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

test "BlitThread can release plan resources after fences before panning" {
    const source = [_]u8{ 1, 2, 3, 4 };
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 1;
    var timing: BlitTiming = .{};
    var worker = BlitThread{
        .io = std.testing.io,
        .fd = -1,
        .var_info = info,
    };
    var state = TestCallbackState{
        .pan_yoffset = &worker.var_info.yoffset,
        .pan_yoffset_value = 1,
    };

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_release_before_pan = true,
        .hw_dst_padd = 0x2000,
        .hw_context = @ptrCast(&state),
        .hw_on_fence_ctx = testFenceCallback,
        .hw_on_fence_context = @ptrCast(&state),
        .hw_on_complete_ctx = testContextComplete,
        .timing = &timing,
    }, 1);
    try std.testing.expect(worker.flipOnce());

    try std.testing.expectEqual(@as(u32, 1), state.submits);
    try std.testing.expectEqual(@as(u32, 1), state.fences);
    try std.testing.expectEqual(@as(u32, 1), state.completions);
    try std.testing.expectEqual(@as(u32, 0), state.errors);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 's', 'f', 'c' }, state.events[0..state.event_count]);
    try std.testing.expectEqual(@as(u32, 1), worker.pan_count);
    try std.testing.expect(timing.worker_start_ns <= timing.hw_submit_done_ns);
    try std.testing.expect(timing.hw_submit_done_ns <= timing.fence_done_ns);
    try std.testing.expect(timing.fence_done_ns <= timing.pan_done_ns);
}

test "takeStats returns the window and zeroes the counters" {
    var worker = BlitThread{ .io = std.testing.io };
    worker.pan_ns_total = 500;
    worker.pan_count = 3;
    const stats = worker.takeStats();
    try std.testing.expectEqual(@as(u64, 500), stats.ns_total);
    try std.testing.expectEqual(@as(u32, 3), stats.count);
    const again = worker.takeStats();
    try std.testing.expectEqual(@as(u64, 0), again.ns_total);
    try std.testing.expectEqual(@as(u32, 0), again.count);
}

test "blit waits time out when the worker never finishes" {
    var worker = BlitThread{ .io = std.testing.io, .wait_timeout_ns = 5_000_000 };
    worker.running.store(true, .release);
    worker.in_flight_page.store(0, .release);
    try std.testing.expect(!worker.waitUntilIdle());
    try std.testing.expect(!worker.waitUntilPageAvailable(0));
    try std.testing.expect(worker.waitUntilPageAvailable(1));
}

fn flipTestWorker(info: FbVarScreenInfo) BlitThread {
    return BlitThread{ .io = std.testing.io, .fd = -1, .var_info = info };
}

fn flipTestInfo() FbVarScreenInfo {
    var info: FbVarScreenInfo = std.mem.zeroes(FbVarScreenInfo);
    info.yres = 4;
    return info;
}

test "plan job queues its page for flip instead of panning" {
    const source = [_]u8{1};
    var worker = flipTestWorker(flipTestInfo());
    var state: TestCallbackState = .{};

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_context = @ptrCast(&state),
    }, 1);

    try std.testing.expectEqual(@as(i32, 1), worker.flip_page.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), worker.var_info.yoffset);
    try std.testing.expect(worker.flipOnce());
    try std.testing.expectEqual(@as(u32, 4), worker.var_info.yoffset);
    try std.testing.expectEqual(@as(i32, 1), worker.displayed_page.load(.acquire));
    try std.testing.expectEqual(@as(i32, -1), worker.flip_page.load(.acquire));
}

test "a newer drawn page replaces an unflipped older page" {
    const source = [_]u8{1};
    var worker = flipTestWorker(flipTestInfo());
    var first: TestCallbackState = .{};
    var second: TestCallbackState = .{};

    inline for (.{ .{ &first, 1 }, .{ &second, 2 } }) |entry| {
        executeJob(&worker, .{
            .ptr = &source,
            .len = source.len,
            .hw_submit_plan = testPlanSubmit,
            .hw_context = @ptrCast(entry[0]),
            .hw_on_complete_ctx = testContextComplete,
        }, entry[1]);
    }

    try std.testing.expectEqual(@as(u32, 1), first.completions);
    try std.testing.expectEqual(@as(u32, 0), second.completions);
    try std.testing.expect(worker.flipOnce());
    try std.testing.expectEqual(@as(u32, 8), worker.var_info.yoffset);
    try std.testing.expectEqual(@as(u32, 1), second.completions);
    try std.testing.expect(!worker.flipOnce());
}

test "deferred completion runs after the pan" {
    const source = [_]u8{1};
    var worker = flipTestWorker(flipTestInfo());
    var state: TestCallbackState = .{};

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_context = @ptrCast(&state),
        .hw_on_complete_ctx = testContextComplete,
    }, 1);
    try std.testing.expectEqual(@as(u32, 0), state.completions);
    try std.testing.expect(worker.flipOnce());
    try std.testing.expectEqual(@as(u32, 1), state.completions);
}

test "waitUntilPageAvailable blocks on the awaiting-flip and displayed pages" {
    var worker = flipTestWorker(flipTestInfo());
    worker.wait_timeout_ns = 5_000_000;
    worker.running.store(true, .release);

    worker.flip_page.store(2, .release);
    try std.testing.expect(!worker.waitUntilPageAvailable(2));
    try std.testing.expect(worker.waitUntilPageAvailable(1));

    worker.displayed_page.store(0, .release);
    try std.testing.expect(!worker.waitUntilPageAvailable(0));
    try std.testing.expect(worker.waitUntilPageAvailable(1));
}

test "an idle pipeline does not stall on the displayed page after failed submits" {
    var worker = flipTestWorker(flipTestInfo());
    worker.wait_timeout_ns = 2_000_000_000;
    worker.running.store(true, .release);
    worker.displayed_page.store(0, .release);

    const started = std.Io.Clock.awake.now(std.testing.io);
    try std.testing.expect(worker.waitUntilPageAvailable(0));
    const elapsed = started.durationTo(std.Io.Clock.awake.now(std.testing.io));
    try std.testing.expect(elapsed.toMilliseconds() < 500);
}

const OwnershipState = struct {
    worker: *BlitThread,
    live_at_complete: bool = false,

    fn plan(context: *anyopaque, dst_padd: u64) callconv(.c) i32 {
        _ = context;
        _ = dst_padd;
        return 0;
    }

    fn complete(context: *anyopaque) callconv(.c) void {
        const self: *OwnershipState = @ptrCast(@alignCast(context));
        self.live_at_complete = self.worker.ownsContext(@intFromPtr(self));
    }
};

test "deferred completion still sees its job as the live context" {
    const source = [_]u8{1};
    var worker = BlitThread{ .io = std.testing.io };
    var state = OwnershipState{ .worker = &worker };
    try std.testing.expect(worker.start(-1, flipTestInfo(), std.testing.io));
    defer worker.stop();

    worker.submit(1, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = OwnershipState.plan,
        .hw_context = @ptrCast(&state),
        .hw_on_complete_ctx = OwnershipState.complete,
    });
    try std.testing.expect(worker.waitUntilIdle());
    try std.testing.expect(state.live_at_complete);
}

test "stop flips or completes an awaiting page" {
    const source = [_]u8{1};
    var worker = BlitThread{ .io = std.testing.io };
    var state: TestCallbackState = .{};
    try std.testing.expect(worker.start(-1, flipTestInfo(), std.testing.io));

    queueFlip(&worker, 1, .{
        .ptr = &source,
        .len = source.len,
        .hw_context = @ptrCast(&state),
        .hw_on_complete_ctx = testContextComplete,
    });
    worker.stop();

    try std.testing.expectEqual(@as(i32, -1), worker.flip_page.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), state.completions);
    try std.testing.expectEqual(@as(i32, 1), worker.displayed_page.load(.acquire));
}

test "waitUntilIdle waits for the awaiting flip" {
    var worker = flipTestWorker(flipTestInfo());
    worker.wait_timeout_ns = 5_000_000;
    worker.flip_page.store(1, .release);
    try std.testing.expect(!worker.waitUntilIdle());
    worker.flip_page.store(-1, .release);
    try std.testing.expect(worker.waitUntilIdle());
}

test "drawn page is handed to the flip thread without waiting for its pan" {
    const source = [_]u8{1};
    var worker = flipTestWorker(flipTestInfo());
    var state: TestCallbackState = .{};

    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_context = @ptrCast(&state),
        .hw_on_complete_ctx = testContextComplete,
    }, 2);

    try std.testing.expectEqual(@as(i32, 2), worker.flip_page.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), state.completions);
    try std.testing.expect(worker.flipOnce());
    try std.testing.expectEqual(@as(i32, 2), worker.displayed_page.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), state.completions);
}

test "flipOnce refuses a second page while one is flipping" {
    const source = [_]u8{1};
    var worker = flipTestWorker(flipTestInfo());
    queueFlip(&worker, 1, .{ .ptr = &source, .len = source.len });
    worker.wait_timeout_ns = 5_000_000;
    worker.flipping_page.store(0, .release);
    try std.testing.expect(!worker.flipOnce());
    try std.testing.expectEqual(@as(i32, 1), worker.flip_page.load(.acquire));
    try std.testing.expect(!worker.waitUntilPageAvailable(0));
}

const PageChoiceBuild = struct {
    state: *TestCallbackState,
    chosen: ?u2 = null,
};

fn buildPageChoiceJob(context: *anyopaque, page: u2) ?BlitJob {
    const build: *PageChoiceBuild = @ptrCast(@alignCast(context));
    build.chosen = page;
    return .{
        .ptr = &[_]u8{1},
        .len = 1,
        .hw_submit_plan = testPlanSubmit,
        .hw_context = @ptrCast(build.state),
        .hw_on_complete_ctx = testContextComplete,
    };
}

fn queuePageChoiceJob(worker: *BlitThread, page: u32, state: *TestCallbackState) void {
    worker.jobs[page] = .{
        .ptr = &[_]u8{1},
        .len = 1,
        .hw_submit_plan = testPlanSubmit,
        .hw_context = @ptrCast(state),
        .hw_on_complete_ctx = testContextComplete,
    };
    worker.pending_page.store(@intCast(page), .release);
}

test "submit with a queued job replaces it on the same page" {
    var worker = flipTestWorker(flipTestInfo());
    var queued_state: TestCallbackState = .{};
    var new_state: TestCallbackState = .{};
    var build = PageChoiceBuild{ .state = &new_state };

    worker.displayed_page.store(0, .release);
    queuePageChoiceJob(&worker, 1, &queued_state);

    const result = worker.submitChoosingPage(0, &build, buildPageChoiceJob) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u2, 1), result.page);
    try std.testing.expectEqual(@as(?u2, 1), build.chosen);
    try std.testing.expectEqual(@as(i32, 1), worker.pending_page.load(.acquire));
    try std.testing.expect(result.replaced != null);
    try std.testing.expectEqual(@as(u32, 0), queued_state.completions);

    worker.finishSubmit(result.replaced);
    try std.testing.expectEqual(@as(u32, 1), queued_state.completions);
    try std.testing.expectEqual(@as(u32, 0), new_state.completions);
}

test "submit skips the displayed page and the page awaiting its pan" {
    var worker = flipTestWorker(flipTestInfo());
    var new_state: TestCallbackState = .{};
    var build = PageChoiceBuild{ .state = &new_state };

    worker.displayed_page.store(0, .release);
    worker.flip_page.store(1, .release);

    const result = worker.submitChoosingPage(0, &build, buildPageChoiceJob) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u2, 2), result.page);
    try std.testing.expectEqual(@as(i32, 2), worker.pending_page.load(.acquire));
    worker.finishSubmit(result.replaced);
}

test "submit skips the page being drawn and the page being panned" {
    var worker = flipTestWorker(flipTestInfo());
    var new_state: TestCallbackState = .{};
    var build = PageChoiceBuild{ .state = &new_state };

    worker.displayed_page.store(2, .release);
    worker.in_flight_page.store(0, .release);
    worker.flipping_page.store(1, .release);

    try std.testing.expect(worker.submitChoosingPage(2, &build, buildPageChoiceJob) == null);
    try std.testing.expectEqual(@as(?u2, null), build.chosen);
    try std.testing.expectEqual(@as(i32, -1), worker.pending_page.load(.acquire));

    worker.flipping_page.store(-1, .release);
    const result = worker.submitChoosingPage(2, &build, buildPageChoiceJob) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u2, 1), result.page);
    worker.finishSubmit(result.replaced);
}

test "submit treats the caller's displayed page as busy before the worker has panned" {
    var worker = flipTestWorker(flipTestInfo());
    var new_state: TestCallbackState = .{};
    var build = PageChoiceBuild{ .state = &new_state };

    worker.in_flight_page.store(1, .release);

    const result = worker.submitChoosingPage(0, &build, buildPageChoiceJob) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u2, 2), result.page);
    worker.finishSubmit(result.replaced);
}

test "builder rejection queues nothing" {
    var worker = flipTestWorker(flipTestInfo());
    var new_state: TestCallbackState = .{};
    var build = PageChoiceBuild{ .state = &new_state };

    const reject = struct {
        fn rejectJob(context: *anyopaque, page: u2) ?BlitJob {
            _ = context;
            _ = page;
            return null;
        }
    }.rejectJob;
    try std.testing.expect(worker.submitChoosingPage(1, &build, reject) == null);
    try std.testing.expectEqual(@as(i32, -1), worker.pending_page.load(.acquire));
}

test "free page choice reuses the queued page, else the first idle page" {
    try std.testing.expectEqual(@as(?u2, 1), BlitThread.chooseFreePage(1, 0b111));
    try std.testing.expectEqual(@as(?u2, 0), BlitThread.chooseFreePage(null, 0b000));
    try std.testing.expectEqual(@as(?u2, 2), BlitThread.chooseFreePage(null, 0b011));
    try std.testing.expectEqual(@as(?u2, 1), BlitThread.chooseFreePage(null, 0b101));
    try std.testing.expectEqual(@as(?u2, null), BlitThread.chooseFreePage(null, 0b111));
}

test "submit page wait times out while every page is busy and returns once one frees" {
    var worker = flipTestWorker(flipTestInfo());
    worker.wait_timeout_ns = 5_000_000;
    worker.displayed_page.store(0, .release);
    worker.in_flight_page.store(1, .release);
    worker.flip_page.store(2, .release);

    try std.testing.expect(!worker.waitUntilSubmitPageAvailable(0));
    worker.flip_page.store(-1, .release);
    try std.testing.expect(worker.waitUntilSubmitPageAvailable(0));
}

const HookPans = struct {
    count: u32 = 0,
    last_yoffset: u32 = 0,
    fn pan(context: *anyopaque, info: *const subject.FbVarScreenInfo) bool {
        const self: *HookPans = @ptrCast(@alignCast(context));
        self.count += 1;
        self.last_yoffset = info.yoffset;
        return true;
    }
};

test "flip goes through the pan hook when one is set" {
    const source = [_]u8{1};
    var worker = flipTestWorker(flipTestInfo());
    var hook: HookPans = .{};
    worker.pan_hook = .{ .context = &hook, .panFn = HookPans.pan };
    var state: TestCallbackState = .{};
    executeJob(&worker, .{
        .ptr = &source,
        .len = source.len,
        .hw_submit_plan = testPlanSubmit,
        .hw_context = @ptrCast(&state),
    }, 1);
    try std.testing.expect(worker.flipOnce());
    try std.testing.expectEqual(@as(u32, 1), hook.count);
    try std.testing.expectEqual(@as(u32, 4), hook.last_yoffset);
}
