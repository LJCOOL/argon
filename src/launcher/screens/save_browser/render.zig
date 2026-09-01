//! Renders save-slot state into launcher frame.

const std = @import("std");
const device = @import("device");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const widgets = @import("widgets");
const frame_mod = @import("../../render_frame.zig");
const coverflow_mod = @import("coverflow");
const footer = @import("footer");

const Ctx = ctx_mod.Ctx;

const SaveBrowserState = @FieldType(screen_mod.Screen, "save_browser");

fn frameSsPixels(slot_idx: usize) ?[]const u8 {
    const f = &frame_mod.frame;
    if (!f.ss_snap.callerMatches(f.ss_caller_tag, f.ss_caller_stem)) return null;
    return f.ss_snap.getPixels(slot_idx);
}

fn shouldRenderCoverflow(snapshot_valid: bool, identity_valid: bool) bool {
    return snapshot_valid and identity_valid;
}

test "save browser keeps settled coverflow visible during fast mode" {
    try std.testing.expect(shouldRenderCoverflow(true, true));
}

test "save browser requires a valid matching screenshot snapshot" {
    try std.testing.expect(!shouldRenderCoverflow(false, true));
    try std.testing.expect(!shouldRenderCoverflow(true, false));
}

/// Consumes save-browser payload, draws visible slots through caller-owned launcher frame, and renders previews only when snapshot data is valid.
pub fn render(ctx: *Ctx, payload: *SaveBrowserState) !void {
    const f = &frame_mod.frame;
    const state = payload;

    const LEFT_PANEL_W: f64 = 300.0;
    for (0..@min(state.slots.len, ctx.max_visible)) |sb_visible| {
        const idx = sb_visible;
        const sb_entry = state.slots[idx];
        const sb_y: u32 = @intCast(55 + sb_visible * f.line_height);
        const sb_is_sel = idx == state.selected_slot;

        if (sb_is_sel) {
            const bar_y: u32 = sb_y + f.line_height / 2 - 2;
            const bar_h: f64 = @as(f64, @floatFromInt(f.line_height));
            try widgets.drawSelectedRow(f.zctx, frame_mod.BAR_MARGIN_X, @floatFromInt(bar_y), LEFT_PANEL_W, bar_h, frame_mod.BAR_RADIUS, ctx.theme.foreground);
        }

        const sb_fg = if (sb_is_sel) ctx.theme.background else ctx.theme.foreground;
        const sb_atl = atlas.getAtlas(.regular, frame_mod.FONT_SIZE);

        var sb_label_buf: [16]u8 = undefined;
        const sb_label = std.fmt.bufPrint(&sb_label_buf, "{d:0>2}", .{sb_entry.slot_number}) catch "??";
        atlas.drawText(sb_atl, f.pixels, f.screen_width, sb_label, frame_mod.BAR_MARGIN_X + frame_mod.BAR_RADIUS, @floatCast(@as(f64, @floatFromInt(sb_y)) + frame_mod.FONT_ASCENT_OFFSET), sb_fg);

        const sb_status = if (sb_entry.is_occupied) "Save" else "Empty";
        const status_w = atlas.measureText(sb_atl, sb_status);
        atlas.drawText(sb_atl, f.pixels, f.screen_width, sb_status, @floatCast(LEFT_PANEL_W - status_w - frame_mod.BAR_MARGIN_X - frame_mod.BAR_RADIUS), @floatCast(@as(f64, @floatFromInt(sb_y)) + frame_mod.FONT_ASCENT_OFFSET), sb_fg);
    }

    if (shouldRenderCoverflow(f.ss_snap_valid, f.ss_snapshot_identity.eql(f.ss_identity))) {
        coverflow_mod.renderSaveBrowserCoverflow(
            f.sfc,
            state.slots,
            ctx.current_pos,
            state.selected_slot,
            frameSsPixels,
        );
    }
}

/// Renders save-browser breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderSaveBrowserBreadcrumb(ctx: *Ctx, payload: *SaveBrowserState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, 36.0);
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "SAVE STATES", @floatCast(footer.MARGIN_R), 4.0, ctx.theme.foreground);
}
