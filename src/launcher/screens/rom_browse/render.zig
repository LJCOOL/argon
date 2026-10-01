//! Renders ROM-browser state into launcher frame.

const std = @import("std");

const art_mod = @import("art");
const art_frame_plan = @import("art_frame_plan");
const row_cache = @import("row_cache");
const device = @import("device");
const screen_mod = @import("screen");

const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("render_frame");
const marquee = @import("marquee");
const coverflow_mod = @import("coverflow");
const ui = @import("ui");

const Ctx = ctx_mod.Ctx;

const RomBrowseState = @FieldType(screen_mod.Screen, "rom_browse");

fn selectedRowFill(theme: anytype) u32 {
    return theme.accent;
}

fn selectedRowTextColour(theme: anytype) u32 {
    return ui.accentTextColour(theme.accent, theme.background, theme.foreground);
}

fn canAppendRowLayer(plan: *const art_frame_plan.Plan, source: *art_mod.ArtSource) bool {
    return plan.valid and plan.len < art_frame_plan.MAX_LAYER_OPS and source.physicalAddress() != null;
}

fn appendRowLayer(plan: *art_frame_plan.Plan, source: *art_mod.ArtSource, y: u32, width: u32, height: u32) bool {
    if (!canAppendRowLayer(plan, source)) return false;
    return plan.append(.{
        .source = source,
        .logical_rect = .{ .x = 0, .y = @intCast(y), .width = width, .height = height },
        .source_orientation = .card_local,
    });
}

const HORIZONTAL_TITLE_Y: f32 = 450.0;
const HORIZONTAL_TEXT_MARGIN: f64 = 16.0;

fn renderHorizontalMetadata(ctx: *const Ctx, state: *const RomBrowseState, pixels: []u32, transition_x: f64, transition_y: f64) void {
    const f = &frame_mod.frame;
    const selected = @min(state.selected, state.roms.len - 1);
    const geometry = horizontalMetadataGeometry(f.layout);
    const title_atlas = atlas.getAtlas(.bold, geometry.font_size);
    const title_width = @as(f64, atlas.measureText(title_atlas, state.roms[selected].display_name));
    const title_viewport = geometry.clip_right - geometry.clip_left;
    const title_offset = marquee.computeMarqueeOffsetScaled(title_width, title_viewport, ctx.marquee_start_ns, screen_mod.getMonotonicNs(), f.layout.scale);
    const title_x = (geometry.clip_left + geometry.clip_right - title_width) / 2.0 + transition_x - title_offset;
    atlas.drawTextClipped(
        title_atlas,
        pixels,
        f.screen_width,
        state.roms[selected].display_name,
        @floatCast(title_x),
        geometry.baseline_y + @as(f32, @floatCast(transition_y)),
        ctx.theme.foreground,
        @floatCast(geometry.clip_left + transition_x),
        @floatCast(geometry.clip_right + transition_x),
    );
}

fn horizontalMetadataGeometry(layout: frame_mod.Layout) struct { baseline_y: f32, clip_left: f64, clip_right: f64, font_size: f64 } {
    const scale = @as(f64, @floatFromInt(layout.scale)) / 2.0;
    const viewport_left = @as(f64, @floatFromInt(layout.origin_x));
    const viewport_right = viewport_left + @as(f64, @floatFromInt(layout.px(layout.viewport_width)));
    return .{
        .baseline_y = @floatCast(@as(f64, @floatFromInt(layout.origin_y)) + (HORIZONTAL_TITLE_Y + 12.0) * scale),
        .clip_left = viewport_left + HORIZONTAL_TEXT_MARGIN * scale,
        .clip_right = viewport_right - HORIZONTAL_TEXT_MARGIN * scale,
        .font_size = 32.0 * scale,
    };
}

/// Consumes ROM-browser payload, writes list and optional art through caller-owned launcher frame, and fills absent background pixels.
pub fn render(ctx: *Ctx, payload: *RomBrowseState) !void {
    const f = &frame_mod.frame;
    const state = payload;
    switch (ctx.view_mode) {
        .horizontal_coverflow => {
            if (state.roms.len > 0) {
                const coverflow_pos: f32 = if (f.fast_mode) @floatFromInt(state.selected) else ctx.current_pos;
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
                    );
                }
                const metadata_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
                renderHorizontalMetadata(ctx, state, metadata_pixels, f.transition.list_x, f.transition.coverflow_y);
            }
            return;
        },
        .list => {},
    }

    const list_x = f.transition.list_x;
    const scroll_position: f32 = if (ctx.animating) ctx.current_scroll else @floatFromInt(state.scroll);
    const capacity = @min(ctx.max_visible, f.metrics.list_capacity);
    const clip_top: f64 = @floatFromInt(f.metrics.list_top);
    const clip_bottom = clip_top + @as(f64, @floatFromInt(capacity * f.metrics.row_pitch)) + f.metrics.bar_midpoint_offset;
    const panel_width = f.metrics.clip_right - f.metrics.clip_left;
    if (state.selected < state.roms.len) {
        const selection_position: f32 = if (ctx.animating) ctx.current_pos else @floatFromInt(state.selected);
        const bar_y = f.metrics.selectionBarYAt(selection_position - scroll_position, 0);
        const bar_h: f64 = @as(f64, @floatFromInt(f.metrics.row_pitch));
        try widgets.drawSelectedRow(f.zctx, f.metrics.clip_left + f.metrics.bar_margin_x + list_x, bar_y, panel_width - 2.0 * f.metrics.bar_margin_x, bar_h, f.metrics.bar_radius, selectedRowFill(ctx.theme));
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
            break :blk marquee.computeMarqueeOffsetScaled(tw, panel_width - 2.0 * (f.metrics.bar_margin_x + f.metrics.bar_radius), ctx.marquee_start_ns, screen_mod.getMonotonicNs(), f.layout.scale);
        } else 0.0;

        const fg = if (is_sel) selectedRowTextColour(ctx.theme) else ctx.theme.foreground;
        var cached_row = false;
        if (y == @floor(y) and y >= clip_top and y + @as(f64, @floatFromInt(f.metrics.row_pitch)) <= clip_bottom and !is_sel and f.layout.scale == 2 and f.metrics.clip_left == 0 and f.metrics.row_pitch == frame_mod.LIST_PITCH and list_x == 0) {
            if (f.row_cache) |cache| {
                if (f.art_plan) |plan| {
                    const clip_width: u32 = @intFromFloat(panel_width);
                    const render_inputs: row_cache.RenderInputs = .{
                        .foreground = fg,
                        .width = f.screen_width,
                        .height = f.metrics.row_pitch,
                        .clip_left = 0,
                        .clip_right = clip_width,
                        .origin_x = @intFromFloat(f.metrics.bar_margin_x + f.metrics.bar_radius),
                        .origin_y = @intFromFloat(f.metrics.font_ascent_offset),
                        .selected = false,
                        .font_style = .regular,
                        .font_size = @intCast(f.metrics.body_font),
                    };
                    if (row_cache.Key.make(entry.display_name, render_inputs)) |key| {
                        switch (cache.lookup(key)) {
                            .hit => |source| {
                                cached_row = appendRowLayer(plan, source, @intFromFloat(y), f.screen_width, f.metrics.row_pitch);
                            },
                            .render => |cache_entry| {
                                const source = cache_entry.source;
                                if (canAppendRowLayer(plan, source)) {
                                    const source_bytes: []align(@alignOf(u32)) u8 = @alignCast(source.pixels);
                                    const source_pixels = std.mem.bytesAsSlice(u32, source_bytes);
                                    @memset(source_pixels, 0);
                                    atlas.drawTextClipped(
                                        atl,
                                        source_pixels,
                                        source.width,
                                        entry.display_name,
                                        @floatFromInt(render_inputs.origin_x),
                                        @floatFromInt(render_inputs.origin_y),
                                        fg,
                                        @floatFromInt(render_inputs.clip_left),
                                        @floatFromInt(render_inputs.clip_right),
                                    );
                                    cache.commit(cache_entry, key);
                                    cached_row = appendRowLayer(plan, source, @intFromFloat(y), f.screen_width, f.metrics.row_pitch);
                                }
                            },
                            .unavailable => {},
                        }
                    }
                }
            }
        }
        if (!cached_row) {
            atlas.drawTextClippedRect(atl, f.pixels, f.screen_width, entry.display_name, @floatCast(f.metrics.clip_left + f.metrics.bar_margin_x + f.metrics.bar_radius - marquee_offset + list_x), @floatCast(y + f.metrics.font_ascent_offset), fg, @floatCast(f.metrics.clip_left + list_x), @floatCast(f.metrics.clip_right + list_x), @floatCast(clip_top), @floatCast(clip_bottom));
        }
    }
}

/// Builds the artwork plan for the active ROM-browse coverflow mode.
pub fn buildArtPlan(ctx: *Ctx, payload: *RomBrowseState, plan: *art_frame_plan.Plan) bool {
    const f = &frame_mod.frame;
    if (payload.roms.len == 0 or !f.art_snap_valid) return false;
    const coverflow_pos: f32 = if (f.fast_mode) @floatFromInt(payload.selected) else ctx.current_pos;
    return switch (ctx.view_mode) {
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
        .list => false,
    };
}

/// Renders ROM-browser breadcrumb from recents, console, or ROM state into caller-owned frame pixels.
pub fn renderRomBrowseBreadcrumb(ctx: *Ctx, payload: *RomBrowseState) !void {
    const f = &frame_mod.frame;
    const state = payload;

    var bread_buf: [64]u8 = undefined;
    const bread_text_gl = if (state.is_recents)
        std.fmt.bufPrint(&bread_buf, "{s} - RECENTS", .{device.config.device_display_name}) catch "MINI FLIP - RECENTS"
    else if (state.consoles.len > 0)
        std.fmt.bufPrint(&bread_buf, "{s} - {s}", .{ device.config.device_display_name, state.consoles[state.console_selected].system.tag }) catch "MINI FLIP"
    else if (state.roms.len > 0)
        std.fmt.bufPrint(&bread_buf, "{s} - {s}", .{ device.config.device_display_name, state.roms[state.selected].system.tag }) catch "MINI FLIP"
    else
        std.fmt.bufPrint(&bread_buf, "{s}", .{device.config.device_display_name}) catch "MINI FLIP";
    const breadcrumb_pixels = if (f.art_plan != null) f.foreground_pixels orelse f.pixels else f.pixels;
    atlas.drawText(atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font)), breadcrumb_pixels, f.screen_width, bread_text_gl, @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y + f.layout.px(2))) + f.transition.header_y), ctx.theme.foreground);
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
    pub const row_cache = ModuleTestOwner.row_cache;
    /// Provides the original declaration for regression tests.
    pub const selectedRowFill = ModuleTestOwner.selectedRowFill;
    /// Provides the original declaration for regression tests.
    pub const selectedRowTextColour = ModuleTestOwner.selectedRowTextColour;
    /// Provides the original declaration for regression tests.
    pub const ui = ModuleTestOwner.ui;
} else struct {};
