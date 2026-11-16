//! Renders CRT shutdown and wake animation frames into page zero of the framebuffer.

const device = @import("device");
const easing = @import("easing");
const osd = @import("osd");
const clock = @import("video_clock.zig");
const present = @import("video_present.zig");
const screenshot = @import("video_screenshot.zig");
const std = @import("std");
const video_state = @import("video_state.zig");

/// Draws the vertical squeeze from the animation source at eased progress `t` in 0..1.
pub fn renderSqueezeFrame(t: f32) void {
    const framebuffer = &video_state.current().framebuffer;
    const center_y = device.config.screen_height / 2;
    const eased = easing.easeOutCubic(t);
    const scale = @max(1.0 - eased, 0.01);
    const dest = &framebuffer.pixel_bufs[0];
    const row_stride = device.config.screen_width * 4;
    const amp: f32 = 1.0 + (1.0 - scale) * 3.0;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(i32, @intCast(y)) - @as(i32, @intCast(center_y));

        const source_y_f = @as(f32, @floatFromInt(center_y)) + @as(f32, @floatFromInt(dy)) / scale;
        const dest_row = @as(u32, y) * row_stride;

        if (source_y_f < 0.0 or source_y_f >= @as(f32, @floatFromInt(device.config.screen_height))) {
            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }

        const row_floor = @as(u32, @intFromFloat(@floor(source_y_f)));
        const frac = source_y_f - @floor(source_y_f);
        const row_ceil = @min(row_floor + 1, device.config.screen_height - 1);
        const src_floor_row = row_floor * row_stride;
        const src_ceil_row = row_ceil * row_stride;

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {
            const b_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 0]);
            const g_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 1]);
            const r_f = @as(u32, framebuffer.anim_source[src_floor_row + x + 2]);
            const b_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 0]);
            const g_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 1]);
            const r_c = @as(u32, framebuffer.anim_source[src_ceil_row + x + 2]);
            const a = framebuffer.anim_source[src_floor_row + x + 3];

            const b_lerp = @as(f32, @floatFromInt(b_f)) * (1.0 - frac) + @as(f32, @floatFromInt(b_c)) * frac;
            const g_lerp = @as(f32, @floatFromInt(g_f)) * (1.0 - frac) + @as(f32, @floatFromInt(g_c)) * frac;
            const r_lerp = @as(f32, @floatFromInt(r_f)) * (1.0 - frac) + @as(f32, @floatFromInt(r_c)) * frac;

            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(b_lerp * amp)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(g_lerp * amp)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(r_lerp * amp)), 255)));
            dest[dest_row + x + 3] = a;
        }
    }
}

/// Draws the fading scanline from the animation source at eased progress `t` in 0..1.
pub fn renderFadeFrame(t: f32) void {
    const framebuffer = &video_state.current().framebuffer;
    const center_y = device.config.screen_height / 2;
    const eased = easing.easeInCubic(t);
    const brightness: f32 = 1.0 - eased;
    const spread: f32 = 2.0 + eased * 2.0;
    const dest = &framebuffer.pixel_bufs[0];
    const row_stride = device.config.screen_width * 4;

    const center_row = @as(u32, center_y) * row_stride;

    var y: u32 = 0;
    while (y < device.config.screen_height) : (y += 1) {
        const dy = @as(f32, @floatFromInt(@as(i32, @intCast(y)) - @as(i32, @intCast(center_y))));
        const weight = std.math.exp(-((dy * dy) / (2.0 * spread * spread)));
        const effective_brightness = brightness * weight;
        const dest_row = @as(u32, y) * row_stride;

        if (effective_brightness < 0.01) {
            @memset(dest[dest_row .. dest_row + row_stride], 0);
            continue;
        }

        var x: u32 = 0;
        while (x < row_stride) : (x += 4) {
            const b = @as(u32, framebuffer.anim_source[center_row + x + 0]);
            const g = @as(u32, framebuffer.anim_source[center_row + x + 1]);
            const r = @as(u32, framebuffer.anim_source[center_row + x + 2]);
            const v = effective_brightness;
            dest[dest_row + x + 0] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(b)) * v)), 255)));
            dest[dest_row + x + 1] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(g)) * v)), 255)));
            dest[dest_row + x + 2] = @as(u8, @intCast(@min(@as(u32, @intFromFloat(@as(f32, @floatFromInt(r)) * v)), 255)));
            dest[dest_row + x + 3] = 0xFF;
        }
    }
}

// Remembers whether the shutdown animation stopped double buffering, so a wake can restart it.
var db_was_enabled = false;

/// Runs the timed CRT shutdown transition.
pub fn renderCrtShutdown() void {
    const framebuffer = &video_state.current().framebuffer;
    if (framebuffer.fb_fd < 0) return;

    db_was_enabled = framebuffer.db_enabled;
    if (framebuffer.db_enabled) {
        framebuffer.blit_thread.drainAndStop();
        framebuffer.db_enabled = false;
    }
    present.settleDeferredPresentFailure();

    if (!screenshot.copyDisplayedFrameToAnimSource()) {
        @memcpy(framebuffer.anim_source, &framebuffer.pixel_bufs[framebuffer.db_page]);
    }

    if (!osd.get().animations_enabled) {
        @memset(&framebuffer.pixel_bufs[0], 0);
        present.presentFrame();
        return;
    }
    const t0 = clock.nowNs();
    const SQUEEZE_NS: u64 = 300_000_000;
    while (true) {
        const elapsed = clock.nowNs() - t0;
        if (elapsed >= SQUEEZE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(SQUEEZE_NS));
        renderSqueezeFrame(t);
        present.presentFrame();
    }

    const fade_t0 = clock.nowNs();
    const FADE_NS: u64 = 200_000_000;
    while (true) {
        const elapsed = clock.nowNs() - fade_t0;
        if (elapsed >= FADE_NS) break;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(FADE_NS));
        renderFadeFrame(t);
        present.presentFrame();
    }

    @memset(&framebuffer.pixel_bufs[0], 0);
    present.presentFrame();
}

/// Plays the shutdown transition in reverse from the frame it captured, then restarts double
/// buffering if the shutdown animation stopped it.
pub fn renderCrtWake() void {
    const framebuffer = &video_state.current().framebuffer;
    if (framebuffer.fb_fd < 0) return;

    if (osd.get().animations_enabled) {
        const fade_t0 = clock.nowNs();
        const FADE_NS: u64 = 200_000_000;
        while (true) {
            const elapsed = clock.nowNs() - fade_t0;
            if (elapsed >= FADE_NS) break;
            renderFadeFrame(1.0 - @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(FADE_NS)));
            present.presentFrame();
        }

        const t0 = clock.nowNs();
        const SQUEEZE_NS: u64 = 300_000_000;
        while (true) {
            const elapsed = clock.nowNs() - t0;
            if (elapsed >= SQUEEZE_NS) break;
            renderSqueezeFrame(1.0 - @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(SQUEEZE_NS)));
            present.presentFrame();
        }
    }

    @memcpy(&framebuffer.pixel_bufs[0], framebuffer.anim_source);
    present.presentFrame();

    if (db_was_enabled and framebuffer.blit_thread.start(framebuffer.fb_fd, framebuffer.db_var_info, framebuffer.g_io)) {
        framebuffer.db_enabled = true;
        framebuffer.db_page = 0;
    }
    db_was_enabled = false;
}
