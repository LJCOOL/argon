//! Renders the charging screen battery and shutdown warning.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const atlas = @import("atlas");
const widgets = @import("widgets");
const Layout = @import("ui_layout");
const charging_layout = @import("charging_layout.zig");

/// Draws battery charge with accent-coloured percentage and optional shutdown warning; uses scaled geometry and propagates rendering errors.
pub fn drawFrame(allocator: std.mem.Allocator, io: std.Io, sfc: *z2d.Surface, layout: Layout, pct: u8, warning_active: bool, theme_bg: u32, theme_fg: u32, theme_accent: u32) !void {
    return drawFrameFor(device.config.panel_orientation, allocator, io, sfc, layout, pct, warning_active, theme_bg, theme_fg, theme_accent);
}

fn drawFrameFor(comptime panel: device.PanelOrientation, allocator: std.mem.Allocator, io: std.Io, sfc: *z2d.Surface, layout: Layout, pct: u8, warning_active: bool, theme_bg: u32, theme_fg: u32, theme_accent: u32) !void {
    const geometry = charging_layout.geometry(layout);
    const scale: f64 = @floatFromInt(layout.scale);
    var ctx = z2d.Context.init(io, allocator, sfc);
    defer ctx.deinit();
    atlas.applyPanelTransformFor(panel, &ctx, layout.screen_width, layout.screen_height);
    @memset(sfc.image_surface_argb.buf, @bitCast(theme_bg));

    const saved_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(saved_target);
    atlas.setPixelTarget(.software);
    const transform = ctx.getTransformation();
    ctx.scale(scale, scale);
    try widgets.drawBattery(&ctx, geometry.body_left / scale, geometry.body_top / scale, geometry.body_width / scale, geometry.body_height / scale, geometry.body_radius / scale, @as(f64, @floatFromInt(@min(pct, 100))) / 100.0, theme_fg);
    ctx.setTransformation(transform);

    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(sfc.image_surface_argb.buf));
    const percentage_atlas = atlas.getAtlas(.bold, geometry.font_size);
    const supporting_atlas = atlas.getAtlas(.regular, geometry.supporting_font_size);
    var pct_buf: [8]u8 = undefined;
    const percentage = std.fmt.bufPrint(&pct_buf, "{d}%", .{@min(pct, 100)}) catch unreachable;
    drawCentred(percentage_atlas, pixels, layout.screen_width, percentage, geometry.pct_y, theme_accent, geometry);
    drawCentred(supporting_atlas, pixels, layout.screen_width, if (pct >= 100) "Fully charged" else "Charging", geometry.label_y, theme_fg, geometry);
    if (warning_active) drawCentred(supporting_atlas, pixels, layout.screen_width, "Powering off soon", geometry.warning_y, theme_fg, geometry);

    const hint_width = atlas.measureText(supporting_atlas, "POWER") + atlas.measureText(supporting_atlas, "Continue") + @as(f32, @floatCast(10 * scale));
    try widgets.drawLauncherHintScaled(&ctx, pixels, layout.screen_width, geometry.center_x - hint_width / 2, geometry.hint_y, "POWER", null, "Continue", .rounded_rect, 14, 7, theme_fg, theme_bg, theme_fg, layout.scale);
}

fn drawCentred(font: *const atlas.Atlas, pixels: []u32, width: u32, text: []const u8, y: f64, colour: u32, geometry: charging_layout.Geometry) void {
    const x = geometry.center_x - atlas.measureText(font, text) / 2;
    atlas.drawTextClipped(font, pixels, width, text, @floatCast(x), @floatCast(y), colour, geometry.clip_left, geometry.clip_right);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const drawFrameFor = ModuleTestOwner.drawFrameFor;
    /// Provides the original declaration for regression tests.
    pub const charging_layout = ModuleTestOwner.charging_layout;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
