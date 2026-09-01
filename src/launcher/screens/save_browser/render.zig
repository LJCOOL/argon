//! Renders save-slot state into launcher frame.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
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

const CoverflowRenderer = *const fn (
    *z2d.Surface,
    []screen_mod.SlotEntry,
    f32,
    usize,
    *const fn (usize) ?[]const u8,
) void;

fn renderCoverflowIfAvailable(f: *const frame_mod.Frame, state: *const SaveBrowserState, current_pos: f32, renderer: CoverflowRenderer) bool {
    if (!f.ss_snap_valid or !f.ss_snapshot_identity.eql(f.ss_identity)) return false;
    renderer(f.sfc, state.slots, current_pos, state.selected_slot, frameSsPixels);
    return true;
}

var test_render_calls: usize = 0;

fn testRenderCoverflow(
    sfc: *z2d.Surface,
    slots: []screen_mod.SlotEntry,
    current_pos: f32,
    selected: usize,
    get_pixels: *const fn (usize) ?[]const u8,
) void {
    _ = sfc;
    _ = slots;
    _ = current_pos;
    _ = selected;
    _ = get_pixels;
    test_render_calls += 1;
}

test "save browser invokes coverflow in fast mode with a valid snapshot" {
    var frame: frame_mod.Frame = undefined;
    frame.ss_snap_valid = true;
    frame.ss_snapshot_identity = .{};
    frame.ss_identity = .{};
    var state: screen_mod.SaveState = .{
        .caller = undefined,
        .selected_slot = 0,
        .scroll = 0,
        .slots = &.{.{ .slot_number = 1, .is_occupied = true }},
    };
    frame.fast_mode = true;
    test_render_calls = 0;

    try std.testing.expect(renderCoverflowIfAvailable(&frame, &state, 0.0, testRenderCoverflow));
    try std.testing.expectEqual(@as(usize, 1), test_render_calls);
}

test "save browser suppresses coverflow for invalid or mismatched snapshots" {
    var frame: frame_mod.Frame = undefined;
    frame.ss_snapshot_identity = .{};
    frame.ss_identity = .{};
    var state: screen_mod.SaveState = .{
        .caller = undefined,
        .selected_slot = 0,
        .scroll = 0,
        .slots = &.{.{ .slot_number = 1, .is_occupied = false }},
    };
    test_render_calls = 0;

    frame.ss_snap_valid = false;
    try std.testing.expect(!renderCoverflowIfAvailable(&frame, &state, 0.0, testRenderCoverflow));
    frame.ss_snap_valid = true;
    frame.ss_identity.selected_slot = 1;
    try std.testing.expect(!renderCoverflowIfAvailable(&frame, &state, 0.0, testRenderCoverflow));
    try std.testing.expectEqual(@as(usize, 0), test_render_calls);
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

    _ = renderCoverflowIfAvailable(f, state, ctx.current_pos, coverflow_mod.renderSaveBrowserCoverflow);
}

/// Renders save-browser breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderSaveBrowserBreadcrumb(ctx: *Ctx, payload: *SaveBrowserState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, 36.0);
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "SAVE STATES", @floatCast(footer.MARGIN_R), 4.0, ctx.theme.foreground);
}
