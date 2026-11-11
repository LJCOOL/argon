//! Owns shared frame inputs for renderers.

const z2d = @import("z2d");
const ui = @import("ui");
const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const art_worker = @import("art_worker");
const launcher_transition = @import("launcher_transition");
/// Exposes the shared layout contract used by launcher renderers.
pub const Layout = @import("ui_layout");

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

/// Physical launcher dimensions derived from one integer UI scale.
pub const LauncherMetrics = struct {
    row_pitch: u32,
    body_font: u32,
    breadcrumb_font: u32,
    footer_font: u32,
    /// Gives the breadcrumb's top edge so its caps centre on the battery icon.
    breadcrumb_top: f64,
    font_ascent_offset: f64,
    list_top: u32,
    list_capacity: usize,
    bar_margin_x: f64,
    bar_radius: f64,
    bar_midpoint_offset: f64,
    clip_left: f64,
    clip_right: f64,
    /// Gives the list panel's right edge beside vertical Cover Flow art.
    vertical_list_right: f64,
    header_travel: f64,
    footer_travel: f64,
    footer_top: u32,

    /// Derives physical dimensions and list capacity from the selected layout scale.
    pub fn init(layout: Layout) LauncherMetrics {
        const scale = @as(u32, layout.scale);
        const list_top = layout.origin_y + 43 * scale / 2;
        const footer_top = layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height);
        const row_pitch = layout.px(Layout.row_pitch);
        const available = footer_top - @min(footer_top, list_top + 4 * scale / 2);
        const clip_left: f64 = @floatFromInt(layout.origin_x);
        const clip_right: f64 = @floatFromInt(layout.origin_x + layout.px(layout.viewport_width));
        return .{
            .row_pitch = row_pitch,
            .body_font = layout.px(Layout.body_font),
            .breadcrumb_font = layout.px(18),
            .footer_font = layout.px(14),
            .breadcrumb_top = @floatFromInt(layout.origin_y + scale / 2),
            .font_ascent_offset = @floatFromInt(layout.px(6)),
            .list_top = list_top,
            .list_capacity = @intCast(available / row_pitch),
            .bar_margin_x = @floatFromInt(layout.px(4)),
            .bar_radius = @floatFromInt(layout.px(4)),
            .bar_midpoint_offset = @floatFromInt(layout.px(5)),
            .clip_left = clip_left,
            .clip_right = clip_right,
            .vertical_list_right = clip_left + (clip_right - clip_left) * 3.0 / 5.0 - @as(f64, @floatFromInt(layout.px(8))),
            .header_travel = @floatFromInt(layout.px(25)),
            .footer_travel = @floatFromInt(layout.px(28)),
            .footer_top = footer_top,
        };
    }

    /// Returns the physical top coordinate for a visible row.
    pub fn rowTop(self: LauncherMetrics, visible: usize) u32 {
        return self.list_top + @as(u32, @intCast(visible)) * self.row_pitch;
    }

    /// Returns the selection bar position relative to the current scroll offset.
    pub fn selectionBarYAt(self: LauncherMetrics, position: f32, scroll: usize) f64 {
        const visible_position = position - @as(f32, @floatFromInt(scroll));
        return @as(f64, @floatFromInt(self.list_top)) +
            @as(f64, visible_position) * @as(f64, @floatFromInt(self.row_pitch)) +
            @as(f64, @floatFromInt(self.row_pitch / 2)) - self.bar_midpoint_offset;
    }
};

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

/// Groups caller surfaces and snapshots.
pub const Frame = struct {
    layout: Layout,
    metrics: LauncherMetrics,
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
    /// Receives card-overlapping text and other foreground content for layered frames.
    foreground_pixels: ?[]u32 = null,
    /// Receives vector content alongside foreground text when hardware artwork uses a cached background.
    foreground_zctx: ?*z2d.Context = null,
    /// Carries visual-space launcher layer displacement for the current frame.
    transition: launcher_transition.Offsets = .{},
};

/// Stores the active frame and buffers.
pub var frame: Frame = undefined;
