//! Supplies inert display and audio output stubs for the host test device.

const std = @import("std");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const art_frame_plan = @import("art_frame_plan");
const frame_request = @import("frame_request.zig");

/// Carries the frame timestamps and screen identity associated with a lease.
pub const PresenterSubmitInfo = struct {
    /// Gives the start time of the rendered frame.
    frame_start_ns: i64,
    /// Gives the time spent waiting for a writable presenter slot.
    acquire_wait_ns: u64,
    /// Gives the time at which CPU rendering finished.
    render_done_ns: i64,
    /// Identifies the screen that produced the frame, when known.
    screen_kind: ?[]const u8,
};

/// Gives the writable surfaces for one frame; the host stub never issues one.
pub const PresenterLease = struct {
    /// Identifies the reserved slot.
    slot: u1,
    /// Points to the primary surface.
    surface: *z2d.Surface,
    /// Points to the primary surface pixels as 32-bit words.
    pixels: []u32,
    /// Gives the physical address of the primary surface.
    source_padd: u64,
    /// Points to the transparent foreground surface.
    foreground_surface: *z2d.Surface,
    /// Points to the foreground pixels as 32-bit words.
    foreground_pixels: []u32,
    /// Gives the physical address of the foreground surface.
    foreground_padd: u64,
};

/// Records timestamps for one completed frame; the host stub never reports one.
pub const PresenterCompletion = struct {
    /// Gives the start time of the rendered frame.
    frame_start_ns: i64,
    /// Identifies the screen that produced the frame, when known.
    screen_kind: ?[]const u8,
    /// Gives the time spent waiting for a writable presenter slot.
    acquire_wait_ns: u64,
    /// Gives CPU render duration.
    render_ns: u64,
    /// Gives hardware submission duration.
    hardware_submit_ns: u64,
    /// Gives hardware fence wait duration.
    fence_ns: u64,
    /// Gives framebuffer page-pan duration.
    pan_ns: u64,
    /// Gives the timestamp after the page pan completed.
    frame_end_ns: i64,
};

/// Launcher presenter stub that never leases a slot and never accepts a frame.
pub const Presenter = struct {
    /// Reports bounded jobs that were coalesced or failed.
    pub const Counters = struct {
        /// Counts pending jobs replaced by newer frames.
        coalesced: u32 = 0,
        /// Counts runtime failures.
        failed: u32 = 0,
    };

    /// Creates an inactive presenter and ignores every argument.
    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        fd: i32,
        db_enabled: bool,
        var_info: *fb_mod.FbVarScreenInfo,
        db_page: *u1,
    ) Presenter {
        _ = .{ allocator, io, fd, db_enabled, var_info, db_page };
        return .{};
    }

    /// Does nothing; the presenter stays inactive.
    pub fn start(self: *Presenter) void {
        _ = self;
    }

    /// Reports false because the stub has no hardware path.
    pub fn enabled(self: *const Presenter) bool {
        _ = self;
        return false;
    }

    /// Returns null because the stub never has a writable slot.
    pub fn acquire(self: *Presenter) ?PresenterLease {
        _ = self;
        return null;
    }

    /// Does nothing because the stub never issues a lease.
    pub fn cancel(self: *Presenter, lease: PresenterLease) void {
        _ = .{ self, lease };
    }

    /// Rejects the frame because the stub never issues a lease.
    pub fn submit(self: *Presenter, lease: PresenterLease, info: PresenterSubmitInfo) bool {
        _ = .{ self, lease, info };
        return false;
    }

    /// Rejects the layered frame without taking ownership of the plan.
    pub fn submitLayered(
        self: *Presenter,
        lease: PresenterLease,
        plan: *art_frame_plan.Plan,
        info: PresenterSubmitInfo,
    ) bool {
        _ = .{ self, lease, plan, info };
        return false;
    }

    /// Reports zero completions.
    pub fn drainCompletions(self: *Presenter, out: []PresenterCompletion) usize {
        _ = .{ self, out };
        return 0;
    }

    /// Reports zeroed counters.
    pub fn takeCounters(self: *Presenter) Counters {
        _ = self;
        return .{};
    }

    /// Returns immediately because nothing is queued.
    pub fn waitForIdle(self: *Presenter) void {
        _ = self;
    }

    /// Does nothing because no worker runs.
    pub fn stop(self: *Presenter) void {
        _ = self;
    }

    /// Does nothing because no worker runs.
    pub fn @"resume"(self: *Presenter) void {
        _ = self;
    }

    /// Does nothing because the stub owns no resources.
    pub fn deinit(self: *Presenter) void {
        _ = self;
    }
};

/// Runner frame presenter stub that reports every frame as unavailable.
pub const FramePresenter = struct {
    /// Describes one frame for the presenter.
    pub const FrameRequest = frame_request.FrameRequest;
    /// Names a retained composition layer: overlay, osd, or badge.
    pub const Layer = enum { overlay, osd, badge };
    /// Placeholder frame handle; the stub never creates one.
    pub const Frame = struct {
        /// Names the display page the frame targets.
        page: u32 = 0,
    };
    /// Reports how a presentation attempt ended.
    pub const Status = enum { presented, unavailable, failed };
    /// Reports whether presented frames land in framebuffer pages.
    pub const composes_pages = true;
    /// Describes the framebuffer the presenter would write pages into.
    pub const DisplayLayout = struct {
        /// Gives the open framebuffer descriptor.
        fd: i32,
        /// Counts display pages available for page flipping.
        page_count: u32,
        /// Gives the framebuffer row stride in bytes.
        line_length_bytes: u32,
        /// Gives the visible row count of one page.
        rows: u32,
        /// Gives the total row count across all pages.
        virtual_rows: u32,
        /// Reports whether the framebuffer is memory-mapped.
        mapped: bool,
        /// Reports whether pages are flipped by an asynchronous worker.
        buffered: bool,
    };

    /// Returns false because the stub cannot compose frames.
    pub fn init(layout: DisplayLayout) bool {
        _ = layout;
        return false;
    }

    /// Does nothing because the stub owns no resources.
    pub fn deinit() void {}

    /// Reports false because nothing is allocated.
    pub fn isInitialized() bool {
        return false;
    }

    /// Reports false because no display accepts pages.
    pub fn displayReady() bool {
        return false;
    }

    /// Ignores the I/O instance.
    pub fn setIo(io: std.Io) void {
        _ = io;
    }

    /// Computes OSD layer geometry from screen width and scale without allocating.
    pub fn osdLayerDimensions(screen_width: u32, ui_scale: u8) struct { stride_bytes: u32, height: u32, bytes: u32 } {
        const stride_bytes = screen_width * 4;
        const height = @max(@as(u32, 444), @as(u32, ui_scale) * 222);
        return .{ .stride_bytes = stride_bytes, .height = height, .bytes = stride_bytes * height };
    }

    /// Returns null because no layer exists.
    pub fn layerBytes(layer: Layer) ?[]u8 {
        _ = layer;
        return null;
    }

    /// Returns null because no layer exists.
    pub fn layerStrideBytes(layer: Layer) ?u32 {
        _ = layer;
        return null;
    }

    /// Returns null because the stub has no staging buffer.
    pub fn stagingStrideBytes(width: u32) ?u32 {
        _ = width;
        return null;
    }

    /// Returns null because the stub has no staging buffer.
    pub fn stagingPixels(frame: *Frame) ?[]u32 {
        _ = frame;
        return null;
    }

    /// Returns false because the stub has no staging buffer.
    pub fn stageFullFrame(frame: *Frame, pixels: []const u8) bool {
        _ = .{ frame, pixels };
        return false;
    }

    /// Returns false: nothing is retained between frames.
    pub fn stagingHolds(key: u32) bool {
        _ = key;
        return false;
    }

    /// Does nothing: nothing is retained between frames.
    pub fn markStaging(key: u32) void {
        _ = key;
    }

    /// Returns false: nothing is retained between frames.
    pub fn layerHolds(layer: Layer, key: u32) bool {
        _ = .{ layer, key };
        return false;
    }

    /// Does nothing: nothing is retained between frames.
    pub fn markLayer(layer: Layer, key: u32) void {
        _ = .{ layer, key };
    }

    /// Does nothing because the stub has no staging buffer.
    pub fn acquireStaging() void {}

    /// Does nothing because the stub has no staging buffer.
    pub fn releaseStaging() callconv(.c) void {}

    /// Returns null because the stub cannot present any frame.
    pub fn beginFrame(request: *const FrameRequest) ?*Frame {
        _ = request;
        return null;
    }

    /// Does nothing because the stub never prepares a frame.
    pub fn cancelFrame(frame: *Frame) void {
        _ = frame;
    }

    fn rejectRun(context: *anyopaque, token: u64) callconv(.c) i32 {
        _ = .{ context, token };
        return -1;
    }

    fn noRelease(context: *anyopaque) callconv(.c) void {
        _ = context;
    }

    /// Describes a submission that fails and releases nothing.
    pub fn submission(frame: *Frame) frame_request.Submission {
        return .{ .run = rejectRun, .token = 0, .context = @ptrCast(frame), .complete = noRelease };
    }

    /// Reports `unavailable` so callers fall back to software presentation.
    pub fn present(frame: *Frame) Status {
        _ = frame;
        return .unavailable;
    }

    /// Returns false because the stub holds no frame pixels.
    pub fn recoverFrame(frame: ?*const Frame, page: []u8) bool {
        _ = .{ frame, page };
        return false;
    }
};

/// Audio sink stub that accepts every sample and discards it.
pub const AudioSink = struct {
    /// Selects mono or interleaved stereo sample layout.
    pub const Channels = enum { mono, stereo };

    /// Reports true because the stub needs no libraries.
    pub fn isLoaded() bool {
        return true;
    }

    /// Accepts any configuration and returns true.
    pub fn prime(sample_rate: u32, channels: Channels, latency_ms: u32) bool {
        _ = .{ sample_rate, channels, latency_ms };
        return true;
    }

    /// Does nothing.
    pub fn beginSend(sample_rate: u32, channels: Channels, target_ms: u32) void {
        _ = .{ sample_rate, channels, target_ms };
    }

    /// Discards the samples and returns true.
    pub fn sendAndLimit(buf: [*]const i16, frames: u32) bool {
        _ = .{ buf, frames };
        return true;
    }

    /// Does nothing.
    pub fn stopSend() void {}
};

/// Display memory stub that is never open and never allocates.
pub const DisplayMemory = struct {
    /// Identifies one display-memory allocation.
    pub const Buffer = struct {
        /// Gives the physical address.
        padd: u64,
        /// Points to the mapped bytes.
        vadd: [*]u8,
        /// Gives the allocation size in bytes.
        alloc_bytes: u32,
    };

    /// Reports false because no display backend exists.
    pub fn isOpen() bool {
        return false;
    }

    /// Returns null because nothing can be allocated.
    pub fn alloc(size: u32) ?Buffer {
        _ = size;
        return null;
    }

    /// Does nothing because nothing is ever allocated.
    pub fn free(buffer: *Buffer) void {
        _ = buffer;
    }

    /// Does nothing because nothing is ever allocated.
    pub fn flush(buffer: *const Buffer, used_bytes: u32) void {
        _ = .{ buffer, used_bytes };
    }
};

test "host stubs report no hardware" {
    try std.testing.expect(!FramePresenter.isInitialized());
    try std.testing.expect(!DisplayMemory.isOpen());
    try std.testing.expect(AudioSink.prime(48000, .mono, 25));
    var pixels = [_]i16{ 0, 0 };
    try std.testing.expect(AudioSink.sendAndLimit(&pixels, 1));
}
