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

/// Requests current variable-screen information.
pub const FBIOGET_VSCREENINFO: u32 = 0x4600;
/// Applies variable-screen information.
pub const FBIOPUT_VSCREENINFO: u32 = 0x4601;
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

/// Selects a page during vertical blank.
pub fn panToPage(fd: i32, info: *FbVarScreenInfo, page: u1) void {
    info.yoffset = @as(u32, page) * info.yres;
    info.activate = FB_ACTIVATE_VBL;
    _ = linux.ioctl(fd, FBIOPAN_DISPLAY, @intFromPtr(info));
}

/// Describes one source copy.
pub const BlitJob = struct {
    /// Points to caller-owned source bytes.
    ptr: [*]const u8,
    /// Gives bytes to copy.
    len: usize,
};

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
        _ = linux.clock_gettime(.MONOTONIC, &ts);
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
        if (self.mmap_ptr == null) return;
        const t0 = nowNs();

        const mmap_base = self.mmap_ptr.?;
        const stride = self.mmap_page_stride;
        const dst_slice = mmap_base[page * stride .. page * stride + job.len];
        const src_slice = job.ptr[0..job.len];
        @memcpy(dst_slice, src_slice);
        asm volatile ("dsb sy" ::: .{ .memory = true });
        self.panToPageIndex(page);
        self.pan_ns_total += nowNs() - t0;
        self.pan_count += 1;
    }

    fn loop(self: *BlitThread) void {
        pinThreadToCpu(self.cpu_pin);
        while (self.running.load(.acquire)) {
            const page = self.pending_page.swap(-1, .acquire);
            if (page >= 0) {
                self.executeJob(self.jobs[@intCast(page)], @intCast(page));
                continue;
            }

            self.mutex.lockUncancelable(self.io);
            const page2 = self.pending_page.swap(-1, .acquire);
            if (page2 >= 0) {
                self.mutex.unlock(self.io);
                self.executeJob(self.jobs[@intCast(page2)], @intCast(page2));
            } else if (self.running.load(.acquire)) {
                self.cond.waitUncancelable(self.io, &self.mutex);
                self.mutex.unlock(self.io);
            } else {
                self.mutex.unlock(self.io);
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
        self.jobs[page] = job;
        self.mutex.lockUncancelable(self.io);
        self.pending_page.store(@intCast(page), .release);
        self.mutex.unlock(self.io);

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
