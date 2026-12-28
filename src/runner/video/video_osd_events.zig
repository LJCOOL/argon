//! Drives on-screen display notifications, theme colours, and animation timing.

const osd = @import("osd");
const clock = @import("video_clock.zig");
const video_state = @import("video_state.zig");

/// Shows volume level for one second.
/// The launcher shares the OSD without a bound game session.
pub fn notifyVolumeChange(level: u8) void {
    if (video_state.tryCurrent()) |state| state.osd_state.osd_level = level;
    osd.triggerOsd(.volume, level, 0, 1_000_000_000, @as(i64, @intCast(clock.nowNs())));
}

/// Shows active disc for one second.
pub fn notifyDiscSwap(disc_num: u8) void {
    const osd_state = &video_state.current().osd_state;
    osd_state.disc_osd_disc_num = disc_num;
    osd.triggerOsd(.disc, 0, disc_num, 1_000_000_000, @as(i64, @intCast(clock.nowNs())));
}

/// Shows the active N64 control layout for one second.
pub fn notifyControlLayout(stick: bool) void {
    osd.triggerOsd(.control_layout, @intFromBool(stick), 0, 1_000_000_000, @as(i64, @intCast(clock.nowNs())));
}

/// Shows brightness level for one second.
pub fn notifyBrightnessChange(level: u8) void {
    const osd_state = &video_state.current().osd_state;
    osd_state.brt_osd_level = level;
    osd.triggerOsd(.brightness, level, 0, 1_000_000_000, @as(i64, @intCast(clock.nowNs())));
}

/// Shows the hints OSD without timeout.
pub fn notifyHintOsd() void {
    osd.triggerOsd(.hints, 0, 0, 0, @as(i64, @intCast(clock.nowNs())));
}

/// Shows idle warning for ten seconds.
pub fn notifyIdleWarning() void {
    osd.triggerOsd(.warning, 10, 0, 10_000_000_000, @as(i64, @intCast(clock.nowNs())));
}

/// Dismisses the visible idle warning.
pub fn dismissIdleWarning() void {
    if (osd.get().active_osd == .warning and osd.get().anim_state == .visible) {
        osd.startDismissal(@as(i64, @intCast(clock.nowNs())));
    }
}

/// Updates OSD colors using packed values.
pub fn setOsdThemeColours(bg: u32, fg: u32, accent: u32) void {
    const framebuffer = &video_state.current().framebuffer;
    const changed = framebuffer.g_osd_bg != bg or framebuffer.g_osd_fg != fg or framebuffer.g_osd_accent != accent;
    osd.setRunnerBackgroundTint(bg);
    framebuffer.g_osd_bg = bg;
    framebuffer.g_osd_fg = fg;
    framebuffer.g_osd_accent = accent;
    if (changed) osd.invalidateThemeTiles();
}

/// Advances active OSD animation state.
pub fn renderBrightnessOsdIfActive() void {
    renderOsdAnimState();
}

/// Advances OSD animation once per frame.
pub fn renderOsdAnimState() void {
    const osd_state = &video_state.current().osd_state;
    const now_ns = clock.nowNs();

    const now_frame = now_ns / 16_666_667;
    if (now_frame == osd_state.osd_anim_last_frame) return;
    osd_state.osd_anim_last_frame = now_frame;

    const prev_anim_state = osd.get().anim_state;
    const dismissed_type = osd.get().active_osd;
    osd.updateAnimState(@as(i64, @intCast(now_ns)));

    if (prev_anim_state == .dismissing and osd.get().anim_state == .idle) {
        osd_state.osd_clear_frames = 3;
        osd_state.osd_clear_type = dismissed_type;
    }

    if (osd_state.osd_clear_frames > 0) osd_state.osd_clear_frames -= 1;
}

/// Advances the active OSD animation.
pub fn renderOsdIfActive() void {
    renderOsdAnimState();
}

/// Advances the disc OSD animation.
pub fn renderDiscOsdIfActive() void {
    renderOsdAnimState();
}
