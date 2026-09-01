//! Renders ROM-browser state into launcher frame.

const std = @import("std");
const z2d = @import("z2d");
const device = @import("device");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("../../render_frame.zig");
const marquee = @import("marquee");
const coverflow_mod = @import("coverflow");
const footer = @import("footer");

const Ctx = ctx_mod.Ctx;

const RomBrowseState = @FieldType(screen_mod.Screen, "rom_browse");

/// Consumes ROM-browser payload, writes list and optional art through caller-owned launcher frame, and fills absent background pixels.
pub fn render(ctx: *Ctx, payload: *RomBrowseState) !void {
    const f = &frame_mod.frame;
    const state = payload;

    const PANEL_W: f64 = if (ctx.show_art) 452.0 else @as(f64, @floatFromInt(device.config.screen_width));
    var visible: usize = 0;
    while (visible < ctx.max_visible and state.scroll + visible < state.roms.len) : (visible += 1) {
        const idx = state.scroll + visible;
        const entry = state.roms[idx];
        const y: u32 = @intCast(55 + visible * f.line_height);
        const is_sel = idx == state.selected;

        if (is_sel) {
            const bar_y: u32 = y + f.line_height / 2 - 2;
            const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
            try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X, @floatFromInt(bar_y), PANEL_W - frame_mod.BAR_MARGIN_X, bar_h, frame_mod.BAR_RADIUS, ctx.theme.foreground);
        }

        const atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);
        const marquee_offset: f64 = if (is_sel) blk: {
            const tw = atlas.measureText(atl, entry.display_name);
            break :blk marquee.computeMarqueeOffset(tw, PANEL_W - 2.0 * (frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS), ctx.marquee_start_ns, screen_mod.getMonotonicNs());
        } else 0.0;

        const fg = if (is_sel) ctx.theme.background else ctx.theme.foreground;
        atlas.drawText(atl, f.pixels, f.screen_width, entry.display_name, @floatCast(frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS - marquee_offset), @floatCast(@as(f64, @floatFromInt(y)) + frame_mod.FONT_ASCENT_OFFSET), fg);
    }

    if (ctx.show_art) {
        const right_w_i = device.config.screen_width - @as(u32, @intFromFloat(PANEL_W));
        if (ctx.bg_pixels) |px| {
            for (0..device.config.screen_height) |row| {
                const base = row * device.config.screen_width;
                @memcpy(
                    f.sfc.image_surface_argb.buf[base .. base + right_w_i],
                    px[base .. base + right_w_i],
                );
            }
        } else {
            const bg_fill: z2d.pixel.ARGB = .{
                .b = @truncate(ctx.theme.background),
                .g = @truncate(ctx.theme.background >> 8),
                .r = @truncate(ctx.theme.background >> 16),
                .a = @truncate(ctx.theme.background >> 24),
            };
            for (0..device.config.screen_height) |row| {
                const base = row * device.config.screen_width;
                @memset(f.sfc.image_surface_argb.buf[base .. base + right_w_i], bg_fill);
            }
        }
    }

    if (ctx.show_art and state.roms.len > 0 and f.art_snap_valid and
        f.art_snapshot_identity.eql(f.art_identity)) {
        coverflow_mod.renderVerticalCoverPanel(f.sfc, state.roms, ctx.current_pos, state.selected, f.art_snap);
    }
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
    atlas.drawText(atlas.getAtlas(.bold, 36.0), f.pixels, f.screen_width, bread_text_gl, @floatCast(footer.MARGIN_R), 4.0, ctx.theme.foreground);
}
