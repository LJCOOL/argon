//! Owns framebuffer ABI and blit synchronization.

const std = @import("std");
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

/// Disables a failed optional hardware presenter.
pub const GfxErrorFn = *const fn () callconv(.c) void;

/// Releases resources owned by a completed or discarded hardware job.
pub const GfxCompleteFn = *const fn () callconv(.c) void;

/// Describes one software or hardware frame submission.
pub const BlitJob = struct {
    /// Points to caller-owned source bytes.
    ptr: [*]const u8,
    /// Gives bytes to copy.
    len: usize,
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

var test_gfx_submit_calls: u32 = 0;
var test_gfx_complete_calls: u32 = 0;
var test_gfx_error_calls: u32 = 0;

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

    /// Selects the worker’s pinned CPU.
    cpu_pin: usize = 0,

    /// Points to the mapped framebuffer memory.
    mmap_ptr: ?[*]u8 = null,

    /// Gives one mapped page’s byte stride.
    mmap_page_stride: usize = 0,

    fn nowNs() u64 {
        var ts: linux.timespec = undefined;
        const result = linux.clock_gettime(.MONOTONIC, &ts);
        if (@as(isize, @bitCast(result)) < 0 or ts.sec < 0 or ts.nsec < 0) return 0;
        return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
    }

    fn pinThreadToCpu(cpu: usize) void {
        var set: linux.cpu_set_t = [_]usize{0} ** (linux.CPU_SETSIZE / @sizeOf(usize));
        set[cpu / @bitSizeOf(usize)] = @as(usize, 1) << @intCast(cpu % @bitSizeOf(usize));
        linux.sched_setaffinity(0, &set) catch {};
    }

    fn panToPageIndex(self: *BlitThread, page: u32) void {
        self.var_info.yoffset = page * self.var_info.yres;
        self.var_info.activate = FB_ACTIVATE_NOW;
        _ = linux.ioctl(self.fd, FBIOPAN_DISPLAY, @intFromPtr(&self.var_info));
    }

    fn executeJob(self: *BlitThread, job: BlitJob, page: u32) void {
        const t0 = nowNs();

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
                if (job.gfx_on_complete) |on_complete| on_complete();
                return;
            }
            if (job.gfx_on_error) |on_error| on_error();
            if (job.gfx_on_complete) |on_complete| on_complete();
            return;
        }

        if (self.mmap_ptr == null) {
            if (job.gfx_on_complete) |on_complete| on_complete();
            return;
        }

        const mmap_base = self.mmap_ptr.?;
        const stride = self.mmap_page_stride;
        const dst_slice = mmap_base[page * stride .. page * stride + job.len];
        const src_slice = job.ptr[0..job.len];
        @memcpy(dst_slice, src_slice);
        asm volatile ("dsb sy" ::: .{ .memory = true });
        self.panToPageIndex(page);
        self.pan_ns_total += nowNs() - t0;
        self.pan_count += 1;
        if (job.gfx_on_complete) |on_complete| on_complete();
    }

    fn loop(self: *BlitThread) void {
        pinThreadToCpu(self.cpu_pin);
        while (true) {
            self.mutex.lockUncancelable(self.io);
            while (self.pending_page.load(.acquire) < 0 and self.running.load(.acquire)) {
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
            const page = self.pending_page.swap(-1, .acq_rel);
            const keep_running = self.running.load(.acquire);
            if (page >= 0) {
                const job = self.jobs[@intCast(page)];
                self.mutex.unlock(self.io);
                self.executeJob(job, @intCast(page));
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
        self.pending_page.store(-1, .release);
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
        var old_complete: ?GfxCompleteFn = null;
        if (old_page >= 0) old_complete = self.jobs[@intCast(old_page)].gfx_on_complete;
        self.jobs[page] = job;
        self.pending_page.store(@intCast(page), .release);
        self.mutex.unlock(self.io);

        if (old_complete) |on_complete| on_complete();
        self.cond.signal(self.io);
    }

    /// Stops worker and waits for completion.
    pub fn stop(self: *BlitThread) void {
        if (self.thread) |t| {
            self.mutex.lockUncancelable(self.io);
            self.running.store(false, .release);
            self.mutex.unlock(self.io);
            self.cond.signal(self.io);
            t.join();
            self.thread = null;
        }
    }

    /// Clears accumulated pan timing counters.
    pub fn resetStats(self: *BlitThread) void {
        self.pan_ns_total = 0;
        self.pan_count = 0;
    }
};
