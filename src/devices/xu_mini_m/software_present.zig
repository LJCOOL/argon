//! Shows a logical software frame on the XU's quarter-turned panel: one rotated copy, then a pan.
//! The runner and launcher software paths call this through the device's `presentLogicalFrame`
//! hook instead of copying logical rows straight into the framebuffer.

const std = @import("std");
const log = @import("log");
const rotate_blit = @import("rotate_blit.zig");
const fb_seam = @import("fb_seam.zig");

const PIXELS: usize = @as(usize, rotate_blit.logical_width) * rotate_blit.logical_height;

var injected: ?fb_seam.Fb = null;
var system: fb_seam.System = .{};
var bound_fd: i32 = -1;
var fb: ?fb_seam.Fb = null;
var single: bool = false;
var logged: bool = false;

/// Supplies a framebuffer instead of mapping a descriptor; null restores the real one. For tests.
pub fn withFb(supplied: ?fb_seam.Fb) void {
    injected = supplied;
    reset();
}

/// Unmaps the framebuffer and forgets the pan state.
pub fn reset() void {
    system.close();
    bound_fd = -1;
    fb = null;
    single = false;
    logged = false;
}

fn bind(fd: i32) ?fb_seam.Fb {
    if (injected) |supplied| return supplied;
    if (fb != null and bound_fd == fd) return fb;
    reset();
    fb = system.open(fd) orelse return null;
    bound_fd = fd;
    return fb;
}

/// Rotates a 640x480 logical ARGB8888 frame into the framebuffer behind `fd` and returns the page shown,
/// or null when the framebuffer is unusable.
pub fn presentLogicalFrame(fd: i32, logical: []const u8) ?u1 {
    if (logical.len < PIXELS * 4) return null;
    const bound = bind(fd) orelse return null;
    // Re-read the shown page each call: the frame presenter and the runner pan too.
    var pages = fb_seam.Pages.probe(bound) orelse return null;
    if (single) pages.forceSingle();
    const pixels: []const u32 = @alignCast(std.mem.bytesAsSlice(u32, logical[0 .. PIXELS * 4]));
    const shown = pages.present(bound, pixels);
    if (shown.fell_back) single = true;
    if (!pages.isDouble() and !logged) {
        logged = true;
        log.info("xu software present: writing a single buffer");
    }
    return shown.page;
}
