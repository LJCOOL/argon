//! Owns the runner's video session state, bound for context-free libretro callbacks.
const std = @import("std");
const device = @import("device");
const fb_mod = @import("fb");
const z2d = @import("z2d");
const osd = @import("osd");
const display_effect = @import("display_effect");
const core_frame = @import("core_frame");
const video_ds = @import("video_ds.zig");

/// Gives the default page count.
pub const NUM_PAGES: u32 = 3;
pub const DEFAULT_PAGES: u32 = 3;
/// Gives one page size in bytes.
pub const BUF_SIZE: usize = device.config.screen_width * device.config.screen_height * device.config.bytes_per_pixel;
/// Identifies a contiguous nontransparent overlay run in framebuffer pixels.
pub const OverlaySpan = struct {
    /// Stores the destination pixel offset.
    dst_offset: u32,
    /// Stores the contiguous run length in pixels.
    len: u32,
    /// Stores the starting pixel offset in the packed overlay pixel array.
    pixels_offset: u32 = 0,
};

/// Owns framebuffer pages and mappings.
pub const FramebufferState = struct {
    /// Stores the open framebuffer descriptor.
    fb_fd: i32 = -1,
    /// Stores the active page count.
    active_pages: u32 = DEFAULT_PAGES,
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
    /// References the module-level ARGB page buffers.
    pixel_bufs: *align(64) [NUM_PAGES][BUF_SIZE]u8 = &pixel_storage,
    /// References the module-level transition source pixels.
    anim_source: *align(64) [BUF_SIZE]u8 = &anim_storage,
    /// References the mapped framebuffer pages.
    mmap_ptr: ?[*]u8 = null,
    /// Stores the mapped framebuffer size.
    mmap_size: usize = 0,
    /// Stores mapped page stride in bytes.
    mmap_page_stride: usize = 0,
    /// Reports whether close unmaps `mmap_ptr`; false for a device's shared screen, which outlives the runner.
    mmap_owned: bool = true,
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

/// Owns scaled geometry and lookup tables.
pub const ScaleState = struct {
    /// Stores the selected viewport mode.
    mode: @import("osd").ScaleMode = .fit,

    /// Stores scaled draw width in pixels.
    scale_draw_w: u32 = 0,
    /// Stores scaled draw height in pixels.
    scale_draw_h: u32 = 0,
    /// Stores horizontal draw offset in pixels.
    scale_x_off: u32 = 0,
    /// Stores vertical draw offset in pixels.
    scale_y_off: u32 = 0,
    /// Stores unclamped scaled width; exceeds draw width only in Overscale.
    full_w: u32 = 0,
    /// Stores unclamped scaled height; exceeds draw height only in Overscale.
    full_h: u32 = 0,
    /// Stores scaled columns cropped from the left edge.
    crop_x: u32 = 0,
    /// Stores scaled rows cropped from the top edge.
    crop_y: u32 = 0,
    /// Maps destination columns to source columns.
    col_lut: [device.config.screen_width]u32 = undefined,
    /// Maps destination rows to source rows.
    row_lut: [device.config.screen_height]u32 = undefined,
    /// Maps panel-order destination columns to sources, for destination-space effects such as the LCD mask.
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
    /// Uses exact pixel replication for Integer and Overscale and Sharp Bilinear for Fit and Stretch.
    pub fn effectiveFilter(self: *const ScaleState) @import("osd").ScalingFilter {
        return switch (self.mode) {
            .integer, .overscale => .nearest,
            .fit, .stretch => .sharp_bilinear,
        };
    }
};

/// Owns the selected display effect.
pub const DisplayEffectState = struct {
    /// Stores the selected display effect.
    active: display_effect.DisplayEffect = .off,
};

/// Returns the effect to draw: Off unless the effective filter is Nearest. The saved choice is unchanged.
pub fn drawnEffect(state: *const State) display_effect.DisplayEffect {
    return if (osd.isIntegerFamily(state.scale.mode)) state.effect.active else .off;
}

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

/// Owns the latest packed core frame used by Save States and autosave screenshots.
pub const SaveStateFrameState = struct {
    /// Stores the allocator that owns the retained pixels.
    allocator: ?std.mem.Allocator = null,
    /// Stores the latest native packed core frame.
    frame: ?core_frame.OwnedFrame = null,
    /// Reports that valid software frames should update the retained frame.
    tracking: bool = false,

    /// Releases retained pixels and stops frame tracking.
    pub fn clear(self: *SaveStateFrameState) void {
        if (self.frame) |*frame| {
            const allocator = self.allocator orelse unreachable;
            frame.deinit(allocator);
        }
        self.frame = null;
        self.allocator = null;
        self.tracking = false;
    }

    /// Starts or continues retaining frames with `allocator` ownership.
    pub fn request(self: *SaveStateFrameState, allocator: std.mem.Allocator) void {
        if (self.allocator == null) self.allocator = allocator;
        self.tracking = true;
    }

    /// Replaces the retained frame while preserving tracking for later frames.
    pub fn capture(self: *SaveStateFrameState, frame: core_frame.OwnedFrame) void {
        if (self.frame) |*old_frame| {
            const allocator = self.allocator orelse unreachable;
            old_frame.deinit(allocator);
        }
        self.frame = frame;
    }

    /// Returns a borrowed view of the retained frame when one is ready.
    pub fn view(self: *const SaveStateFrameState) ?core_frame.FrameView {
        const frame = self.frame orelse return null;
        return frame.view();
    }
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
    /// References the module-level latest raw core frame.
    raw_core_buf: *align(64) [BUF_SIZE]u8 = &raw_core_storage,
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

/// Large fixed pixel buffers stay module-level so the stack-owned `State` stays small.
/// The blit worker also reads pages through raw pointers.
var pixel_storage: [NUM_PAGES][BUF_SIZE]u8 align(64) = undefined;
var anim_storage: [BUF_SIZE]u8 align(64) = undefined;
var raw_core_storage: [BUF_SIZE]u8 align(64) = undefined;

/// Counts successful raw snapshots since the video session reset.
pub const RawCaptureStats = struct {
    /// Counts successful raw snapshots since the video session reset.
    count: u64,
    /// Accumulates nanoseconds spent copying those snapshots.
    total_ns: u64,

    /// Returns a saturating delta between two session snapshots.
    pub fn subtract(after: RawCaptureStats, before: RawCaptureStats) RawCaptureStats {
        return .{
            .count = after.count -| before.count,
            .total_ns = after.total_ns -| before.total_ns,
        };
    }
};

/// Remembers the overlay blend rects computed for one physical viewport.
pub const OverlayRectsCache = struct {
    /// Reports whether `viewport` and `rects` describe the loaded overlay.
    valid: bool = false,
    /// Stores the physical viewport the rects were partitioned around.
    viewport: device.frame_request.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    /// Stores the rects for the loaded overlay.
    rects: device.frame_request.OverlayRects = .{ .rects = undefined, .len = 0 },
};

/// Holds main-thread video session state, reset by `resetState`.
/// The blit worker never reads or writes these fields.
pub const Session = struct {
    requested_ui_scale: ?u8 = null,
    overlay_layer_ready: bool = false,
    overlay_rects_cache: OverlayRectsCache = .{},
    raw_capture_lifetime: RawCaptureStats = .{ .count = 0, .total_ns = 0 },
    settings_background_ready: bool = false,
    idle_warning_active: bool = false,
    /// Core frame rate reported by the loaded core; tags recorded runner segments.
    core_fps: f64 = 60.0,
};

/// Holds per-frame control flags.
/// Only the main thread reads or writes them; the blit worker never touches them.
pub const Flags = struct {
    /// Requests skipping the next video frame.
    skip_frame: bool = false,
    /// Suppresses presentation during fast-forward.
    ff_suppress_present: bool = false,
};

/// Holds frame-timing counters for the performance log.
/// Only the main thread touches them; the blit worker counts separately.
pub const Perf = struct {
    /// Accumulates blit time in nanoseconds.
    blit_ns_total: u64 = 0,
    /// Counts frames included in blit timing.
    blit_frames: u32 = 0,
    /// Accumulates page-pan time in nanoseconds.
    pan_ns_total: u64 = 0,
    /// Counts pages included in pan timing.
    pan_frames: u32 = 0,
    /// Accumulates GPU job time per pan in nanoseconds.
    gpu_ns_total: u64 = 0,
    /// Accumulates page-flip call time in nanoseconds.
    flip_ns_total: u64 = 0,
    /// Accumulates frame lease acquisition time in nanoseconds.
    lease_ns_total: u64 = 0,
    /// Counts leases included in lease timing.
    lease_frames: u32 = 0,
    /// Accumulates scaled output production time in nanoseconds.
    scale_ns_total: u64 = 0,
    /// Counts frames included in scaled output timing.
    scale_frames: u32 = 0,
    /// Enables opt-in callback stage timing.
    blit_stage_timing_enabled: bool = false,
    /// Accumulates raw core frame capture time in nanoseconds.
    raw_capture_ns_total: u64 = 0,
    /// Counts successful raw snapshots in the current performance-log window.
    raw_capture_count: u64 = 0,
    /// Accumulates framebuffer submission time in nanoseconds.
    submission_ns_total: u64 = 0,
};

/// Holds benchmark hashing requests and results; main thread only.
pub const Bench = struct {
    hash_request: ?u2 = null,
    frame_hashes: [3]?u64 = .{ null, null, null },
    hash_cost_ns: u64 = 0,
};

/// Owns every piece of main-thread video state for one game run.
/// The runner owns one instance and binds it for context-free libretro callbacks.
pub const State = struct {
    /// Owns framebuffer resources and pages.
    framebuffer: FramebufferState = .{},
    /// Owns current scaling geometry and lookup tables.
    scale: ScaleState = .{},
    /// Owns the selected display effect.
    effect: DisplayEffectState = .{},
    /// Owns current OSD frame and levels.
    osd_state: OsdState = .{},
    /// Owns the next requested or most recent Save States core frame.
    save_state_frame: SaveStateFrameState = .{},
    /// Owns transition lifecycle state.
    transition: TransitionState = .{},
    /// Owns session caches and flags reset per game.
    session: Session = .{},
    /// Owns per-frame control flags.
    flags: Flags = .{},
    /// Owns frame-timing counters.
    perf: Perf = .{},
    /// Owns native DS presentation state.
    ds: video_ds.DsState = .{},
    /// Owns benchmark checkpoint hashing state.
    bench: Bench = .{},
};

/// Backs `bound` in host tests; production builds never reference it.
pub var test_state: State = .{};

/// Context-free libretro callbacks reach the runner's state through this pointer.
/// Main thread only; the blit worker must use `workerFramebuffer`.
var bound: ?*State = if (@import("builtin").is_test) &test_state else null;

/// Framebuffer view for the blit worker, set by `bind` on the main thread.
/// The runner binds before starting the worker and unbinds after stopping it.
var worker_framebuffer: ?*FramebufferState = if (@import("builtin").is_test) &test_state.framebuffer else null;

/// Returns the framebuffer for blit-worker callbacks; assumes a state is bound.
pub fn workerFramebuffer() *FramebufferState {
    return worker_framebuffer orelse unreachable;
}

/// Routes video entry points to the given state until `unbind`.
pub fn bind(state: *State) void {
    bound = state;
    worker_framebuffer = &state.framebuffer;
}

/// Stops routing video entry points to any state.
pub fn unbind() void {
    bound = null;
    worker_framebuffer = null;
}

/// Returns the bound state, or null for context-free callbacks that must then do nothing.
/// Stores the core frame rate used for recorded runner segments.
pub fn setCoreFps(fps: f64) void {
    const state = tryCurrent() orelse return;
    state.session.core_fps = fps;
}

pub fn tryCurrent() ?*State {
    return bound;
}

/// Returns the bound state; assumes the runner bound one before calling video functions.
pub fn current() *State {
    return bound orelse unreachable;
}

/// Resets scale, OSD, and frame state.
pub fn resetState(state: *State) void {
    state.save_state_frame.clear();
    state.scale.mode = .fit;
    state.scale.scale_ready = false;
    state.scale.base_w = 0;
    state.scale.base_h = 0;
    state.effect.active = .off;
    state.osd_state.osd_clear_frames = 0;
    state.osd_state.osd_clear_type = .none;
    state.osd_state.osd_level = 0;
    state.osd_state.brt_osd_level = 0;
    state.osd_state.disc_osd_disc_num = 0;
    state.osd_state.raw_core_w = 0;
    state.osd_state.raw_core_h = 0;
    state.osd_state.raw_core_format = .xrgb8888;
    state.osd_state.raw_core_pitch = 0;
    state.osd_state.raw_snapshot_state = .empty;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const display_effect = ModuleTestOwner.display_effect;
} else struct {};
