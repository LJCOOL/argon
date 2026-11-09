//! Renders ROM-browser state into launcher frame.

const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const screen_mod = @import("screen");

const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const marquee = @import("marquee");
const coverflow_mod = @import("coverflow");
const ui = @import("ui");
const list_rows = @import("list_rows");
const z2d = @import("z2d");

const Ctx = ctx_mod.Ctx;

const RomBrowseState = @FieldType(screen_mod.Screen, "rom_browse");

const HORIZONTAL_MAX_DOTS: usize = 15;
const HORIZONTAL_TEXT_MARGIN: f64 = 16.0;

fn renderHorizontalMetadata(ctx: *const Ctx, state: *const RomBrowseState, zctx: *z2d.Context, pixels: []u32, transition_x: f64, transition_y: f64) !void {
    const f = &frame_mod.frame;
    // Fade with the covers and dots on game launch and exit.
    const opacity = f.transition.coverflow_opacity;
    if (opacity == 0) return;
    const selected = @min(state.selected, state.roms.len - 1);
    const title = state.roms[selected].display_name;
    const title_atlas = atlas.getAtlas(.regular, f.metrics.body_font);
    const title_width = @as(f64, atlas.measureText(title_atlas, title));
    const pill = horizontalTitlePill(f.layout, f.metrics, title_width);
    const radius = f.metrics.bar_radius;
    // Drawn as the list's selected row so the title stays legible over any background.
    const fill = list_rows.selectionFill(ctx.theme);
    // Same shape as widgets.drawSelectedRow, premultiplied so the faded fill blends.
    const fill_alpha: u8 = @intCast(@as(u32, @as(u8, @truncate(fill >> 24))) * opacity / 255);
    try ui.roundedRectClipped(zctx, pill.x + transition_x, pill.y + transition_y, pill.width, pill.height, radius, ui.withAlpha(ui.argbFromU32(fill), fill_alpha), .fill, 0.0);
    const title_offset = marquee.computeMarqueeOffsetScaled(title_width, pill.width - 2.0 * radius, ctx.marquee_start_ns, screen_mod.getMonotonicNs(), f.layout.scale);
    atlas.drawTextClippedOpacity(
        title_atlas,
        pixels,
        f.screen_width,
        title,
        @floatCast(pill.text_x + transition_x - title_offset),
        pill.text_y + @as(f32, @floatCast(transition_y)),
        list_rows.rowColour(ctx.theme, true),
        @floatCast(pill.x + radius + transition_x),
        @floatCast(pill.x + pill.width - radius + transition_x),
        opacity,
    );
}

/// Places a snug, centred selected-row pill around the title, capped to the text margins.
fn horizontalTitlePill(layout: frame_mod.Layout, metrics: frame_mod.LauncherMetrics, title_width: f64) struct { x: f64, y: f64, width: f64, height: f64, text_x: f64, text_y: f32 } {
    const geometry = horizontalMetadataGeometry(layout);
    const radius = metrics.bar_radius;
    const width = @min(title_width + 2.0 * radius, geometry.clip_right - geometry.clip_left);
    const x = (geometry.clip_left + geometry.clip_right - width) / 2.0;
    // Mirrors a list row: text sits at row_top + font_ascent_offset, the bar at selectionBarYAt.
    const row_top = @as(f64, geometry.baseline_y) - metrics.font_ascent_offset;
    return .{
        .x = x,
        .y = row_top + @as(f64, @floatFromInt(metrics.row_pitch / 2)) - metrics.bar_midpoint_offset,
        .width = width,
        .height = @floatFromInt(metrics.row_pitch),
        .text_x = x + radius,
        .text_y = geometry.baseline_y,
    };
}

fn horizontalDotsGeometry(layout: frame_mod.Layout) struct { center_x: f64, cy: f64, spacing: f64, radius: f64, window: usize } {
    const viewport_w = layout.px(layout.viewport_width);
    const spacing = layout.px(14);
    const footer_top = layout.origin_y + layout.px(layout.viewport_height - frame_mod.Layout.footer_height);
    return .{
        .center_x = @as(f64, @floatFromInt(layout.origin_x)) + @as(f64, @floatFromInt(viewport_w)) / 2.0,
        // Anchored to the footer so the title can move without crowding the dots.
        .cy = @floatFromInt(footer_top - layout.px(6)),
        .spacing = @floatFromInt(spacing),
        .radius = @floatFromInt(layout.px(3)),
        .window = @min(HORIZONTAL_MAX_DOTS, (viewport_w / spacing) -| 2),
    };
}

fn renderHorizontalDots(ctx: *const Ctx, state: *const RomBrowseState, zctx: *z2d.Context, transition_x: f64, transition_y: f64) !void {
    const f = &frame_mod.frame;
    const geometry = horizontalDotsGeometry(f.layout);
    const position = ctx.current_pos;
    const row = widgets.pageDotsLayout(geometry.center_x + transition_x, position, state.roms.len, geometry.window, geometry.spacing, geometry.radius);
    // Fade with the title and covers on game launch and exit.
    const opacity = f.transition.coverflow_opacity;
    if (opacity == 0) return;
    const dot_color = withOpacity(ctx.theme.foreground, 0x50, opacity);
    const active_color = withOpacity(ctx.theme.accent, 0xff, opacity);
    try widgets.drawPageDots(zctx, geometry.cy + transition_y, row, widgets.pageDotHighlightX(row, row.start, position), geometry.radius, dot_color, active_color);
}

/// Replaces a colour's alpha with `alpha` scaled by the transition `opacity`.
fn withOpacity(color: u32, alpha: u8, opacity: u8) u32 {
    const scaled: u32 = @as(u32, alpha) * opacity / 255;
    return (color & 0x00ffffff) | (scaled << 24);
}

fn horizontalMetadataGeometry(layout: frame_mod.Layout) struct { baseline_y: f32, clip_left: f64, clip_right: f64 } {
    const scale = @as(f64, @floatFromInt(layout.scale)) / 2.0;
    const viewport_left = @as(f64, @floatFromInt(layout.origin_x));
    const viewport_right = viewport_left + @as(f64, @floatFromInt(layout.px(layout.viewport_width)));
    return .{
        .baseline_y = @floatFromInt(coverflow_mod.horizontalTitleTop(layout)),
        .clip_left = viewport_left + HORIZONTAL_TEXT_MARGIN * scale,
        .clip_right = viewport_right - HORIZONTAL_TEXT_MARGIN * scale,
    };
}

/// Consumes ROM-browser payload, writes list and optional art through caller-owned launcher frame, and fills absent background pixels.
pub fn render(ctx: *Ctx, payload: *RomBrowseState) !void {
    const f = &frame_mod.frame;
    const state = payload;
    switch (ctx.view_mode) {
        .horizontal_coverflow => {
            if (state.roms.len > 0) {
                const coverflow_pos: f32 = ctx.current_pos;
                const art_cache = if (f.art_snap_valid) f.art_snap else null;
                if (f.art_plan == null) {
                    coverflow_mod.renderHorizontalCoverflow(
                        f.sfc,
                        f.layout,
                        state.roms,
                        coverflow_pos,
                        state.selected,
                        art_cache,
                        f.transition.list_x,
                        f.transition.coverflow_y,
                        f.transition.coverflow_opacity,
                    );
                }
                const metadata_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
                const metadata_zctx = if (f.art_plan != null) f.foreground_zctx orelse f.zctx else f.zctx;
                try renderHorizontalMetadata(ctx, state, metadata_zctx, metadata_pixels, f.transition.list_x, f.transition.coverflow_y);
                try renderHorizontalDots(ctx, state, metadata_zctx, f.transition.list_x, f.transition.coverflow_y);
            }
            return;
        },
        .list, .vertical_coverflow => {},
    }

    if (ctx.view_mode == .vertical_coverflow and f.art_plan == null) {
        coverflow_mod.renderVerticalCoverflow(f.sfc, f.layout, state.roms, ctx.cover_transition.cards, if (f.art_snap_valid) f.art_snap else null, f.transition.coverflow_opacity);
    }
    const list_zctx = if (f.art_plan != null) f.foreground_zctx orelse f.zctx else f.zctx;
    const list_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
    const list_right = if (ctx.view_mode == .vertical_coverflow)
        f.metrics.vertical_list_right
    else
        f.metrics.clip_right - list_rows.scrollGutter(ctx, state.roms.len);
    const list_x = f.transition.list_x;
    const scroll_position: f32 = if (ctx.animating) ctx.current_scroll else @floatFromInt(state.scroll);
    const capacity = @min(ctx.max_visible, f.metrics.list_capacity);
    const clip_top: f64 = @floatFromInt(f.metrics.list_top);
    const clip_bottom = clip_top + @as(f64, @floatFromInt(capacity * f.metrics.row_pitch)) + f.metrics.bar_midpoint_offset;
    const panel_width = list_right - f.metrics.clip_left;
    // Beside vertical Cover Flow, unselected names run to `list_right`, so the bar does too.
    const bar_right_margin: f64 = if (ctx.view_mode == .vertical_coverflow) 0.0 else f.metrics.bar_margin_x;
    if (state.selected < state.roms.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(state.selected);
        const bar_y = f.metrics.selectionBarYAt(selection_position - scroll_position, 0);
        const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
        try widgets.drawSelectedRow(list_zctx, f.metrics.clip_left + f.metrics.bar_margin_x + list_x, bar_y, panel_width - f.metrics.bar_margin_x - bar_right_margin, bar_h, f.metrics.bar_radius, list_rows.selectionFill(ctx.theme));
    }

    var idx: usize = @intFromFloat(@max(0, @floor(scroll_position)));
    const end: usize = @min(state.roms.len, @as(usize, @intFromFloat(@ceil(scroll_position))) + capacity);
    while (idx < end) : (idx += 1) {
        const entry = state.roms[idx];
        const y = clip_top + (@as(f64, @floatFromInt(idx)) - scroll_position) * @as(f64, @floatFromInt(f.metrics.row_pitch));
        const is_sel = idx == state.selected;

        const atl = atlas.getAtlas(.regular, @as(f64, @floatFromInt(f.metrics.body_font)));
        const marquee_offset: f64 = if (is_sel) blk: {
            const tw = atlas.measureText(atl, entry.display_name);
            break :blk marquee.computeMarqueeOffsetScaled(tw, panel_width - f.metrics.bar_margin_x - bar_right_margin - 2.0 * f.metrics.bar_radius, ctx.marquee_start_ns, screen_mod.getMonotonicNs(), f.layout.scale);
        } else 0.0;

        const text_inset = if (is_sel) f.metrics.bar_margin_x + f.metrics.bar_radius else 0.0;
        const text_inset_right = if (is_sel) bar_right_margin + f.metrics.bar_radius else 0.0;
        const fg = list_rows.rowColour(ctx.theme, is_sel);
        atlas.drawTextClippedRect(atl, list_pixels, f.screen_width, entry.display_name, @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius - marquee_offset + list_x), @floatCast(y + f.metrics.font_ascent_offset), fg, @floatCast(f.metrics.clip_left + text_inset + list_x), @floatCast(list_right - text_inset_right + list_x), @floatCast(clip_top), @floatCast(clip_bottom));
    }
    try list_rows.drawScrollIndicator(ctx, list_zctx, state.scroll, state.roms.len, f.metrics.clip_right);
}

/// Builds the artwork plan for the active ROM-browse coverflow mode.
pub fn buildArtPlan(ctx: *Ctx, payload: *RomBrowseState, plan: *art_frame_plan.Plan) bool {
    const f = &frame_mod.frame;
    if (payload.roms.len == 0 or !f.art_snap_valid) return false;
    const coverflow_pos: f32 = ctx.current_pos;
    const built = switch (ctx.view_mode) {
        .horizontal_coverflow => coverflow_mod.buildHorizontalCardPlan(
            payload.roms,
            f.layout,
            coverflow_pos,
            payload.selected,
            f.art_snap,
            f.transition.list_x,
            f.transition.coverflow_y,
            plan,
        ),
        .vertical_coverflow => coverflow_mod.buildVerticalCardPlan(payload.roms, f.layout, ctx.cover_transition.cards, f.art_snap, plan),
        .list => false,
    };
    if (built) for (plan.ops[0..plan.len]) |*op| {
        op.opacity = @intFromFloat(@round(@as(f32, @floatFromInt(op.opacity)) * @as(f32, @floatFromInt(f.transition.coverflow_opacity)) / 255.0));
    };
    return built;
}

/// Renders ROM-browser breadcrumb from recents, console, or ROM state into caller-owned frame pixels.
pub fn renderRomBrowseBreadcrumb(ctx: *Ctx, payload: *RomBrowseState) !void {
    const f = &frame_mod.frame;
    const state = payload;

    const bread_text_gl = if (state.is_recents)
        "RECENTS"
    else if (state.consoles.len > 0)
        state.consoles[state.console_selected].system.tag
    else if (state.roms.len > 0)
        state.roms[state.selected].system.tag
    else
        "";
    const breadcrumb_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
    atlas.drawText(atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font)), breadcrumb_pixels, f.screen_width, bread_text_gl, @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y)) + f.transition.header_y), ctx.theme.foreground);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Ctx = ModuleTestOwner.Ctx;
    /// Provides the original declaration for regression tests.
    pub const art_frame_plan = ModuleTestOwner.art_frame_plan;
    /// Provides the original declaration for regression tests.
    pub const art_mod = ModuleTestOwner.art_mod;
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const frame_mod = ModuleTestOwner.frame_mod;
    /// Provides the original declaration for regression tests.
    pub const horizontalMetadataGeometry = ModuleTestOwner.horizontalMetadataGeometry;
    /// Provides the original declaration for regression tests.
    pub const horizontalDotsGeometry = ModuleTestOwner.horizontalDotsGeometry;
    /// Provides the original declaration for regression tests.
    pub const renderHorizontalMetadata = ModuleTestOwner.renderHorizontalMetadata;
    /// Provides the original declaration for regression tests.
    pub const horizontalTitlePill = ModuleTestOwner.horizontalTitlePill;
    /// Provides the original declaration for regression tests.
    pub const ui = ModuleTestOwner.ui;
    /// Provides the original declaration for regression tests.
    pub const coverflow_mod = ModuleTestOwner.coverflow_mod;
} else struct {};
