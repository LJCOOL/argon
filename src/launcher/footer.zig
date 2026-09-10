//! Builds and renders launcher footer controls.

const std = @import("std");
const z2d = @import("z2d");
const device = @import("device");
const theme_mod = @import("theme");
const atlas = @import("atlas");
const widgets = @import("widgets");
const ui = @import("ui");
const input_map = @import("input_map");

/// Footer height in framebuffer pixels.
pub const FOOTER_HEIGHT: u32 = 56;

const FONT_SIZE: f32 = 28;

const MARGIN_L: f64 = 24.0;
/// Right footer margin in framebuffer pixels.
pub const MARGIN_R: f64 = 12.0;

const CIRCLE_R: f64 = 16.0;
const CIRCLE_ADJ: f64 = -1.0;
const CIRCLE_D: f64 = 2.0 * CIRCLE_R;
const CIRCLE_GAP: f64 = 6.0;
const HINT_GAP: f64 = 6.0;

const RR_PAD: f64 = 14.0;
const RR_H: f64 = 26.0;
const RR_R: f64 = 5.0;
const RR_GAP: f64 = 6.0;

const DESC_GAP: f64 = 18.0;

fn footerButtonColour(theme: theme_mod.Theme, primary: bool) u32 {
    return if (primary) theme.accent else theme.foreground;
}

fn footerButtonTextColour(theme: theme_mod.Theme, primary: bool) u32 {
    return if (primary) ui.accentTextColour(theme.accent, theme.background, theme.foreground) else theme.background;
}

fn playStationGlyph(action: input_map.Action) widgets.PlayStationGlyph {
    return switch (action) {
        .confirm => .cross,
        .back => .circle,
        .secondary => .triangle,
        .auxiliary => .square,
    };
}

test "footer primary controls use accent and contrast text" {
    const theme: theme_mod.Theme = .{ .background = 0xff000000, .foreground = 0xffffffff, .accent = 0xff404040 };
    try std.testing.expectEqual(@as(u32, 0xff404040), footerButtonColour(theme, true));
    try std.testing.expectEqual(@as(u32, 0xffffffff), footerButtonTextColour(theme, true));
    try std.testing.expectEqual(theme.foreground, footerButtonColour(theme, false));
    try std.testing.expectEqual(theme.background, footerButtonTextColour(theme, false));
}

test "secondary footer hints render filled controls" {
    const theme: theme_mod.Theme = .{ .background = 0xff101010, .foreground = 0xfff0f0f0, .accent = 0xffe94560 };
    var pixels: [752 * 560]z2d.pixel.ARGB = undefined;
    @memset(&pixels, ui.argbFromU32(theme.background));
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = &pixels, .width = 752, .height = 560 } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();

    const hints = getFooterHints(.console_list, true);
    const atl = atlas.getAtlas(.regular, FONT_SIZE);
    var total_w: f64 = 0.0;
    var i: usize = hints.len;
    while (i > 0) {
        i -= 1;
        total_w += CIRCLE_D + CIRCLE_GAP + @as(f64, atlas.measureText(atl, hints[i].description)) + if (i == 0) 0.0 else DESC_GAP;
    }
    const first_hint_x = @as(f64, @floatFromInt(device.config.screen_width)) - MARGIN_R - total_w;
    const secondary_center_x: usize = @intFromFloat(first_hint_x + CIRCLE_R + CIRCLE_ADJ);
    const secondary_center_y: usize = @intFromFloat(@as(f64, @floatFromInt(device.config.screen_height - FOOTER_HEIGHT)) + @as(f64, @floatFromInt(FOOTER_HEIGHT)) / 2.0);
    const packed_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&pixels));

    try drawFooter(&ctx, packed_pixels, 752, .console_list, theme, true, .nintendo, 0.0);

    var foreground_pixels: usize = 0;
    for (0..33) |y_offset| {
        for (0..33) |x_offset| {
            const dx = @as(i32, @intCast(x_offset)) - 16;
            const dy = @as(i32, @intCast(y_offset)) - 16;
            if (dx * dx + dy * dy > 16 * 16) continue;
            const x = secondary_center_x + x_offset - 16;
            const y = secondary_center_y + y_offset - 16;
            if (std.meta.eql(pixels[y * 752 + x], ui.argbFromU32(theme.foreground))) foreground_pixels += 1;
        }
    }
    try std.testing.expect(foreground_pixels > 500);
}

const FooterVisualBounds = struct {
    min_y: usize,
    max_y: usize,
};

fn footerVisualBounds(pixels: []const z2d.pixel.ARGB, color: z2d.pixel.ARGB, center_x: usize) ?FooterVisualBounds {
    var bounds: ?FooterVisualBounds = null;
    for (pixels, 0..) |pixel, i| {
        if (!std.meta.eql(pixel, color)) continue;
        const visual_x = 751 - (i % 752);
        if (visual_x < center_x - 20 or visual_x > center_x + 20) continue;
        const logical_y = i / 752;
        const visual_y = 559 - logical_y;
        if (bounds) |*current| {
            current.min_y = @min(current.min_y, visual_y);
            current.max_y = @max(current.max_y, visual_y);
        } else {
            bounds = .{ .min_y = visual_y, .max_y = visual_y };
        }
    }
    return bounds;
}

test "footer transition shifts controls down in visual space" {
    const allocator = std.testing.allocator;
    const theme: theme_mod.Theme = .{ .background = 0xff101010, .foreground = 0xfff0f0f0, .accent = 0xffe94560 };
    var pixels: [752 * 560]z2d.pixel.ARGB = undefined;
    @memset(&pixels, ui.argbFromU32(theme.background));
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = &pixels, .width = 752, .height = 560 } };
    var ctx = z2d.Context.init(std.testing.io, allocator, &surface);
    defer ctx.deinit();
    ctx.translate(752.0, 560.0);
    ctx.rotate(std.math.pi);
    const packed_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&pixels));
    const hints = getFooterHints(.console_list, true);
    const atl = atlas.getAtlas(.regular, FONT_SIZE);
    var total_w: f64 = 0.0;
    var i: usize = hints.len;
    while (i > 0) {
        i -= 1;
        total_w += CIRCLE_D + CIRCLE_GAP + @as(f64, atlas.measureText(atl, hints[i].description)) + if (i == 0) 0.0 else DESC_GAP;
    }
    const first_hint_x = @as(f64, @floatFromInt(device.config.screen_width)) - MARGIN_R - total_w;
    const secondary_center_x: usize = @intFromFloat(first_hint_x + CIRCLE_R + CIRCLE_ADJ);

    try drawFooter(&ctx, packed_pixels, 752, .console_list, theme, true, .nintendo, 0.0);
    const zero_bounds = footerVisualBounds(&pixels, ui.argbFromU32(theme.foreground), secondary_center_x) orelse return error.ExpectedFooterControls;

    @memset(&pixels, ui.argbFromU32(theme.background));
    try drawFooter(&ctx, packed_pixels, 752, .console_list, theme, true, .nintendo, 8.0);
    const displaced_bounds = footerVisualBounds(&pixels, ui.argbFromU32(theme.foreground), secondary_center_x) orelse return error.ExpectedFooterControls;

    try std.testing.expectEqual(zero_bounds.min_y + 8, displaced_bounds.min_y);
    try std.testing.expectEqual(zero_bounds.max_y + 8, displaced_bounds.max_y);
}

/// Identifies the screen whose controls are shown.
pub const ScreenKind = enum {
    console_list,
    flat_console_list,
    flat_rom_browse,
    rom_browse,

    system_settings,
    theme_browser,
    button_layout,
    save_browser,
};

/// Selects footer button geometry.
pub const ButtonShape = enum { circle, rounded_rect };

/// Describes one footer button action and its presentation.
pub const ButtonHint = struct {
    /// Logical launcher action represented by the button.
    action: input_map.Action,
    /// Action description text.
    description: []const u8,
    /// Button geometry.
    shape: ButtonShape,
    /// Primary action styling flag.
    primary: bool = false,
};

/// Returns static hints for screen and recents state.
pub fn getFooterHints(screen: ScreenKind, recents_exist: bool) []const ButtonHint {
    switch (screen) {
        .console_list => return if (recents_exist) &.{
            .{ .action = .confirm, .description = "Open", .shape = .circle, .primary = true },
            .{ .action = .secondary, .description = "Recents", .shape = .circle },
        } else &.{
            .{ .action = .confirm, .description = "Open", .shape = .circle, .primary = true },
        },
        .flat_console_list => return &.{
            .{ .action = .confirm, .description = "Open", .shape = .circle, .primary = true },
            .{ .action = .secondary, .description = "Reset", .shape = .circle },
            .{ .action = .back, .description = "Back", .shape = .circle },
            .{ .action = .auxiliary, .description = "Save States", .shape = .circle },
        },
        .flat_rom_browse => return &.{
            .{ .action = .confirm, .description = "Play", .shape = .circle, .primary = true },
            .{ .action = .secondary, .description = "Reset", .shape = .circle },
            .{ .action = .auxiliary, .description = "Save States", .shape = .circle },
        },
        .rom_browse => return &.{
            .{ .action = .confirm, .description = "Play", .shape = .circle, .primary = true },
            .{ .action = .secondary, .description = "Reset", .shape = .circle },
            .{ .action = .back, .description = "Back", .shape = .circle },
            .{ .action = .auxiliary, .description = "Save States", .shape = .circle },
        },
        .system_settings => return &.{
            .{ .action = .confirm, .description = "Select", .shape = .circle, .primary = true },
            .{ .action = .back, .description = "Back", .shape = .circle },
        },
        .theme_browser => return &.{
            .{ .action = .confirm, .description = "Apply", .shape = .circle, .primary = true },
            .{ .action = .back, .description = "Back", .shape = .circle },
        },
        .button_layout => return &.{
            .{ .action = .confirm, .description = "Select", .shape = .circle, .primary = true },
            .{ .action = .back, .description = "Back", .shape = .circle },
        },
        .save_browser => return &.{
            .{ .action = .confirm, .description = "Load", .shape = .circle, .primary = true },
            .{ .action = .secondary, .description = "Save", .shape = .circle },
            .{ .action = .back, .description = "Back", .shape = .circle },
            .{ .action = .auxiliary, .description = "Delete", .shape = .circle },
        },
    }
}

/// Draws themed controls in framebuffer coordinates.
pub fn drawFooter(ctx: *z2d.Context, pixels: []u32, screen_width: u32, screen: ScreenKind, theme: theme_mod.Theme, recents_exist: bool, layout: input_map.ButtonLayout, footer_y_offset: f64) !void {
    const atl = atlas.getAtlas(.regular, FONT_SIZE);

    // Convert framebuffer dimensions into footer coordinates.
    const footer_y: f64 = @as(f64, @floatFromInt(device.config.screen_height - FOOTER_HEIGHT)) + footer_y_offset;
    const screen_width_f: f64 = @as(f64, @floatFromInt(device.config.screen_width));

    const hints = getFooterHints(screen, recents_exist);
    const cy: f64 = footer_y + @as(f64, @floatFromInt(FOOTER_HEIGHT)) / 2.0;

    var total_w: f64 = 0.0;
    var i: usize = hints.len;
    while (i > 0) {
        i -= 1;
        const hint = hints[i];
        const label = input_map.label(layout, hint.action);
        const desc_w = @as(f64, atlas.measureText(atl, hint.description));
        const gap_after_hint: f64 = if (i == 0) 0.0 else DESC_GAP;
        if (hint.shape == .circle) {
            total_w += CIRCLE_D + CIRCLE_GAP + desc_w + gap_after_hint;
        } else {
            const label_w = @as(f64, atlas.measureText(atl, label));
            const rr_w: f64 = label_w + RR_PAD;
            total_w += rr_w + RR_GAP + desc_w + gap_after_hint;
        }
    }

    var x: f64 = screen_width_f - MARGIN_R - total_w;

    i = hints.len;
    while (i > 0) {
        i -= 1;
        const hint = hints[i];
        const label = input_map.label(layout, hint.action);
        const desc_w = @as(f64, atlas.measureText(atl, hint.description));
        const button_color = footerButtonColour(theme, hint.primary);
        const label_color = footerButtonTextColour(theme, hint.primary);
        const gap_after_hint: f64 = if (i == 0) 0.0 else DESC_GAP;

        if (hint.shape == .circle) {
            if (layout == .playstation) {
                try widgets.drawPlayStationControllerHint(ctx, pixels, screen_width, x, cy, playStationGlyph(hint.action), hint.description, .circle, .filled, .launcher, 14.0, 0.0, button_color, label_color, button_color);
            } else {
                try widgets.drawControllerHint(ctx, pixels, screen_width, x, cy, label, hint.description, .circle, .filled, .launcher, 14.0, 0.0, button_color, label_color);
            }

            x += CIRCLE_D + CIRCLE_GAP + desc_w + gap_after_hint;
        } else {
            const label_w = @as(f64, atlas.measureText(atl, label));
            const rr_w: f64 = label_w + RR_PAD;
            try widgets.drawControllerHint(ctx, pixels, screen_width, x, cy, label, hint.description, .rounded_rect, .filled, .launcher, RR_PAD, 4.0, button_color, label_color);

            x += rr_w + RR_GAP + desc_w + gap_after_hint;
        }
    }
}

test "console list primary hint opens selected console" {
    const hints = getFooterHints(.console_list, false);
    try std.testing.expectEqual(@as(usize, 1), hints.len);
    try std.testing.expectEqualStrings("Open", hints[0].description);
}

test "flat console list primary hint opens selected console" {
    const hints = getFooterHints(.flat_console_list, false);
    try std.testing.expectEqualStrings("Open", hints[0].description);
}

test "flat rom browser omits back hint" {
    const hints = getFooterHints(.flat_rom_browse, false);
    try std.testing.expectEqual(@as(usize, 3), hints.len);
    for (hints) |hint| {
        try std.testing.expect(!std.mem.eql(u8, hint.description, "Back"));
    }
}

test "save browser footer stores logical actions for Load and Save" {
    const hints = getFooterHints(.save_browser, false);

    try std.testing.expectEqual(@as(usize, 4), hints.len);
    try std.testing.expectEqual(input_map.Action.confirm, hints[0].action);
    try std.testing.expectEqualStrings("Load", hints[0].description);
    try std.testing.expect(hints[0].primary);
    try std.testing.expectEqual(input_map.Action.secondary, hints[1].action);
    try std.testing.expectEqualStrings("Save", hints[1].description);
    try std.testing.expect(!hints[1].primary);
    try std.testing.expectEqual(input_map.Action.back, hints[2].action);
    try std.testing.expectEqualStrings("Back", hints[2].description);
    try std.testing.expectEqual(input_map.Action.auxiliary, hints[3].action);
    try std.testing.expectEqualStrings("Delete", hints[3].description);
}

test "footer labels follow layout while descriptions stay fixed" {
    const hints = getFooterHints(.save_browser, false);
    try std.testing.expectEqualStrings("Load", hints[0].description);
    try std.testing.expectEqualStrings("Save", hints[1].description);
    try std.testing.expectEqualStrings("×", input_map.label(.playstation, hints[0].action));
    try std.testing.expectEqualStrings("△", input_map.label(.playstation, hints[1].action));
    try std.testing.expectEqualStrings("A", input_map.label(.nintendo, hints[0].action));
    try std.testing.expectEqualStrings("Y", input_map.label(.nintendo, hints[1].action));
}

test "PlayStation footer renders vector face symbols" {
    const theme: theme_mod.Theme = .{ .background = 0xff101010, .foreground = 0xfff0f0f0, .accent = 0xffe94560 };
    var pixels: [752 * 560]z2d.pixel.ARGB = undefined;
    @memset(&pixels, ui.argbFromU32(theme.background));
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = &pixels, .width = 752, .height = 560 } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();

    try drawFooter(&ctx, std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&pixels)), 752, .save_browser, theme, false, .playstation, 0.0);

    const hints = getFooterHints(.save_browser, false);
    const center_xs = [_]usize{ 283, 421, 538, 655 };
    const glyph_color = ui.argbFromU32(theme.background);
    for (hints, center_xs) |hint, center_x| {
        _ = playStationGlyph(hint.action);
        var glyph_pixels: usize = 0;
        for (524..541) |y| {
            for (center_x - 10..center_x + 11) |x| glyph_pixels += @intFromBool(std.meta.eql(glyph_color, pixels[y * 752 + x]));
        }
        try std.testing.expect(glyph_pixels > 2);
    }
}

test "PlayStation footer maps every semantic action to its glyph" {
    const actions = [_]input_map.Action{ .confirm, .back, .secondary, .auxiliary };
    const glyphs = [_]widgets.PlayStationGlyph{ .cross, .circle, .triangle, .square };
    for (actions, glyphs) |action, glyph| try std.testing.expectEqual(glyph, playStationGlyph(action));
}

test "Nintendo footer renders atlas labels inside filled buttons" {
    const theme: theme_mod.Theme = .{ .background = 0xff101010, .foreground = 0xfff0f0f0, .accent = 0xffe94560 };
    var pixels: [752 * 560]z2d.pixel.ARGB = undefined;
    @memset(&pixels, ui.argbFromU32(theme.background));
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = &pixels, .width = 752, .height = 560 } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();

    try drawFooter(&ctx, std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&pixels)), 752, .save_browser, theme, false, .nintendo, 0.0);

    const atl = atlas.getAtlas(.regular, FONT_SIZE);
    const hints = getFooterHints(.save_browser, false);
    var total_w: f64 = 0.0;
    var i: usize = hints.len;
    while (i > 0) {
        i -= 1;
        total_w += CIRCLE_D + CIRCLE_GAP + @as(f64, atlas.measureText(atl, hints[i].description)) + if (i == 0) 0.0 else DESC_GAP;
    }
    const first_center_x: usize = @intFromFloat(@as(f64, @floatFromInt(device.config.screen_width)) - MARGIN_R - total_w + CIRCLE_R + CIRCLE_ADJ);
    const center_y: usize = FOOTER_HEIGHT / 2;
    const label_color = ui.argbFromU32(footerButtonTextColour(theme, true));
    var label_pixels: usize = 0;
    for (center_y - 8..center_y + 9) |y| {
        for (first_center_x - 8..first_center_x + 9) |x| {
            if (std.meta.eql(label_color, pixels[y * 752 + x])) label_pixels += 1;
        }
    }
    try std.testing.expect(label_pixels > 0);
}
