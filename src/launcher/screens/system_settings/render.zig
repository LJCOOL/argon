//! Renders system-settings state into launcher frame.

const std = @import("std");
const screen_mod = @import("screen");
const atlas = @import("atlas");
const ctx_mod = @import("input_dispatch");
const frame_mod = @import("render_frame");
const list_rows = @import("list_rows");

const Ctx = ctx_mod.Ctx;

const SystemSettingsState = @FieldType(screen_mod.Screen, "system_settings");

/// Consumes system-settings payload, bounds visible entries, and writes setting labels through caller-owned launcher frame.
pub fn render(ctx: *Ctx, payload: *SystemSettingsState) !void {
    const entries = screen_mod.systemSettingsEntries();
    try list_rows.drawSelectionBar(ctx, payload.selected, payload.scroll, entries.len);

    var rows = list_rows.visibleRows(ctx, payload.scroll, payload.selected, entries.len);
    while (rows.next()) |row| {
        const entry = entries[row.idx];
        var label_buf: [128]u8 = undefined;
        const label = if (std.mem.eql(u8, entry.name, "UI Scale"))
            std.fmt.bufPrint(&label_buf, "UI Scale: {d}x", .{ctx.ui_scale}) catch entry.name
        else
            entry.name;
        list_rows.drawRowLabel(ctx, row, label);
    }
    try list_rows.drawListScrollIndicator(ctx, payload.scroll, entries.len);
}

/// Renders system-settings breadcrumb text into caller-owned launcher-frame pixels.
pub fn renderSystemSettingsBreadcrumb(ctx: *Ctx, payload: *SystemSettingsState) !void {
    _ = payload;
    const f = &frame_mod.frame;
    const bread_atl = atlas.getAtlas(.bold, @floatFromInt(f.metrics.breadcrumb_font));
    atlas.drawText(bread_atl, f.pixels, f.screen_width, "PREFERENCES", @floatCast(f.metrics.clip_left + @as(f64, @floatFromInt(f.layout.px(6)))), @floatCast(@as(f64, @floatFromInt(f.layout.origin_y)) + f.transition.header_y), ctx.theme.foreground);
}
