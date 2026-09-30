//! Builds and renders launcher footer controls.

const std = @import("std");
const z2d = @import("z2d");
const device = @import("device");
const Layout = @import("ui_layout");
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
    save_states,
    save_states_restore,
    save_states_committed,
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
    return getFooterHintsForLayout(screen, recents_exist, .nintendo);
}

/// Returns screen hints with labels and glyphs for the active face-button layout.
pub fn getFooterHintsForLayout(screen: ScreenKind, recents_exist: bool, layout: input_map.ButtonLayout) []const ButtonHint {
    _ = layout;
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
        },
        .flat_rom_browse => return &.{
            .{ .action = .confirm, .description = "Play", .shape = .circle, .primary = true },
            .{ .action = .secondary, .description = "Reset", .shape = .circle },
        },
        .rom_browse => return &.{
            .{ .action = .confirm, .description = "Play", .shape = .circle, .primary = true },
            .{ .action = .secondary, .description = "Reset", .shape = .circle },
            .{ .action = .back, .description = "Back", .shape = .circle },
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
        .save_states => return &.{
            .{ .action = .confirm, .description = "Save", .shape = .circle, .primary = true },
            .{ .action = .back, .description = "Close", .shape = .circle },
        },
        .save_states_restore => return &.{
            .{ .action = .confirm, .description = "Load", .shape = .circle, .primary = true },
            .{ .action = .back, .description = "Close", .shape = .circle },
        },
        .save_states_committed => return &.{
            .{ .action = .confirm, .description = "Load", .shape = .circle, .primary = true },
            .{ .action = .auxiliary, .description = "Delete", .shape = .circle },
            .{ .action = .back, .description = "Close", .shape = .circle },
        },
    }
}

/// Draws themed controls in framebuffer coordinates.
pub fn drawFooter(ctx: *z2d.Context, pixels: []u32, screen_width: u32, screen: ScreenKind, theme: theme_mod.Theme, recents_exist: bool, layout: input_map.ButtonLayout, footer_y_offset: f64) !void {
    return drawFooterScaled(ctx, pixels, screen_width, screen, theme, recents_exist, layout, footer_y_offset, Layout.init(device.config.screen_width, device.config.screen_height, null, device.config.default_ui_scale));
}

const FooterGeometry = struct { top: u32, center_y: f64, right: f64, font_size: u32, circle_diameter: f64 };

fn footerGeometry(layout: Layout) FooterGeometry {
    const scale = @as(f64, @floatFromInt(layout.scale)) / 2.0;
    const top = layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height);
    return .{
        .top = top,
        .center_y = @as(f64, @floatFromInt(top)) + @as(f64, @floatFromInt(layout.px(Layout.footer_height))) / 2.0,
        .right = @as(f64, @floatFromInt(layout.origin_x + layout.px(layout.viewport_width))) - MARGIN_R * scale,
        .font_size = layout.px(14),
        .circle_diameter = CIRCLE_D * scale,
    };
}

test "footer geometry preserves Flip and scales Brick inside viewport" {
    const flip = footerGeometry(Layout.init(752, 560, null, 2));
    try std.testing.expectEqual(@as(u32, 504), flip.top);
    try std.testing.expectEqual(@as(f64, 532), flip.center_y);
    try std.testing.expectEqual(@as(f64, 740), flip.right);
    try std.testing.expectEqual(@as(u32, 28), flip.font_size);
    try std.testing.expectEqual(@as(f64, 32), flip.circle_diameter);
    const brick = footerGeometry(Layout.init(1024, 768, null, 3));
    try std.testing.expectEqual(@as(u32, 684), brick.top);
    try std.testing.expectEqual(@as(f64, 726), brick.center_y);
    try std.testing.expectEqual(@as(f64, 1005), brick.right);
    try std.testing.expectEqual(@as(u32, 42), brick.font_size);
    try std.testing.expectEqual(@as(f64, 48), brick.circle_diameter);
}

const HintPlan = struct { count: usize, gap: f64, width: f64 };

fn hintWidth(hints: []const ButtonHint, button_layout: input_map.ButtonLayout, atl: *const atlas.Atlas, scale: f64, gap: f64) f64 {
    var width: f64 = 0;
    for (hints, 0..) |hint, i| {
        const desc_w: f64 = atlas.measureText(atl, hint.description);
        const button_w = if (hint.shape == .circle)
            CIRCLE_D * scale
        else
            @as(f64, atlas.measureText(atl, input_map.label(button_layout, hint.action))) + RR_PAD * scale;
        width += button_w + (if (hint.shape == .circle) CIRCLE_GAP else RR_GAP) * scale + desc_w;
        if (i != 0) width += gap;
    }
    return width;
}

fn planHints(hints: []const ButtonHint, button_layout: input_map.ButtonLayout, atl: *const atlas.Atlas, ui_layout: Layout) HintPlan {
    return planHintsReserved(hints, button_layout, atl, ui_layout, 0);
}

fn planHintsReserved(hints: []const ButtonHint, button_layout: input_map.ButtonLayout, atl: *const atlas.Atlas, ui_layout: Layout, reserved: f64) HintPlan {
    const scale = @as(f64, @floatFromInt(ui_layout.scale)) / 2.0;
    const available = @as(f64, @floatFromInt(ui_layout.px(ui_layout.viewport_width))) - 2.0 * MARGIN_R * scale - reserved;
    var count = hints.len;
    var gap = DESC_GAP * scale;
    while (true) {
        const width = hintWidth(hints[0..count], button_layout, atl, scale, gap);
        if (width <= available or count == 1) return .{ .count = count, .gap = gap, .width = width };
        if (gap > 0) {
            gap = 0;
        } else {
            count -= 1;
        }
    }
}

/// Draws footer hints using the shared native-resolution viewport.
pub fn drawFooterScaled(ctx: *z2d.Context, pixels: []u32, screen_width: u32, screen: ScreenKind, theme: theme_mod.Theme, recents_exist: bool, layout: input_map.ButtonLayout, footer_y_offset: f64, ui_layout: Layout) !void {
    return drawFooterWithResume(ctx, pixels, screen_width, screen, theme, recents_exist, layout, footer_y_offset, ui_layout, false);
}

/// Draws screen controls and a left-aligned MENU Resume hint when resume is available.
pub fn drawFooterWithResume(ctx: *z2d.Context, pixels: []u32, screen_width: u32, screen: ScreenKind, theme: theme_mod.Theme, recents_exist: bool, layout: input_map.ButtonLayout, footer_y_offset: f64, ui_layout: Layout, resume_available: bool) !void {
    const metrics = .{ .footer_font = ui_layout.px(14), .footer_top = ui_layout.origin_y + ui_layout.px(ui_layout.viewport_height - Layout.footer_height) };
    const scale = @as(f64, @floatFromInt(ui_layout.scale)) / 2.0;
    const atl = atlas.getAtlas(.regular, @floatFromInt(metrics.footer_font));

    // Convert framebuffer dimensions into footer coordinates.
    const footer_y: f64 = @as(f64, @floatFromInt(metrics.footer_top)) + footer_y_offset;
    const viewport_right: f64 = @floatFromInt(ui_layout.origin_x + ui_layout.px(ui_layout.viewport_width));

    const hints = getFooterHintsForLayout(screen, recents_exist, layout);
    const cy: f64 = footer_y + @as(f64, @floatFromInt(ui_layout.px(Layout.footer_height))) / 2.0;

    const resume_width = if (resume_available)
        @as(f64, atlas.measureText(atl, "MENU")) + 10.0 * scale + RR_GAP * scale + @as(f64, atlas.measureText(atl, "Resume"))
    else
        0.0;
    const reserved = if (resume_available) resume_width + (MARGIN_L - MARGIN_R + DESC_GAP) * scale else 0.0;
    if (resume_available) {
        const left = @as(f64, @floatFromInt(ui_layout.origin_x)) + MARGIN_L * scale;
        try widgets.drawLauncherHintScaled(ctx, pixels, screen_width, left, cy, "MENU", null, "Resume", .rounded_rect, 10.0, 5.0, theme.foreground, theme.background, theme.foreground, ui_layout.scale);
    }
    const plan = planHintsReserved(hints, layout, atl, ui_layout, reserved);
    var x: f64 = viewport_right - MARGIN_R * scale - plan.width;

    var i = plan.count;

    while (i > 0) {
        i -= 1;
        const hint = hints[i];
        const label = input_map.label(layout, hint.action);
        const desc_w = @as(f64, atlas.measureText(atl, hint.description));
        const button_color = footerButtonColour(theme, hint.primary);
        const label_color = footerButtonTextColour(theme, hint.primary);
        const gap_after_hint: f64 = if (i == 0) 0.0 else plan.gap;

        if (hint.shape == .circle) {
            try widgets.drawLauncherHintScaled(ctx, pixels, screen_width, x, cy, if (layout == .playstation) null else label, if (layout == .playstation) playStationGlyph(hint.action) else null, hint.description, .circle, 14.0, 0.0, button_color, label_color, button_color, ui_layout.scale);

            x += (CIRCLE_D + CIRCLE_GAP) * scale + desc_w + gap_after_hint;
        } else {
            const label_w = @as(f64, atlas.measureText(atl, label));
            const rr_w: f64 = label_w + RR_PAD * scale;
            try widgets.drawLauncherHintScaled(ctx, pixels, screen_width, x, cy, label, null, hint.description, .rounded_rect, RR_PAD, 4.0, button_color, label_color, button_color, ui_layout.scale);

            x += rr_w + RR_GAP * scale + desc_w + gap_after_hint;
        }
    }
}

test "Brick save-state footer pixels fit inside its viewport" {
    const layout = Layout.init(1024, 768, null, 3);
    const theme: theme_mod.Theme = .{ .background = 0xff101010, .foreground = 0xfff0f0f0, .accent = 0xffe94560 };
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, @as(usize, layout.screen_width) * layout.screen_height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, ui.argbFromU32(theme.background));
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = pixels, .width = @intCast(layout.screen_width), .height = @intCast(layout.screen_height) } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();
    const pixel_words = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(pixels));
    try drawFooterScaled(&ctx, pixel_words, layout.screen_width, .save_states, theme, false, .nintendo, 0, layout);
    var min_x: u32 = layout.screen_width;
    var max_x: u32 = 0;
    var count: usize = 0;
    for (pixels, 0..) |pixel, index| {
        if (std.meta.eql(pixel, ui.argbFromU32(theme.background))) continue;
        const x: u32 = @intCast(index % @as(usize, layout.screen_width));
        min_x = @min(min_x, x);
        max_x = @max(max_x, x);
        count += 1;
    }
    try std.testing.expect(count > 500);
    try std.testing.expect(min_x > layout.origin_x);
    try std.testing.expect(max_x < layout.origin_x + layout.px(layout.viewport_width));
}

test "constrained 3x footer pixels fit inside its viewport" {
    const layout = Layout{ .screen_width = 640, .screen_height = 720, .scale = 3, .viewport_width = 213, .viewport_height = 240, .origin_x = 0, .origin_y = 0 };
    const hints = getFooterHintsForLayout(.save_states, false, .nintendo);
    const atl = atlas.getAtlas(.regular, 42);
    const plan = planHints(hints, .nintendo, atl, layout);
    try std.testing.expectEqual(@as(usize, 2), plan.count);
    try std.testing.expect(plan.gap > 0);
    try std.testing.expect(hints[0].primary);
    const theme: theme_mod.Theme = .{ .background = 0xff101010, .foreground = 0xfff0f0f0, .accent = 0xffe94560 };
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, @as(usize, layout.screen_width) * layout.screen_height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, ui.argbFromU32(theme.background));
    var surface = z2d.Surface{ .image_surface_argb = .{ .buf = pixels, .width = @intCast(layout.screen_width), .height = @intCast(layout.screen_height) } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();
    const pixel_words = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(pixels));
    try drawFooterScaled(&ctx, pixel_words, layout.screen_width, .save_states, theme, false, .nintendo, 0, layout);
    var min_x: u32 = layout.screen_width;
    var max_x: u32 = 0;
    var count: usize = 0;
    for (pixels, 0..) |pixel, index| {
        if (std.meta.eql(pixel, ui.argbFromU32(theme.background))) continue;
        const x: u32 = @intCast(index % @as(usize, layout.screen_width));
        min_x = @min(min_x, x);
        max_x = @max(max_x, x);
        count += 1;
    }
    try std.testing.expect(count > 500);
    try std.testing.expect(min_x > layout.origin_x);
    try std.testing.expect(max_x < layout.origin_x + layout.px(layout.viewport_width));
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
    try std.testing.expectEqual(@as(usize, 2), hints.len);
    for (hints) |hint| {
        try std.testing.expect(!std.mem.eql(u8, hint.description, "Back"));
    }
}

test "PlayStation footer maps every semantic action to its glyph" {
    const actions = [_]input_map.Action{ .confirm, .back, .secondary, .auxiliary };
    const glyphs = [_]widgets.PlayStationGlyph{ .cross, .circle, .triangle, .square };
    for (actions, glyphs) |action, glyph| try std.testing.expectEqual(glyph, playStationGlyph(action));
}

test "Save States pending footer shows close and save" {
    const hints = getFooterHintsForLayout(.save_states, false, .nintendo);
    const actions = [_]input_map.Action{ .confirm, .back };
    const descriptions = [_][]const u8{ "Save", "Close" };

    try std.testing.expectEqual(actions.len, hints.len);
    for (hints, actions, descriptions, 0..) |hint, action, description, index| {
        try std.testing.expectEqual(action, hint.action);
        try std.testing.expectEqualStrings(description, hint.description);
        try std.testing.expectEqual(index == 0, hint.primary);
    }
}

test "Save States committed PlayStation footer omits the save action" {
    const hints = getFooterHintsForLayout(.save_states_committed, false, .playstation);
    const actions = [_]input_map.Action{ .confirm, .auxiliary, .back };
    const descriptions = [_][]const u8{ "Load", "Delete", "Close" };

    try std.testing.expectEqual(actions.len, hints.len);
    for (hints, actions, descriptions, 0..) |hint, action, description, index| {
        try std.testing.expectEqual(action, hint.action);
        try std.testing.expectEqualStrings(description, hint.description);
        try std.testing.expectEqual(index == 0, hint.primary);
    }
}

test "Save States Restore footer shows only close and load" {
    const hints = getFooterHintsForLayout(.save_states_restore, false, .playstation);
    const actions = [_]input_map.Action{ .confirm, .back };
    const descriptions = [_][]const u8{ "Load", "Close" };

    try std.testing.expectEqual(actions.len, hints.len);
    for (hints, actions, descriptions, 0..) |hint, action, description, index| {
        try std.testing.expectEqual(action, hint.action);
        try std.testing.expectEqualStrings(description, hint.description);
        try std.testing.expectEqual(index == 0, hint.primary);
    }
}
