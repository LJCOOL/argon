//! Defines the frame records every presenter shares, so the launcher and runner see one type on every device.
//! Build scripts add this file as the named module `presenter_types`: presenters in several modules use it.

const z2d = @import("z2d");

/// Carries the frame timestamps and screen identity associated with a lease.
pub const SubmitInfo = struct {
    /// Gives the start time of the rendered frame.
    frame_start_ns: i64,
    /// Gives the time spent waiting for a writable presenter slot.
    acquire_wait_ns: u64,
    /// Gives the time at which CPU rendering finished.
    render_done_ns: i64,
    /// Identifies the screen that produced the frame, when known.
    screen_kind: ?[]const u8,
};

/// Gives the writable surfaces for one launcher frame.
pub const Lease = struct {
    /// Identifies the owned slot.
    slot: u1,
    /// Points to the full-screen z2d surface for the slot.
    surface: *z2d.Surface,
    /// Points to the surface pixels as 32-bit words.
    pixels: []u32,
    /// Gives the surface's display-memory address or id; zero for heap surfaces.
    source_padd: u64,
    /// Points to the transparent, premultiplied foreground surface for the slot.
    foreground_surface: *z2d.Surface,
    /// Points to the foreground pixels as 32-bit words.
    foreground_pixels: []u32,
    /// Gives the foreground's display-memory address or id; zero for heap surfaces.
    foreground_padd: u64,
};

/// Records the timestamps of one presented launcher frame.
pub const Completion = struct {
    /// Gives the start time of the rendered frame.
    frame_start_ns: i64,
    /// Identifies the screen that produced the frame, when known.
    screen_kind: ?[]const u8,
    /// Gives the time spent waiting for a writable presenter slot.
    acquire_wait_ns: u64,
    /// Gives CPU render duration.
    render_ns: u64,
    /// Gives the time spent submitting hardware work, or composing on the CPU.
    hardware_submit_ns: u64,
    /// Gives the hardware fence wait; zero without a fence.
    fence_ns: u64,
    /// Gives the page-pan or layer-set duration; zero when it is part of submission.
    pan_ns: u64,
    /// Gives the timestamp after the frame reached the screen.
    frame_end_ns: i64,
};

/// Reports launcher frames that were coalesced or failed.
pub const Counters = struct {
    /// Counts pending frames replaced by newer ones.
    coalesced: u32 = 0,
    /// Counts frames that could not be presented.
    failed: u32 = 0,
};

/// Names a retained runner composition layer.
pub const Layer = enum { overlay, osd, badge };

/// Reports how a runner frame's presentation attempt ended.
pub const Status = enum {
    /// The frame reached the display.
    presented,
    /// The display cannot take the frame, so the caller should present in software.
    unavailable,
    /// The frame was accepted but could not be shown.
    failed,
};

/// Describes the framebuffer the runner set up.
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
