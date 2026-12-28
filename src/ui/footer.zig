//! Builds and renders launcher footer controls.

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

/// Left and right footer margin in framebuffer pixels; matches the header.
pub const MARGIN: f64 = 12.0;

const CIRCLE_R: f64 = 16.0;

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

/// Returns theme browser hints, with a Lights toggle on devices that have RGB lights.
pub fn themeBrowserHints(rgb_lights: bool) []const ButtonHint {
    return if (rgb_lights) &.{
        .{ .action = .confirm, .description = "Apply", .shape = .circle, .primary = true },
        .{ .action = .secondary, .description = "Lights", .shape = .circle },
        .{ .action = .back, .description = "Back", .shape = .circle },
    } else &.{
        .{ .action = .confirm, .description = "Apply", .shape = .circle, .primary = true },
        .{ .action = .back, .description = "Back", .shape = .circle },
    };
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
        .theme_browser => return themeBrowserHints(device.config.capabilities.rgb_lights),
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

fn planHintsReserved(hints: []const ButtonHint, button_layout: input_map.ButtonLayout, atl: *const atlas.Atlas, ui_layout: Layout, reserved: f64) HintPlan {
    const scale = @as(f64, @floatFromInt(ui_layout.scale)) / 2.0;
    const available = @as(f64, @floatFromInt(ui_layout.px(ui_layout.viewport_width))) - 2.0 * MARGIN * scale - reserved;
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
    const reserved = if (resume_available) resume_width + DESC_GAP * scale else 0.0;
    if (resume_available) {
        const left = @as(f64, @floatFromInt(ui_layout.origin_x)) + MARGIN * scale;
        try widgets.drawLauncherHintScaled(ctx, pixels, screen_width, left, cy, "MENU", null, "Resume", .rounded_rect, 10.0, 5.0, theme.foreground, theme.background, theme.foreground, ui_layout.scale);
    }
    const plan = planHintsReserved(hints, layout, atl, ui_layout, reserved);
    var x: f64 = viewport_right - MARGIN * scale - plan.width;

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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const CIRCLE_D = ModuleTestOwner.CIRCLE_D;
    /// Provides the original declaration for regression tests.
    pub const CIRCLE_GAP = ModuleTestOwner.CIRCLE_GAP;
    /// Provides the original declaration for regression tests.
    pub const CIRCLE_R = ModuleTestOwner.CIRCLE_R;
    /// Provides the original declaration for regression tests.
    pub const DESC_GAP = ModuleTestOwner.DESC_GAP;
    /// Provides the original declaration for regression tests.
    pub const HintPlan = ModuleTestOwner.HintPlan;
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const footerButtonColour = ModuleTestOwner.footerButtonColour;
    /// Provides the original declaration for regression tests.
    pub const footerButtonTextColour = ModuleTestOwner.footerButtonTextColour;
    /// Provides the original declaration for regression tests.
    pub const input_map = ModuleTestOwner.input_map;
    /// Provides the original declaration for regression tests.
    pub const planHintsReserved = ModuleTestOwner.planHintsReserved;
    /// Provides the original declaration for regression tests.
    pub const playStationGlyph = ModuleTestOwner.playStationGlyph;
    /// Provides the original declaration for regression tests.
    pub const theme_mod = ModuleTestOwner.theme_mod;
    /// Provides the original declaration for regression tests.
    pub const ui = ModuleTestOwner.ui;
    /// Provides the original declaration for regression tests.
    pub const widgets = ModuleTestOwner.widgets;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
