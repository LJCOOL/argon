//! Feeds presented runner pages to the development recorder.

const std = @import("std");
const device = @import("device");
const dev_recording = @import("dev_recording");
const dev_screenshot = @import("dev_screenshot");
const video_state = @import("video_state.zig");
const screenshot = @import("video_screenshot.zig");

const NUM_PAGES = video_state.NUM_PAGES;
const buf_size = video_state.BUF_SIZE;
const width = device.config.screen_width;
const height = device.config.screen_height;
const orientation = @field(
    dev_recording.Orientation,
    @tagName(dev_screenshot.CaptureOrientation.forPanel(device.config.panel_orientation)),
);

fn beginSegment(io: std.Io) void {
    dev_recording.beginSegment(io, .runner_core, video_state.current().session.core_fps, orientation);
}

fn beginMenuSegment(io: std.Io) void {
    dev_recording.beginSegment(io, .runner_menu, 60, orientation);
}

fn writePage(io: std.Io, bytes: []const u8) void {
    const aligned: []align(@alignOf(u32)) const u8 = @alignCast(bytes[0..buf_size]);
    dev_recording.writeFrame(io, std.mem.bytesAsSlice(u32, aligned), width, height, width);
}

/// Records a composed software page before it is presented; false when nothing was written.
pub fn recordPresentedSoftwarePage(back: u32) bool {
    if (!dev_recording.active() or back >= NUM_PAGES) return false;
    const framebuffer = &video_state.current().framebuffer;
    beginSegment(framebuffer.g_io);
    writePage(framebuffer.g_io, framebuffer.pixel_bufs[back][0..]);
    return true;
}

/// Records the displayed hardware page once the blit worker has finished with it;
/// false when nothing was written.
pub fn recordDisplayedMappedPage() bool {
    if (!dev_recording.active()) return false;
    const framebuffer = &video_state.current().framebuffer;
    if (!framebuffer.blit_thread.waitUntilIdle()) return false;
    if (!screenshot.copyDisplayedFrameToAnimSource()) return false;
    beginSegment(framebuffer.g_io);
    writePage(framebuffer.g_io, framebuffer.anim_source[0..]);
    return true;
}

/// Repeats the previous recorded frame for a duplicate core frame.
pub fn recordRepeat() void {
    if (!dev_recording.active()) return;
    const framebuffer = &video_state.current().framebuffer;
    beginSegment(framebuffer.g_io);
    dev_recording.writeRepeat(framebuffer.g_io);
}

/// Records a composed in-game menu page before it is presented; false when nothing was written.
pub fn recordMenuPage(back: u32) bool {
    if (!dev_recording.active() or back >= NUM_PAGES) return false;
    const framebuffer = &video_state.current().framebuffer;
    beginMenuSegment(framebuffer.g_io);
    writePage(framebuffer.g_io, framebuffer.pixel_bufs[back][0..]);
    return true;
}

/// Repeats the previous recorded frame for a menu frame that wrote nothing.
pub fn recordMenuRepeat() void {
    if (!dev_recording.active()) return;
    const framebuffer = &video_state.current().framebuffer;
    beginMenuSegment(framebuffer.g_io);
    dev_recording.writeRepeat(framebuffer.g_io);
}
