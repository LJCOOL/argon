//! Describes one runner frame in device-neutral terms; each device decides how to compose it.

/// Names a core pixel layout as the core produced it.
pub const PixelFormat = enum { rgb565, xrgb8888 };

/// Places a rectangle in upright logical screen pixels, measured from the top-left corner.
pub const Rect = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
};

/// Describes the fitted viewport in upright logical pixels.
pub const Viewport = struct {
    /// Counts pixels between the left screen edge and the viewport.
    x_offset: u32,
    /// Counts pixels between the top screen edge and the viewport.
    y_offset: u32,
    /// Gives the scaled content width before clipping to the screen.
    draw_width: u32,
    /// Gives the scaled content height before clipping to the screen.
    draw_height: u32,
    /// Gives the visible content width after clipping.
    safe_width: u32,
    /// Gives the visible content height after clipping.
    safe_height: u32,
};

/// Describes ARGB8888 pixels the caller wrote into presenter staging.
pub const StagedImage = struct {
    width: u32,
    height: u32,
    stride_bytes: u32,
};

/// Selects who scales staged core pixels into the viewport.
pub const Staging = enum {
    /// The caller scaled and positioned the pixels; the staged image covers the whole display.
    cpu_scaled,
    /// The caller staged unscaled pixels; the presenter scales them into the viewport.
    device_scaled,
};

/// Selects the display effect a core frame needs and carries its inputs.
pub const Effect = union(enum) {
    /// Presents the frame without a display effect.
    none,
    /// Darkens scanline gaps with one coverage entry per visible row.
    crt: Crt,
    /// Overlays an LCD grid aligned to source pixel groups.
    lcd: Lcd,

    /// Carries CRT beam coverage.
    pub const Crt = struct {
        /// Lists coverage for each visible row from the top of the viewport.
        beam_coverage: []const u8,
    };

    /// Carries the source mapping the LCD grid follows.
    pub const Lcd = struct {
        /// Lists the source column behind each visible column in the caller's sampling order.
        source_columns: []const u32,
        /// Lists the source row behind each visible row in the caller's sampling order.
        source_rows: []const u32,
    };
};

/// Describes one emulated frame whose pixels the caller staged.
pub const CoreFrame = struct {
    /// Gives the core frame width in pixels.
    source_width: u32,
    /// Gives the core frame height in pixels.
    source_height: u32,
    /// Names the core pixel layout before staging.
    source_format: PixelFormat,
    /// Describes the staged ARGB8888 pixels.
    staged: StagedImage,
    /// Selects how the staged pixels map onto the viewport.
    staging: Staging,
    /// Places the content on screen.
    viewport: Viewport,
    /// Selects the display effect.
    effect: Effect,
};

/// Describes two stacked staged screens presented together.
pub const DualScreen = struct {
    /// Places the main screen on the display.
    placement: Rect,
    /// Describes one staged screen; the second screen is staged immediately after the first.
    screen: StagedImage,
    /// Makes the second staged screen the main screen.
    swapped: bool,
    /// Shows the other screen as a half-size translucent inset.
    inset: bool,
    /// Reports that the placement covers the whole display and needs no clear.
    full_display: bool,
};

/// Selects what a frame shows beneath its layers.
pub const Content = union(enum) {
    /// Shows one emulated core frame.
    core: CoreFrame,
    /// Shows one complete display-native image copied into staging unchanged.
    display_image,
    /// Shows two staged screens.
    dual_screen: DualScreen,
};

/// Lists non-overlapping upright-physical rects that together cover every visible overlay pixel.
pub const OverlayRects = struct {
    /// Stores the rects; only the first len entries are valid.
    rects: [5]Rect,
    /// Counts the leading valid entries of rects.
    len: u8,
};

/// Describes one frame for a presenter without addresses or composition details.
pub const FrameRequest = struct {
    /// Selects the frame content.
    content: Content,
    /// Names the display page the frame will be presented into.
    page: u32 = 0,
    /// Blends the overlay layer over these rects, or omits the overlay when null.
    overlay: ?OverlayRects = null,
    /// Places the visible OSD tile when one is shown.
    osd: ?Rect = null,
    /// Places the fast-forward badge when one is shown.
    badge: ?Rect = null,
};

/// Describes how a worker thread submits a prepared frame and releases it afterwards.
pub const Submission = struct {
    /// Presents the frame; returns zero on success.
    run: *const fn (context: *anyopaque, token: u64) callconv(.c) i32,
    /// Passes the device-defined destination through to `run` unchanged.
    token: u64,
    /// Identifies the prepared frame for `run` and `complete`.
    context: *anyopaque,
    /// Releases the frame once the worker is done with it.
    complete: *const fn (context: *anyopaque) callconv(.c) void,
};
