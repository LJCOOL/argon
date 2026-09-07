//! Owns framebuffer, scaling, display-effect, and OSD state.
const std = @import("std");
const device = @import("device");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const osd = @import("osd");
const display_effect = @import("display_effect");

/// Gives the default page count.
pub const NUM_PAGES: u32 = 3;
/// Gives one page size in bytes.
pub const BUF_SIZE: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
/// Gives RGB565 screenshot bytes.
pub const SCREENSHOT_BUF_SIZE: usize = device.config.screen_width * device.config.screen_height * 2;

/// Owns framebuffer pages and mappings.
pub const FramebufferState = struct {
    /// Stores the open framebuffer descriptor.
    fb_fd: i32 = -1,
    /// Stores the active page count.
    active_pages: u32 = NUM_PAGES,
    /// Stores kernel framebuffer geometry.
    db_var_info: fb_mod.FbVarScreenInfo = undefined,
    /// Stores framebuffer row stride in bytes.
    fb_line_length: u32 = 0,
    /// Reports whether page blitting is active.
    db_enabled: bool = false,
    /// Owns asynchronous page submission state.
    blit_thread: fb_mod.BlitThread = .{},
    /// Stores the displayed page index.
    db_page: u32 = 0,
    /// Owns caller-independent ARGB page buffers.
    pixel_bufs: [NUM_PAGES][BUF_SIZE]u8 align(64) = undefined,
    /// Owns the RGB565 screenshot buffer.
    screenshot_buf: [SCREENSHOT_BUF_SIZE]u8 = undefined,
    /// Owns transition source pixels.
    anim_source: [BUF_SIZE]u8 align(64) = undefined,
    /// Reports whether screenshot bytes are valid.
    screenshot_buf_valid: bool = false,
    /// References the mapped framebuffer pages.
    mmap_ptr: ?[*]u8 = null,
    /// Stores the mapped framebuffer size.
    mmap_size: usize = 0,
    /// Stores mapped page stride in bytes.
    mmap_page_stride: usize = 0,
    /// Tracks initialized mapped pages.
    mmap_pages_inited: [NUM_PAGES]bool = .{false} ** NUM_PAGES,
    /// Owns decoded overlay RGB565 pixels.
    overlay_rgb565_buf: ?[]u16 = null,
    /// Owns decoded overlay transparency bits.
    overlay_mask_buf: ?[]u8 = null,
    /// Stores the active I/O interface.
    g_io: std.Io = undefined,
    /// Stores the active allocation interface.
    g_allocator: std.mem.Allocator = undefined,
    /// Stores the OSD background color.
    g_osd_bg: u32 = 0xff12101a,
    /// Stores the OSD foreground color.
    g_osd_fg: u32 = 0xffc5a8ff,
    /// Stores the OSD accent color.
    g_osd_accent: u32 = 0xffe14b58,
};

test "framebuffer state stores accent beside background and foreground" {
    const state: FramebufferState = .{
        .g_osd_bg = 0xff101010,
        .g_osd_fg = 0xfff0f0f0,
        .g_osd_accent = 0xffe94560,
    };

    try std.testing.expectEqual(@as(u32, 0xff101010), state.g_osd_bg);
    try std.testing.expectEqual(@as(u32, 0xfff0f0f0), state.g_osd_fg);
    try std.testing.expectEqual(@as(u32, 0xffe94560), state.g_osd_accent);
}

/// Owns scaled geometry and lookup tables.
pub const ScaleState = struct {
    /// Stores scaled draw width in pixels.
    scale_draw_w: u32 = 0,
    /// Stores scaled draw height in pixels.
    scale_draw_h: u32 = 0,
    /// Stores horizontal draw offset in pixels.
    scale_x_off: u32 = 0,
    /// Stores vertical draw offset in pixels.
    scale_y_off: u32 = 0,
    /// Maps destination columns to source columns.
    col_lut: [device.config.screen_width]u32 = undefined,
    /// Maps destination rows to source rows.
    row_lut: [device.config.screen_height]u32 = undefined,
    /// Maps reversed destination columns to sources.
    col_lut_rev: [device.config.screen_width]u32 = undefined,
    /// Caches the first destination column.
    dst_col0_cache: u32 = 0,
    /// Stores the last source width.
    last_src_w: u32 = 0,
    /// Stores the last source height.
    last_src_h: u32 = 0,
    /// Reports whether scale geometry is valid.
    scale_ready: bool = false,
    /// Reports whether phase lookup tables match the current scale geometry.
    phase_luts_ready: bool = false,
    /// Stores unscaled source width in pixels.
    base_w: u32 = 0,
    /// Stores unscaled source height in pixels.
    base_h: u32 = 0,
};

/// Owns LCD response history and the geometry identity that produced it.
pub const DisplayEffectState = struct {
    /// Owns the previous response frame without initialization overhead.
    response_history: [BUF_SIZE]u8 align(64) = undefined,
    /// Maps destination columns to LCD phase values.
    col_phase_lut: [device.config.screen_width]u8 = undefined,
    /// Maps destination rows to scanline phase values.
    row_phase_lut: [device.config.screen_height]u8 = undefined,
    /// Reports whether response history contains a usable previous frame.
    history_valid: bool = false,
    /// Stores the selected display effect.
    active: display_effect.DisplayEffect = .off,
    /// Stores the source frame width used by the history.
    source_w: u32 = 0,
    /// Stores the source frame height used by the history.
    source_h: u32 = 0,
    /// Stores the viewport draw width used by the history.
    draw_w: u32 = 0,
    /// Stores the viewport draw height used by the history.
    draw_h: u32 = 0,
    /// Stores the horizontal viewport offset used by the history.
    x_off: u32 = 0,
    /// Stores the vertical viewport offset used by the history.
    y_off: u32 = 0,
};

/// Owns raw frames and OSD state.
pub const OsdState = struct {
    /// Stores the current OSD level.
    osd_level: u8 = 0,
    /// Counts frames reserved for OSD clearing.
    osd_clear_frames: u32 = 0,
    /// Stores the last OSD animation frame.
    osd_anim_last_frame: u64 = 0,
    /// Owns the clean compositing frame.
    last_clean_frame: [BUF_SIZE]u8 align(64) = undefined,
    /// Owns the latest raw core frame.
    raw_core_buf: [BUF_SIZE]u8 align(64) = undefined,
    /// Stores raw core width in pixels.
    raw_core_w: u32 = 0,
    /// Stores raw core height in pixels.
    raw_core_h: u32 = 0,
    /// Stores the last raw scale mode.
    raw_scale_mode: osd.ScaleMode = .fit,
    /// Stores the last raw display effect.
    raw_display_effect: display_effect.DisplayEffect = .off,
    /// Stores the current disc OSD number.
    disc_osd_disc_num: u8 = 0,
    /// Stores the current brightness OSD level.
    brt_osd_level: u8 = 0,
};

/// Reserves transition state for lifecycle resets.
pub const TransitionState = struct {};

/// Owns framebuffer resources and pages.
pub var framebuffer: FramebufferState = .{};
/// Owns current scaling geometry and caches.
pub var scale: ScaleState = .{};
/// Owns display-effect selection, response history, and geometry identity.
pub var effect: DisplayEffectState = .{};
/// Owns current OSD frame and levels.
pub var osd_state: OsdState = .{};
/// Owns transition lifecycle state.
pub var transition: TransitionState = .{};

test "reset clears display effect history and retained preview identity" {
    const old_history_valid = effect.history_valid;
    const old_active = effect.active;
    const old_source_w = effect.source_w;
    const old_source_h = effect.source_h;
    const old_draw_w = effect.draw_w;
    const old_draw_h = effect.draw_h;
    const old_x_off = effect.x_off;
    const old_y_off = effect.y_off;
    const old_raw_effect = osd_state.raw_display_effect;
    const old_phase_luts_ready = scale.phase_luts_ready;
    defer {
        effect.history_valid = old_history_valid;
        effect.active = old_active;
        effect.source_w = old_source_w;
        effect.source_h = old_source_h;
        effect.draw_w = old_draw_w;
        effect.draw_h = old_draw_h;
        effect.x_off = old_x_off;
        effect.y_off = old_y_off;
        osd_state.raw_display_effect = old_raw_effect;
        scale.phase_luts_ready = old_phase_luts_ready;
    }

    effect.history_valid = true;
    effect.active = .lcd;
    effect.source_w = 320;
    effect.source_h = 240;
    effect.draw_w = 640;
    effect.draw_h = 480;
    effect.x_off = 12;
    effect.y_off = 18;
    osd_state.raw_display_effect = .scanlines;
    scale.phase_luts_ready = true;

    resetState();

    try std.testing.expect(!effect.history_valid);
    try std.testing.expectEqual(display_effect.DisplayEffect.off, effect.active);
    try std.testing.expectEqual(@as(u32, 0), effect.source_w);
    try std.testing.expectEqual(@as(u32, 0), effect.source_h);
    try std.testing.expectEqual(@as(u32, 0), effect.draw_w);
    try std.testing.expectEqual(@as(u32, 0), effect.draw_h);
    try std.testing.expectEqual(@as(u32, 0), effect.x_off);
    try std.testing.expectEqual(@as(u32, 0), effect.y_off);
    try std.testing.expectEqual(display_effect.DisplayEffect.off, osd_state.raw_display_effect);
    try std.testing.expect(!scale.phase_luts_ready);
}

/// Resets scale, OSD, and screenshot state.
pub fn resetState() void {
    scale.scale_ready = false;
    scale.phase_luts_ready = false;
    scale.base_w = 0;
    scale.base_h = 0;
    effect.history_valid = false;
    effect.active = .off;
    effect.source_w = 0;
    effect.source_h = 0;
    effect.draw_w = 0;
    effect.draw_h = 0;
    effect.x_off = 0;
    effect.y_off = 0;
    osd_state.osd_clear_frames = 0;
    osd_state.osd_level = 0;
    osd_state.brt_osd_level = 0;
    osd_state.disc_osd_disc_num = 0;
    osd_state.raw_display_effect = .off;
    framebuffer.screenshot_buf_valid = false;
}
