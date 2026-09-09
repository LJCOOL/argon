//! Owns shared frame inputs for renderers.

const std = @import("std");
const z2d = @import("z2d");
const ui = @import("ui");
const art_mod = @import("art");
const screenshot_cache_mod = @import("screenshot_cache");
const art_worker = @import("art_worker");
const launcher_transition = @import("launcher_transition");

/// Gives launcher font size in pixels.
pub const FONT_SIZE: f32 = 32.0;
/// Gives font ascent adjustment in pixels.
pub const FONT_ASCENT_OFFSET: f64 = 12.0;
/// Gives horizontal bar margin in pixels.
pub const BAR_MARGIN_X: f64 = 8.0;
/// Reuses the shared bar radius.
pub const BAR_RADIUS: f64 = ui.BAR_RADIUS;
/// Sets the vertical pitch for launcher row-based lists in pixels.
pub const LIST_PITCH: u32 = 44;

test "launcher list pitch uses the shared 44 pixel contract" {
    try std.testing.expectEqual(@as(u32, 44), LIST_PITCH);
}

/// Computes the top edge of a selected launcher row bar.
pub fn selectionBarY(row_y: u32, line_height: u32) u32 {
    return row_y + line_height / 2 - 10;
}

test "launcher selection bar sits ten pixels above row midpoint" {
    try std.testing.expectEqual(@as(u32, 65), selectionBarY(55, 40));
}

/// Groups caller surfaces and snapshots.
pub const Frame = struct {
    zctx: *z2d.Context,
    sfc: *z2d.Surface,
    pixels: []u32,
    screen_width: u32,
    line_height: u32,
    art_snap: *const art_mod.ArtCache,
    ss_snap: *const screenshot_cache_mod.ScreenshotCache,
    art_snap_valid: bool,
    ss_snap_valid: bool,
    ss_caller_tag: []const u8,
    ss_caller_stem: []const u8,
    fast_mode: bool,
    /// Allows placeholders during post-scroll artwork loading.
    art_settle_grace: bool,
    art_identity: art_worker.ArtIdentity,
    ss_identity: screenshot_cache_mod.ScreenshotIdentity,
    art_snapshot_identity: art_worker.ArtIdentity,
    ss_snapshot_identity: screenshot_cache_mod.ScreenshotIdentity,
    /// Carries visual-space launcher layer displacement for the current frame.
    transition: launcher_transition.Offsets = .{},
};

/// Stores the active frame and buffers.
pub var frame: Frame = undefined;
