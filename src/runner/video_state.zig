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

/// Identifies a contiguous nontransparent overlay run in framebuffer pixels.
pub const OverlaySpan = struct {
    /// Stores the destination pixel offset.
    dst_offset: u32,
    /// Stores the contiguous run length in pixels.
    len: u32,
};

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
    /// Stores the physical framebuffer base address.
    fb_phys_addr: u64 = 0,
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
    /// Tracks pages cleared for hardware-only composition.
    hardware_pages_ready: [NUM_PAGES]bool = .{false} ** NUM_PAGES,
    /// Owns decoded nontransparent overlay runs.
    overlay_spans: ?[]OverlaySpan = null,
    /// Owns decoded packed BGRA overlay pixels, ordered by span.
    overlay_pixels: ?[]u32 = null,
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
    /// Stores unscaled source width in pixels.
    base_w: u32 = 0,
    /// Stores unscaled source height in pixels.
    base_h: u32 = 0,
};

/// Owns the selected display effect.
pub const DisplayEffectState = struct {
    /// Stores the selected display effect.
    active: display_effect.DisplayEffect = .off,
};

/// Identifies the native pixel format of a cached core frame.
pub const RawCoreFormat = enum {
    xrgb8888,
    rgb565,
};

/// Tracks whether a settings preview frame is pending or retained.
pub const RawSnapshotState = enum {
    /// No settings frame is retained or pending.
    empty,
    /// The next valid software frame must be copied.
    requested,
    /// One immutable settings frame is retained.
    ready,
};

/// Owns raw frames and OSD state.
pub const OsdState = struct {
    /// Stores the current OSD level.
    osd_level: u8 = 0,
    /// Counts frames reserved for OSD clearing.
    osd_clear_frames: u32 = 0,
    /// Identifies the OSD whose dismissal reserved cleanup frames.
    osd_clear_type: osd.OsdType = .none,
    /// Stores the last OSD animation frame.
    osd_anim_last_frame: u64 = 0,
    /// Owns the latest raw core frame.
    raw_core_buf: [BUF_SIZE]u8 align(64) = undefined,
    /// Stores raw core width in pixels.
    raw_core_w: u32 = 0,
    /// Stores raw core height in pixels.
    raw_core_h: u32 = 0,
    /// Stores the native raw core pixel format.
    raw_core_format: RawCoreFormat = .xrgb8888,
    /// Stores the packed raw core row stride in bytes.
    raw_core_pitch: usize = 0,
    /// Tracks the lifecycle of the retained settings frame.
    raw_snapshot_state: RawSnapshotState = .empty,
    /// Stores the current disc OSD number.
    disc_osd_disc_num: u8 = 0,
    /// Stores the current brightness OSD level.
    brt_osd_level: u8 = 0,
};

/// Reserves transition state for lifecycle resets.
pub const TransitionState = struct {};

/// Owns framebuffer resources and pages.
pub var framebuffer: FramebufferState = .{};
/// Owns current scaling geometry and lookup tables.
pub var scale: ScaleState = .{};
/// Owns the selected display effect.
pub var effect: DisplayEffectState = .{};
/// Owns current OSD frame and levels.
pub var osd_state: OsdState = .{};
/// Owns transition lifecycle state.
pub var transition: TransitionState = .{};

test "reset clears selected display effect and raw snapshot metadata" {
    const old_active = effect.active;
    const old_raw_core_w = osd_state.raw_core_w;
    const old_raw_core_h = osd_state.raw_core_h;
    const old_raw_core_format = osd_state.raw_core_format;
    const old_raw_core_pitch = osd_state.raw_core_pitch;
    const old_raw_snapshot_state = osd_state.raw_snapshot_state;
    const old_hardware_pages_ready = framebuffer.hardware_pages_ready;
    defer {
        effect.active = old_active;
        osd_state.raw_core_w = old_raw_core_w;
        osd_state.raw_core_h = old_raw_core_h;
        osd_state.raw_core_format = old_raw_core_format;
        osd_state.raw_core_pitch = old_raw_core_pitch;
        osd_state.raw_snapshot_state = old_raw_snapshot_state;
        framebuffer.hardware_pages_ready = old_hardware_pages_ready;
    }

    effect.active = .scanlines;
    osd_state.raw_core_w = 320;
    osd_state.raw_core_h = 240;
    osd_state.raw_core_format = .rgb565;
    osd_state.raw_core_pitch = 640;
    osd_state.raw_snapshot_state = .ready;
    framebuffer.hardware_pages_ready = .{true} ** NUM_PAGES;

    resetState();

    try std.testing.expectEqual(display_effect.DisplayEffect.off, effect.active);
    try std.testing.expectEqual(@as(u32, 0), osd_state.raw_core_w);
    try std.testing.expectEqual(@as(u32, 0), osd_state.raw_core_h);
    try std.testing.expectEqual(RawCoreFormat.xrgb8888, osd_state.raw_core_format);
    try std.testing.expectEqual(@as(usize, 0), osd_state.raw_core_pitch);
    try std.testing.expectEqual(RawSnapshotState.empty, osd_state.raw_snapshot_state);
    try std.testing.expectEqual(.{false} ** NUM_PAGES, framebuffer.hardware_pages_ready);
}

test "reset clears a pending raw snapshot" {
    const old_state = osd_state.raw_snapshot_state;
    defer osd_state.raw_snapshot_state = old_state;

    osd_state.raw_snapshot_state = .requested;
    resetState();

    try std.testing.expectEqual(RawSnapshotState.empty, osd_state.raw_snapshot_state);
}

/// Resets scale, OSD, and screenshot state.
pub fn resetState() void {
    scale.scale_ready = false;
    scale.base_w = 0;
    scale.base_h = 0;
    effect.active = .off;
    osd_state.osd_clear_frames = 0;
    osd_state.osd_clear_type = .none;
    osd_state.osd_level = 0;
    osd_state.brt_osd_level = 0;
    osd_state.disc_osd_disc_num = 0;
    osd_state.raw_core_w = 0;
    osd_state.raw_core_h = 0;
    osd_state.raw_core_format = .xrgb8888;
    osd_state.raw_core_pitch = 0;
    osd_state.raw_snapshot_state = .empty;
    framebuffer.screenshot_buf_valid = false;
    framebuffer.hardware_pages_ready = .{false} ** NUM_PAGES;
}
