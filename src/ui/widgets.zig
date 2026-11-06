//! Provides allocation-free semantic widgets for caller-owned pixel surfaces.

const std = @import("std");
const z2d = @import("z2d");
const atlas = @import("atlas");
const ui = @import("ui");

/// Alpha for dimmed foreground slots: scroll tracks and empty OSD level segments.
pub const dim_slot_alpha: u8 = 0x50;

/// Controller hint shape selection.
pub const HintShape = enum { circle, rounded_rect };

/// Controller button styling selection.
pub const ButtonVariant = enum { filled, outlined };

/// Launcher or tile text orientation selection.
pub const TextOrientation = enum { launcher, tile };

/// Triangle pointing direction selection.
pub const TriangleDirection = enum { down, up, left, right };

/// Triangle fill or outline style selection.
pub const TriangleStyle = enum { filled, outlined };

/// Selects a PlayStation face-button symbol.
pub const PlayStationGlyph = enum { cross, circle, triangle, square };

const CIRCLE_R: f64 = 16.0;
const CIRCLE_D: f64 = 32.0;
const CIRCLE_ADJ: f64 = -1.0;
const CIRCLE_GAP: f64 = 6.0;
const TEXT_Y: f64 = -18.0;
const LINE_W: f64 = 1.5;
const RR_H: f64 = CIRCLE_D;
const RR_R: f64 = 5.0;
const RR_GAP: f64 = 6.0;

fn drawText(
    atl: *const atlas.Atlas,
    pixels: []u32,
    width: u32,
    text: []const u8,
    x: f64,
    y: f64,
    color: u32,
    orientation: TextOrientation,
) void {
    // Tile orientation uses upright atlas placement.
    switch (orientation) {
        .launcher => atlas.drawText(atl, pixels, width, text, @floatCast(x), @floatCast(y), color),
        .tile => atlas.drawTextUpright(atl, pixels, width, text, @floatCast(x), @floatCast(y), color),
    }
}

fn drawCircle(ctx: *z2d.Context, cx: f64, cy: f64, scale: f64, variant: ButtonVariant, color: z2d.pixel.ARGB) !void {
    ctx.resetPath();
    try ctx.arc(cx, cy, CIRCLE_R * scale, 0.0, 2.0 * std.math.pi);
    try ctx.closePath();
    ctx.setSourceToPixel(.{ .argb = color });
    switch (variant) {
        .filled => try ui.fillPath(ctx),
        .outlined => {
            ctx.setLineWidth(LINE_W * scale);
            try ui.strokePath(ctx);
        },
    }
}

fn drawRoundedButton(ctx: *z2d.Context, x: f64, y: f64, width: f64, scale: f64, variant: ButtonVariant, color: z2d.pixel.ARGB) !void {
    try ui.roundedRect(ctx, x, y, width, RR_H * scale, RR_R * scale, color, switch (variant) {
        .filled => .fill,
        .outlined => .stroke,
    }, LINE_W * scale);
}

fn drawPlayStationGlyph(ctx: *z2d.Context, cx: f64, cy: f64, scale: f64, glyph: PlayStationGlyph, color: u32) !void {
    const argb = ui.argbFromU32(color);
    ctx.setSourceToPixel(.{ .argb = argb });
    ctx.setLineWidth(3.0 * scale);
    ctx.resetPath();
    switch (glyph) {
        .cross => {
            try ctx.moveTo(cx - 7.0 * scale, cy - 7.0 * scale);
            try ctx.lineTo(cx + 7.0 * scale, cy + 7.0 * scale);
            try ctx.moveTo(cx + 7.0 * scale, cy - 7.0 * scale);
            try ctx.lineTo(cx - 7.0 * scale, cy + 7.0 * scale);
            try ui.strokePath(ctx);
        },
        .circle => {
            try ctx.arc(cx, cy, 8.0 * scale, 0.0, 2.0 * std.math.pi);
            try ctx.closePath();
            try ui.strokePath(ctx);
        },
        .triangle => {
            try ctx.moveTo(cx, cy - 8.0 * scale);
            try ctx.lineTo(cx + 8.0 * scale, cy + 7.0 * scale);
            try ctx.lineTo(cx - 8.0 * scale, cy + 7.0 * scale);
            try ctx.closePath();
            try ui.strokePath(ctx);
        },
        .square => {
            try ctx.moveTo(cx - 7.0 * scale, cy - 7.0 * scale);
            try ctx.lineTo(cx + 7.0 * scale, cy - 7.0 * scale);
            try ctx.lineTo(cx + 7.0 * scale, cy + 7.0 * scale);
            try ctx.lineTo(cx - 7.0 * scale, cy + 7.0 * scale);
            try ctx.closePath();
            try ui.strokePath(ctx);
        },
    }
}

fn drawControllerHintImpl(
    ctx: *z2d.Context,
    pixels: []u32,
    screen_width: u32,
    x: f64,
    cy: f64,
    label: ?[]const u8,
    glyph: ?PlayStationGlyph,
    description: []const u8,
    shape: HintShape,
    variant: ButtonVariant,
    orientation: TextOrientation,
    rounded_padding: f64,
    rounded_label_inset: f64,
    foreground: u32,
    background: u32,
    description_foreground: u32,
    ui_scale: u8,
) !void {
    const scale = @as(f64, @floatFromInt(ui_scale)) / 2.0;
    const atl = atlas.getAtlas(.regular, 14.0 * @as(f64, @floatFromInt(ui_scale)));
    const fg = ui.argbFromU32(foreground);
    const label_width = if (label) |value| @as(f64, atlas.measureText(atl, value)) else 0.0;
    const button_width = switch (shape) {
        .circle => CIRCLE_D * scale,
        .rounded_rect => label_width + rounded_padding * scale,
    };
    const button_y = cy - switch (shape) {
        .circle => CIRCLE_R * scale,
        .rounded_rect => RR_H * scale / 2.0,
    };
    const button_cx = x + (CIRCLE_R + CIRCLE_ADJ) * scale;
    const label_x = switch (shape) {
        .circle => button_cx - label_width / 2.0,
        .rounded_rect => x + rounded_label_inset * scale,
    };
    const label_y = cy + TEXT_Y * scale;
    const description_x = x + button_width + CIRCLE_GAP * scale + if (shape == .circle) CIRCLE_ADJ * scale else 0.0;

    switch (shape) {
        .circle => try drawCircle(ctx, button_cx, cy, scale, variant, fg),
        .rounded_rect => try drawRoundedButton(ctx, x, button_y, button_width, scale, variant, fg),
    }

    const label_color = if (variant == .filled) background else foreground;
    if (glyph) |value| {
        try drawPlayStationGlyph(ctx, button_cx, cy, scale, value, label_color);
    } else if (label) |value| {
        drawText(atl, pixels, screen_width, value, label_x, label_y, label_color, orientation);
    }
    drawText(atl, pixels, screen_width, description, description_x, label_y, description_foreground, orientation);
}

/// Draws a controller hint into caller-owned context and pixels using shape, style, geometry, colors, and launcher/tile orientation.
pub fn drawControllerHint(
    ctx: *z2d.Context,
    pixels: []u32,
    screen_width: u32,
    x: f64,
    cy: f64,
    label: []const u8,
    description: []const u8,
    shape: HintShape,
    variant: ButtonVariant,
    orientation: TextOrientation,
    rounded_padding: f64,
    rounded_label_inset: f64,
    foreground: u32,
    background: u32,
) !void {
    return drawControllerHintWithDescriptionColor(
        ctx,
        pixels,
        screen_width,
        x,
        cy,
        label,
        description,
        shape,
        variant,
        orientation,
        rounded_padding,
        rounded_label_inset,
        foreground,
        background,
        foreground,
    );
}

/// Draws a controller hint while allowing the description to use a distinct theme color.
pub fn drawControllerHintWithDescriptionColor(
    ctx: *z2d.Context,
    pixels: []u32,
    screen_width: u32,
    x: f64,
    cy: f64,
    label: []const u8,
    description: []const u8,
    shape: HintShape,
    variant: ButtonVariant,
    orientation: TextOrientation,
    rounded_padding: f64,
    rounded_label_inset: f64,
    foreground: u32,
    background: u32,
    description_foreground: u32,
) !void {
    return drawControllerHintImpl(ctx, pixels, screen_width, x, cy, label, null, description, shape, variant, orientation, rounded_padding, rounded_label_inset, foreground, background, description_foreground, 2);
}

/// Draws a tile hint using the selected integer UI scale.
pub fn drawControllerHintWithDescriptionColorScaled(ctx: *z2d.Context, pixels: []u32, screen_width: u32, x: f64, cy: f64, label: []const u8, description: []const u8, shape: HintShape, variant: ButtonVariant, rounded_padding: f64, rounded_label_inset: f64, foreground: u32, background: u32, description_foreground: u32, ui_scale: u8) !void {
    return drawControllerHintImpl(ctx, pixels, screen_width, x, cy, label, null, description, shape, variant, .tile, rounded_padding, rounded_label_inset, foreground, background, description_foreground, ui_scale);
}

/// Draws a PlayStation controller hint with a vector face-button symbol.
pub fn drawPlayStationControllerHint(
    ctx: *z2d.Context,
    pixels: []u32,
    screen_width: u32,
    x: f64,
    cy: f64,
    glyph: PlayStationGlyph,
    description: []const u8,
    shape: HintShape,
    variant: ButtonVariant,
    orientation: TextOrientation,
    rounded_padding: f64,
    rounded_label_inset: f64,
    foreground: u32,
    background: u32,
    description_foreground: u32,
) !void {
    return drawControllerHintImpl(ctx, pixels, screen_width, x, cy, null, glyph, description, shape, variant, orientation, rounded_padding, rounded_label_inset, foreground, background, description_foreground, 2);
}

/// Draws a PlayStation hint in a tile at the selected UI scale.
pub fn drawPlayStationControllerHintScaled(ctx: *z2d.Context, pixels: []u32, screen_width: u32, x: f64, cy: f64, glyph: PlayStationGlyph, description: []const u8, shape: HintShape, variant: ButtonVariant, rounded_padding: f64, rounded_label_inset: f64, foreground: u32, background: u32, description_foreground: u32, ui_scale: u8) !void {
    return drawControllerHintImpl(ctx, pixels, screen_width, x, cy, null, glyph, description, shape, variant, .tile, rounded_padding, rounded_label_inset, foreground, background, description_foreground, ui_scale);
}

/// Draws a native-resolution launcher hint at the selected integer UI scale.
pub fn drawLauncherHintScaled(ctx: *z2d.Context, pixels: []u32, screen_width: u32, x: f64, cy: f64, label: ?[]const u8, glyph: ?PlayStationGlyph, description: []const u8, shape: HintShape, rounded_padding: f64, rounded_label_inset: f64, foreground: u32, background: u32, description_foreground: u32, ui_scale: u8) !void {
    return drawControllerHintImpl(ctx, pixels, screen_width, x, cy, label, glyph, description, shape, .filled, .launcher, rounded_padding, rounded_label_inset, foreground, background, description_foreground, ui_scale);
}

/// Draws a filled selected-row shape into a caller-owned context using explicit geometry.
pub fn drawSelectedRow(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, color: u32) !void {
    try ui.roundedRectClipped(ctx, x, y, width, height, radius, ui.argbFromU32(color), .fill, 0.0);
}

/// Draws a filled rounded card into a caller-owned context using explicit geometry, color, and alpha.
pub fn drawCard(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, color: u32, alpha: u8) !void {
    try ui.roundedRect(ctx, x, y, width, height, radius, ui.withAlpha(ui.argbFromU32(color), alpha), .fill, 0.0);
}

/// Draws a filled or outlined rounded badge in caller-owned context with explicit alpha and line width.
pub fn drawBadge(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, color: u32, alpha: u8, variant: ButtonVariant, line_width: f64) !void {
    try ui.roundedRect(ctx, x, y, width, height, @min(width, height) / 2.0, ui.withAlpha(ui.argbFromU32(color), alpha), switch (variant) {
        .filled => .fill,
        .outlined => .stroke,
    }, line_width);
}

/// Draws ten bars in caller-owned context with geometry, colors, and alpha; rejects invalid fractions and floor-maps filled segments.
pub fn drawSegmentedBar(ctx: *z2d.Context, x: f64, y: f64, segment_width: f64, segment_height: f64, radius: f64, fraction: f64, background: u32, foreground: u32, backdrop_alpha: u8) !void {
    // Reject invalid fractions before drawing caller pixels.
    if (!std.math.isFinite(fraction) or fraction < 0.0 or fraction > 1.0) return error.InvalidGeometry;
    // Floor mapping leaves partial segments unfilled.
    const filled: u32 = @intFromFloat(@floor(fraction * 10.0));
    const bg = ui.withAlpha(ui.argbFromU32(background), backdrop_alpha);
    const fg = ui.argbFromU32(foreground);
    var segment: u32 = 0;
    while (segment < 10) : (segment += 1) {
        const segment_x = x + @as(f64, @floatFromInt(segment)) * (segment_width + 4.0);
        try ui.roundedRect(ctx, segment_x, y, segment_width, segment_height, radius, if (segment < filled) fg else bg, .fill, 0.0);
    }
}

/// Scroll bar thumb geometry in track coordinates.
pub const ScrollThumb = struct { y: f64, height: f64 };

/// Returns the thumb for a list scrolled to `scroll` rows, or null when every row fits.
pub fn scrollBarThumb(track_y: f64, track_h: f64, scroll: f32, len: usize, visible: usize, min_thumb: f64) ?ScrollThumb {
    if (len <= visible or visible == 0) return null;
    const len_f: f64 = @floatFromInt(len);
    const visible_f: f64 = @floatFromInt(visible);
    const height = @min(track_h, @max(min_thumb, track_h * visible_f / len_f));
    const fraction = std.math.clamp(@as(f64, scroll) / (len_f - visible_f), 0.0, 1.0);
    return .{ .y = track_y + (track_h - height) * fraction, .height = height };
}

/// Draws a rounded scroll track and thumb; draws nothing when every row fits.
pub fn drawScrollBar(ctx: *z2d.Context, x: f64, track_y: f64, width: f64, track_h: f64, scroll: f32, len: usize, visible: usize, min_thumb: f64, track_color: u32, thumb_color: u32) !void {
    const thumb = scrollBarThumb(track_y, track_h, scroll, len, visible, min_thumb) orelse return;
    try ui.roundedRect(ctx, x, track_y, width, track_h, width / 2.0, straightArgb(track_color), .fill, 0.0);
    try ui.roundedRect(ctx, x, thumb.y, width, thumb.height, width / 2.0, straightArgb(thumb_color), .fill, 0.0);
}

/// Most dots a page-dot row shows at once.
pub const max_dots = 32;

/// One dot in a page-dot row.
pub const Dot = struct { cx: f64, radius: f64, active: bool };

/// A sliding window of dots; dot `i` stands for item `start + i`. One extra slot holds the dot entering while the window slides.
pub const DotRow = struct { dots: [max_dots + 1]Dot = undefined, count: usize = 0, start: usize = 0 };

/// Radius factor for a dot `d` slots in from a window edge: 0.5 at the edge, 0.75 one in, full from two in.
fn edgeFactor(d: f64) f64 {
    if (d <= -1.0) return 0.0;
    if (d < 0.0) return 0.5 * (1.0 + d);
    if (d < 1.0) return 0.5 + 0.25 * d;
    if (d < 2.0) return 0.75 + 0.25 * (d - 1.0);
    return 1.0;
}

/// Lays out one dot per item in a window centred on `center_x`. The window follows a fractional `position` continuously,
/// so dots slide rather than re-map; edge dots shrink when items continue past them.
pub fn pageDotsLayout(center_x: f64, position: f32, len: usize, window: usize, spacing: f64, radius: f64) DotRow {
    var row: DotRow = .{};
    if (len <= 1) return row;
    const count = @min(len, @min(window, max_dots));
    if (count == 0) return row;
    const len_f: f64 = @floatFromInt(len);
    const count_f: f64 = @floatFromInt(count);
    const pos = std.math.clamp(@as(f64, position), 0.0, len_f - 1.0);
    const selected: usize = @intFromFloat(@round(pos));
    // Continuous window start; equals selected - count/2 at whole positions.
    const window_start = std.math.clamp(pos - @as(f64, @floatFromInt(count / 2)), 0.0, len_f - count_f);
    const start: usize = @intFromFloat(@floor(window_start));
    const last = @min(len - 1, @as(usize, @intFromFloat(@ceil(window_start))) + count - 1);
    const left_amount = @min(window_start, 1.0);
    const right_amount = @min(len_f - count_f - window_start, 1.0);
    const first_x = center_x - spacing * (count_f - 1.0) / 2.0;
    var n: usize = 0;
    var item = start;
    while (item <= last) : (item += 1) {
        const offset = @as(f64, @floatFromInt(item)) - window_start;
        const left = 1.0 + (edgeFactor(offset) - 1.0) * left_amount;
        const right = 1.0 + (edgeFactor(count_f - 1.0 - offset) - 1.0) * right_amount;
        row.dots[n] = .{ .cx = first_x + spacing * offset, .radius = radius * @min(left, right), .active = item == selected };
        n += 1;
    }
    row.count = n;
    row.start = start;
    return row;
}

/// Returns the x of the highlight for a fractional `position`, interpolated between dot centres.
pub fn pageDotHighlightX(row: DotRow, start: usize, position: f32) f64 {
    if (row.count == 0) return 0;
    if (row.count == 1) return row.dots[0].cx;
    const spacing = row.dots[1].cx - row.dots[0].cx;
    return row.dots[0].cx + spacing * (@as(f64, position) - @as(f64, @floatFromInt(start)));
}

/// Draws every dot, then one full-size highlight at `highlight_x`.
pub fn drawPageDots(ctx: *z2d.Context, cy: f64, row: DotRow, highlight_x: f64, radius: f64, dot_color: u32, active_color: u32) !void {
    if (row.count == 0) return;
    for (row.dots[0..row.count]) |dot| if (dot.radius > 0) try fillDot(ctx, dot.cx, cy, dot.radius, straightArgb(dot_color));
    try fillDot(ctx, highlight_x, cy, radius, straightArgb(active_color));
}

/// Premultiplies a straight-alpha colour so translucent indicator colours blend correctly.
fn straightArgb(color: u32) z2d.pixel.ARGB {
    return ui.withAlpha(ui.argbFromU32(color), @truncate(color >> 24));
}

fn fillDot(ctx: *z2d.Context, cx: f64, cy: f64, radius: f64, color: z2d.pixel.ARGB) !void {
    ctx.resetPath();
    try ctx.arc(cx, cy, radius, 0.0, 2.0 * std.math.pi);
    try ctx.closePath();
    ctx.setSourceToPixel(.{ .argb = color });
    try ui.fillPath(ctx);
}

/// Draws a battery outline and clamped fill in caller-owned context; rejects non-finite or negative fractions.
pub fn drawBattery(ctx: *z2d.Context, x: f64, y: f64, width: f64, height: f64, radius: f64, fraction: f64, color: u32) !void {
    if (!std.math.isFinite(fraction) or fraction < 0.0) return error.InvalidGeometry;
    const argb = ui.argbFromU32(color);
    try ui.roundedRectClipped(ctx, x, y, width, height, radius, argb, .stroke, 2.0);
    try ui.barClipped(ctx, x, y, width, height, 0.0, fraction, argb);
}

/// Draws a charging bolt into a caller-owned context using explicit geometry and color.
pub fn drawChargingBolt(ctx: *z2d.Context, cx: f64, top: f64, middle: f64, bottom: f64, color: u32) !void {
    const argb = ui.argbFromU32(color);
    ctx.resetPath();
    ctx.setSourceToPixel(.{ .argb = argb });
    const h = bottom - top;
    const s = h / 26.0;
    try ctx.moveTo(cx + 2.0 * s, top);
    try ctx.lineTo(cx - 7.0 * s, top + 15.0 * s);
    try ctx.lineTo(cx - 0.5 * s, top + 15.0 * s);
    try ctx.lineTo(cx - 2.0 * s, bottom);
    try ctx.lineTo(cx + 7.0 * s, top + 11.0 * s);
    try ctx.lineTo(cx + 0.5 * s, top + 11.0 * s);
    _ = middle;
    try ctx.closePath();
    try ui.fillPath(ctx);
}

/// Draws a directional triangle in caller-owned context using explicit geometry and style; rejects invalid geometry.
pub fn drawTriangle(ctx: *z2d.Context, cx: f64, cy: f64, width: f64, height: f64, direction: TriangleDirection, style: TriangleStyle, color: u32, line_width: f64) !void {
    if (!std.math.isFinite(cx) or !std.math.isFinite(cy) or !std.math.isFinite(width) or !std.math.isFinite(height) or width < 0.0 or height < 0.0) return error.InvalidGeometry;
    const hw = width / 2.0;
    const hh = height / 2.0;
    const points = switch (direction) {
        .down => [3][2]f64{ .{ cx, cy + hh }, .{ cx + hw, cy - hh }, .{ cx - hw, cy - hh } },
        .up => [3][2]f64{ .{ cx, cy - hh }, .{ cx + hw, cy + hh }, .{ cx - hw, cy + hh } },
        .left => [3][2]f64{ .{ cx - hw, cy }, .{ cx + hw, cy - hh }, .{ cx + hw, cy + hh } },
        .right => [3][2]f64{ .{ cx + hw, cy }, .{ cx - hw, cy - hh }, .{ cx - hw, cy + hh } },
    };
    ctx.resetPath();
    try ctx.moveTo(points[0][0], points[0][1]);
    try ctx.lineTo(points[1][0], points[1][1]);
    try ctx.lineTo(points[2][0], points[2][1]);
    try ctx.closePath();
    ctx.setSourceToPixel(.{ .argb = ui.argbFromU32(color) });
    switch (style) {
        .filled => try ui.fillPath(ctx),
        .outlined => {
            ctx.setLineWidth(line_width);
            try ui.strokePath(ctx);
        },
    }
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const drawPlayStationGlyph = ModuleTestOwner.drawPlayStationGlyph;
    /// Provides the original declaration for regression tests.
    pub const ui = ModuleTestOwner.ui;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
