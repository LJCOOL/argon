//! Mirrors the launcher art frame plan for device tests that cannot load the real `art` module.

/// Matches `art_frame_plan.MAX_LAYER_OPS`.
pub const MAX_LAYER_OPS: usize = 16;

/// Matches `art_frame_plan.Rect`.
pub const Rect = struct { x: i32, y: i32, width: u32, height: u32 };

/// Matches `art_frame_plan.LayerSourceOrientation`.
pub const LayerSourceOrientation = enum { native_order, card_local };

/// Matches `art_frame_plan.LayerPhase`.
pub const LayerPhase = enum { before_foreground, after_foreground };

/// Carries the `art.ArtSource` fields the CPU presenters read.
pub const Source = struct { pixels: []u8, width: u32, height: u32, stride_bytes: u32 };

/// Matches `art_frame_plan.LayerOp`.
pub const LayerOp = struct {
    source: *Source,
    logical_rect: Rect,
    source_orientation: LayerSourceOrientation,
    phase: LayerPhase = .before_foreground,
    opacity: u8 = 255,
    brightness: u8 = 255,
};

/// Matches the `art_frame_plan.Plan` fields and `release`; counts releases.
pub const Plan = struct {
    background: ?*Source = null,
    ops: [MAX_LAYER_OPS]LayerOp = undefined,
    len: u8 = 0,
    valid: bool = true,
    releases: u32 = 0,

    /// Drops the layers and counts the call.
    pub fn release(self: *Plan) void {
        self.background = null;
        self.len = 0;
        self.valid = true;
        self.releases += 1;
    }
};
