//! Exercises footer behavior and regression cases.

const subject = @import("footer.zig");
const ButtonHint = subject.ButtonHint;
const CIRCLE_D = subject.TestAccess.CIRCLE_D;
const CIRCLE_GAP = subject.TestAccess.CIRCLE_GAP;
const CIRCLE_R = subject.TestAccess.CIRCLE_R;
const DESC_GAP = subject.TestAccess.DESC_GAP;
const FOOTER_HEIGHT = subject.FOOTER_HEIGHT;
const HintPlan = subject.TestAccess.HintPlan;
const Layout = subject.TestAccess.Layout;
const MARGIN = subject.MARGIN;
const atlas = subject.TestAccess.atlas;
const device = subject.TestAccess.device;
const drawFooter = subject.drawFooter;
const drawFooterScaled = subject.drawFooterScaled;
const drawFooterWithResume = subject.drawFooterWithResume;
const footerButtonColour = subject.TestAccess.footerButtonColour;
const footerButtonTextColour = subject.TestAccess.footerButtonTextColour;
const getFooterHints = subject.getFooterHints;
const getFooterHintsForLayout = subject.getFooterHintsForLayout;
const input_map = subject.TestAccess.input_map;
const planHintsReserved = subject.TestAccess.planHintsReserved;
const playStationGlyph = subject.TestAccess.playStationGlyph;
const theme_mod = subject.TestAccess.theme_mod;
const ui = subject.TestAccess.ui;
const widgets = subject.TestAccess.widgets;
const z2d = subject.TestAccess.z2d;

const std = @import("std");

const FONT_SIZE: f32 = 28;

const CIRCLE_ADJ: f64 = -1.0;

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
    const first_hint_x = @as(f64, @floatFromInt(device.config.screen_width)) - MARGIN - total_w;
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
    const first_hint_x = @as(f64, @floatFromInt(device.config.screen_width)) - MARGIN - total_w;
    const secondary_center_x: usize = @intFromFloat(first_hint_x + CIRCLE_R + CIRCLE_ADJ);

    try drawFooter(&ctx, packed_pixels, 752, .console_list, theme, true, .nintendo, 0.0);
    const zero_bounds = footerVisualBounds(&pixels, ui.argbFromU32(theme.foreground), secondary_center_x) orelse return error.ExpectedFooterControls;

    @memset(&pixels, ui.argbFromU32(theme.background));
    try drawFooter(&ctx, packed_pixels, 752, .console_list, theme, true, .nintendo, 8.0);
    const displaced_bounds = footerVisualBounds(&pixels, ui.argbFromU32(theme.foreground), secondary_center_x) orelse return error.ExpectedFooterControls;

    try std.testing.expectEqual(zero_bounds.min_y + 8, displaced_bounds.min_y);
    try std.testing.expectEqual(zero_bounds.max_y + 8, displaced_bounds.max_y);
}

const FooterGeometry = struct { top: u32, center_y: f64, right: f64, font_size: u32, circle_diameter: f64 };

fn footerGeometry(layout: Layout) FooterGeometry {
    const scale = @as(f64, @floatFromInt(layout.scale)) / 2.0;
    const top = layout.origin_y + layout.px(layout.viewport_height - Layout.footer_height);
    return .{
        .top = top,
        .center_y = @as(f64, @floatFromInt(top)) + @as(f64, @floatFromInt(layout.px(Layout.footer_height))) / 2.0,
        .right = @as(f64, @floatFromInt(layout.origin_x + layout.px(layout.viewport_width))) - MARGIN * scale,
        .font_size = layout.px(14),
        .circle_diameter = CIRCLE_D * scale,
    };
}

test "footer geometry preserves Flip and scales 1024x768 layout inside viewport" {
    const flip = footerGeometry(Layout.init(752, 560, null, 2));
    try std.testing.expectEqual(@as(u32, 504), flip.top);
    try std.testing.expectEqual(@as(f64, 532), flip.center_y);
    try std.testing.expectEqual(@as(f64, 740), flip.right);
    try std.testing.expectEqual(@as(u32, 28), flip.font_size);
    try std.testing.expectEqual(@as(f64, 32), flip.circle_diameter);
    const large = footerGeometry(Layout.init(1024, 768, null, 3));
    try std.testing.expectEqual(@as(u32, 684), large.top);
    try std.testing.expectEqual(@as(f64, 726), large.center_y);
    try std.testing.expectEqual(@as(f64, 1005), large.right);
    try std.testing.expectEqual(@as(u32, 42), large.font_size);
    try std.testing.expectEqual(@as(f64, 48), large.circle_diameter);
}

fn planHints(hints: []const ButtonHint, button_layout: input_map.ButtonLayout, atl: *const atlas.Atlas, ui_layout: Layout) HintPlan {
    return planHintsReserved(hints, button_layout, atl, ui_layout, 0);
}

test "1024x768 layout save-state footer pixels fit inside its viewport" {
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

test "resume hint sits at the same left margin as the right-hand hints" {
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
    try drawFooterWithResume(&ctx, packed_pixels, 752, .console_list, theme, true, .nintendo, 0.0, Layout.init(752, 560, null, 2), true);
    var min_x: usize = 752;
    for (pixels, 0..) |pixel, i| {
        if (std.meta.eql(pixel, ui.argbFromU32(theme.background))) continue;
        min_x = @min(min_x, 751 - (i % 752));
    }
    try std.testing.expect(min_x >= @as(usize, @intFromFloat(MARGIN)) - 1 and min_x <= @as(usize, @intFromFloat(MARGIN)) + 1);
}

test "theme browser shows Lights only on devices with RGB lights" {
    const plain = subject.themeBrowserHints(false);
    try std.testing.expectEqual(@as(usize, 2), plain.len);
    try std.testing.expectEqualStrings("Apply", plain[0].description);
    try std.testing.expectEqualStrings("Back", plain[1].description);
    const lit = subject.themeBrowserHints(true);
    try std.testing.expectEqual(@as(usize, 3), lit.len);
    try std.testing.expectEqual(subject.ButtonHint{ .action = .confirm, .description = "Apply", .shape = .circle, .primary = true }, lit[0]);
    try std.testing.expectEqual(subject.ButtonHint{ .action = .secondary, .description = "Lights", .shape = .circle }, lit[1]);
    try std.testing.expectEqualStrings("Back", lit[2].description);
}
