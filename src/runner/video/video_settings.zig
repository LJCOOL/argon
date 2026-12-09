//! Caches the upright settings backdrop and blends the animated card onto upright software pages.

const std = @import("std");
const device = @import("device");
const core_frame = @import("core_frame");
const scale_mod = @import("scale.zig");
const preview_ops = @import("video_preview.zig");
const osd_plan = @import("video_osd_plan.zig");
const video_state = @import("video_state.zig");

/// Main-thread settings backdrop pixels; valid after `prepareSettingsBackground` succeeds.
var settings_background: [device.config.screen_width * device.config.screen_height]u32 align(64) = undefined;

/// Returns the cached backdrop as bytes.
pub fn backgroundBytes() []const u8 {
    return std.mem.sliceAsBytes(&settings_background);
}

/// Renders the retained core frame into the backdrop once; `ready` records success.
pub fn prepareSettingsBackground(ready: *bool) bool {
    const osd_state = &video_state.current().osd_state;
    if (osd_state.raw_snapshot_state != .ready) return false;
    const width = osd_state.raw_core_w;
    const height = osd_state.raw_core_h;
    const format: core_frame.PixelFormat = if (osd_state.raw_core_format == .rgb565) .rgb565 else .xrgb8888;
    const count = std.math.mul(usize, width, height) catch return false;
    const size = std.math.mul(usize, count, format.bytesPerPixel()) catch return false;
    if (width == 0 or height == 0 or size > osd_state.raw_core_buf.len or
        osd_state.raw_core_pitch != @as(usize, width) * format.bytesPerPixel()) return false;
    if (ready.*) return true;
    _ = scale_mod.refreshLutsForSourceDimensions(width, height);
    if (!preview_ops.renderCorePreview(&settings_background, .{
        .x = 0,
        .y = 0,
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    }, .{ .width = width, .height = height, .format = format, .pixels = osd_state.raw_core_buf[0..size] })) return false;
    ready.* = true;
    return true;
}

/// Alpha-blends the OSD tile onto an upright software page.
pub fn blendSettingsCard(back: u32, tile: osd_plan.OsdTile) void {
    const framebuffer = &video_state.current().framebuffer;
    const pixels = std.mem.bytesAsSlice(u32, framebuffer.pixel_bufs[back][0..]);
    for (0..tile.height) |y| {
        for (0..tile.width) |x| {
            const logical_x = tile.logical_x + x;
            const logical_y = tile.logical_y + y;
            if (logical_x >= device.config.screen_width or logical_y >= device.config.screen_height) continue;
            const index = logical_y * device.config.screen_width + logical_x;
            const source: u32 = @bitCast(tile.pixels[y * tile.width + x]);
            const alpha = source >> 24;
            const inverse = 255 - alpha;
            var result: u32 = 0xff000000;
            inline for (.{ 0, 8, 16 }) |shift| {
                const channel = (((source >> shift) & 255) * alpha + ((pixels[index] >> shift) & 255) * inverse) / 255;
                result |= channel << shift;
            }
            pixels[index] = result;
        }
    }
}
