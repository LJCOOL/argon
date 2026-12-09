//! Presents runner frames by handing a full logical image to the display, which turns it into a
//! framebuffer page with the RGA (one CPU pass if the RGA fails). The runner's blit worker pans.
//! Takes whole-display images (a display image, or a CPU-scaled core frame) with no retained layers;
//! anything else returns null from `beginFrame` so the runner composes it in software.

const std = @import("std");
const log = @import("log");
const request_types = @import("../frame_request.zig");
const display = @import("../display/display.zig");
const xu = @import("../xu_mini_m.zig");

const XuDisplay = display.Display(xu.config.panel_orientation);
const WIDTH: u32 = xu.config.screen_width;
const HEIGHT: u32 = xu.config.screen_height;
const PIXELS: usize = @as(usize, WIDTH) * HEIGHT;
const ROW_BYTES: u32 = WIDTH * 4;

/// Describes one frame for the presenter.
pub const FrameRequest = request_types.FrameRequest;
/// Names a retained composition layer; the CPU presenter keeps none.
pub const Layer = enum { overlay, osd, badge };
/// Holds the page a prepared frame targets.
pub const Frame = struct {
    /// Names the display page the frame targets.
    page: u32 = 0,
};
/// Reports how a presentation attempt ended.
pub const Status = enum {
    /// The frame reached the display.
    presented,
    /// The display cannot take the frame, so the caller should present in software.
    unavailable,
    /// The frame was accepted but could not be written.
    failed,
};
/// Reports that presented frames land in framebuffer pages the runner pans to.
pub const composes_pages = true;
/// Describes the framebuffer the presenter writes pages into.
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

var injected: ?display.Fb = null;
var screen: ?XuDisplay = null;
var page_count: u32 = 0;
var staging: ?[]u32 = null;
var staging_busy: std.atomic.Value(bool) = .init(false);
var frame: Frame = .{};

/// Supplies a framebuffer for the next `init` instead of mapping the descriptor; for tests.
pub fn withFb(supplied: ?display.Fb) void {
    injected = supplied;
}

/// Opens the display, checks the panel geometry, and allocates staging; returns whether frames can be presented.
pub fn init(layout: DisplayLayout) bool {
    deinit();
    // display-owner-exception: XU frame presenter opens its own display-owner mapping through Display.open
    var opened = (if (injected) |fb| XuDisplay.openFb(fb, null) else XuDisplay.open(xu.config.fb_device, xu.displayRotator())) catch return false;
    if (opened.width != WIDTH or opened.height != HEIGHT) {
        log.info("video: framebuffer geometry does not match the XU panel; XU presenter disabled");
        opened.close();
        return false;
    }
    const buffer = std.heap.page_allocator.alloc(u32, PIXELS) catch {
        opened.close();
        return false;
    };
    @memset(buffer, 0xff000000);
    page_count = @min(opened.pageCount(), @max(layout.page_count, 1));
    screen = opened;
    staging = buffer;
    log.info("video: XU display present active");
    return true;
}

/// Releases staging and the display.
pub fn deinit() void {
    if (staging) |buffer| std.heap.page_allocator.free(buffer);
    staging = null;
    if (screen) |*d| d.close();
    screen = null;
    page_count = 0;
}

/// Reports whether staging is allocated.
pub fn isInitialized() bool {
    return staging != null;
}

/// Reports whether a framebuffer is bound.
pub fn displayReady() bool {
    return screen != null;
}

/// Ignores the I/O instance; the CPU presenter does not wait on anything.
pub fn setIo(io: std.Io) void {
    _ = io;
}

/// Computes OSD layer geometry from screen width and scale without allocating.
pub fn osdLayerDimensions(screen_width: u32, ui_scale: u8) struct { stride_bytes: u32, height: u32, bytes: u32 } {
    const stride_bytes = screen_width * 4;
    const height = @max(@as(u32, 312), @as(u32, ui_scale) * 156);
    return .{ .stride_bytes = stride_bytes, .height = height, .bytes = stride_bytes * height };
}

/// Returns null: the CPU presenter keeps no retained layers.
pub fn layerBytes(layer: Layer) ?[]u8 {
    _ = layer;
    return null;
}

/// Returns null: the CPU presenter keeps no retained layers.
pub fn layerStrideBytes(layer: Layer) ?u32 {
    _ = layer;
    return null;
}

/// Returns the tight ARGB8888 stride for `width`, or null when it exceeds the screen.
pub fn stagingStrideBytes(width: u32) ?u32 {
    if (width == 0 or width > WIDTH) return null;
    return width * 4;
}

/// Returns the staging pixels, or null when unallocated.
pub fn stagingPixels(held: *Frame) ?[]u32 {
    _ = held;
    return staging;
}

/// Copies one complete logical ARGB8888 image into staging and returns success.
pub fn stageFullFrame(held: *Frame, pixels: []const u8) bool {
    _ = held;
    const buffer = staging orelse return false;
    if (pixels.len < PIXELS * 4) return false;
    @memcpy(std.mem.sliceAsBytes(buffer), pixels[0 .. PIXELS * 4]);
    return true;
}

/// Takes staging for a caller that reads it outside a frame.
pub fn acquireStaging() void {
    while (staging_busy.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

/// Releases staging; callable from the blit worker.
pub fn releaseStaging() callconv(.c) void {
    staging_busy.store(false, .release);
}

fn accepts(request: *const FrameRequest) bool {
    if (request.overlay != null or request.osd != null or request.badge != null) return false;
    if (request.page >= page_count) return false;
    return switch (request.content) {
        .display_image => true,
        .core => |core| core.staging == .cpu_scaled and core.effect == .none and
            core.staged.width == WIDTH and core.staged.height == HEIGHT and core.staged.stride_bytes == ROW_BYTES,
        .dual_screen => false,
    };
}

/// Prepares a frame holding staging, or returns null when the request needs software composition.
pub fn beginFrame(request: *const FrameRequest) ?*Frame {
    if (!displayReady() or !accepts(request)) return null;
    acquireStaging();
    frame = .{ .page = request.page };
    return &frame;
}

/// Releases a frame that will not be presented.
pub fn cancelFrame(held: *Frame) void {
    _ = held;
    releaseStaging();
}

fn releaseFrame(context: *anyopaque) callconv(.c) void {
    _ = context;
    releaseStaging();
}

/// Turns staging into `page` through the display: one RGA rotate from the logical image.
fn write(page: u32) bool {
    const buffer = staging orelse return false;
    if (screen == null or page >= page_count) return false;
    screen.?.fillPage(page, buffer) catch return false;
    return true;
}

fn run(context: *anyopaque, token: u64) callconv(.c) i32 {
    _ = context;
    return if (token <= std.math.maxInt(u32) and write(@intCast(token))) 0 else -1;
}

/// Describes a worker submission that turns staging into the frame's page and releases it.
pub fn submission(held: *Frame) request_types.Submission {
    return .{ .run = run, .token = held.page, .context = @ptrCast(held), .complete = releaseFrame };
}

/// Turns staging into the frame's page synchronously, releases the frame, and reports the outcome.
pub fn present(held: *Frame) Status {
    defer releaseStaging();
    if (!displayReady()) return .unavailable;
    return if (write(held.page)) .presented else .failed;
}

/// Copies staging, which is already the final logical image, into a software page.
pub fn recoverFrame(held: ?*const Frame, page: []u8) bool {
    _ = held;
    const buffer = staging orelse return false;
    if (page.len < PIXELS * 4) return false;
    @memcpy(page[0 .. PIXELS * 4], std.mem.sliceAsBytes(buffer));
    return true;
}
