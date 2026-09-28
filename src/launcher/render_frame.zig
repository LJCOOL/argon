//! Owns shared frame inputs for renderers.

const std = @import("std");
const z2d = @import("z2d");
const ui = @import("ui");
const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const row_cache_mod = @import("row_cache");
const art_worker = @import("art_worker");
const launcher_transition = @import("launcher_transition");

pub const RowCache = row_cache_mod.RowCache;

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

/// Computes the selection bar top for a fractional absolute row position and scroll offset.
pub fn selectionBarYAt(position: f32, scroll: usize, line_height: u32) f64 {
    const visible_position = position - @as(f32, @floatFromInt(scroll));
    const row_top = 55.0 + @as(f64, visible_position) * @as(f64, @floatFromInt(line_height));
    return row_top + @as(f64, @floatFromInt(line_height / 2)) - 10.0;
}

test "launcher selection bar sits ten pixels above row midpoint" {
    try std.testing.expectEqual(@as(u32, 65), selectionBarY(55, 40));
}

test "launcher selection bar follows a fractional row position" {
    try std.testing.expectApproxEqAbs(@as(f64, 89.0), selectionBarYAt(0.5, 0, 44), 0.001);
}

test "launcher selection bar keeps its viewport row when the list scrolls" {
    try std.testing.expectApproxEqAbs(@as(f64, 111.0), selectionBarYAt(1.0, 0, 44), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 111.0), selectionBarYAt(2.0, 1, 44), 0.001);
}

/// Groups caller surfaces and snapshots.
pub const Frame = struct {
    zctx: *z2d.Context,
    sfc: *z2d.Surface,
    pixels: []u32,
    screen_width: u32,
    line_height: u32,
    art_snap: *const art_mod.ArtCache,
    art_snap_valid: bool,
    fast_mode: bool,
    art_identity: art_worker.ArtIdentity,
    art_snapshot_identity: art_worker.ArtIdentity,
    art_plan: ?*art_frame_plan.Plan = null,
    /// Reuses unselected ROM-list rows as physical foreground layers when available.
    row_cache: ?*row_cache_mod.RowCache = null,
    /// Receives card-overlapping text and other foreground content for layered frames.
    foreground_pixels: ?[]u32 = null,
    /// Carries visual-space launcher layer displacement for the current frame.
    transition: launcher_transition.Offsets = .{},
};

/// Stores the active frame and buffers.
pub var frame: Frame = undefined;
