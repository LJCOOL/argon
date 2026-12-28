//! Re-exports frame state and screen renderers.

const render_frame = @import("render_frame");
const UiLayout = render_frame.Layout;
const render_theme_browser = @import("screens/theme_browser/render.zig");
const render_system_settings = @import("screens/system_settings/render.zig");
const render_console_list = @import("screens/console_list/render.zig");
const render_rom_browse = @import("screens/rom_browse/render.zig");
const render_button_layout = @import("screens/button_layout/render.zig");
const footer = @import("footer");
const ctx_mod = @import("input_dispatch");
const screen_mod = @import("screen");
const browse = @import("browse");
const launcher_transition = @import("launcher_transition");

const Ctx = ctx_mod.Ctx;

/// Shared frame data borrowed by launcher screen renderers.
pub const Frame = render_frame.Frame;

/// Active caller-owned frame storage borrowed by screen renderers.
pub const frame = &render_frame.frame;
/// Launcher font size in pixels.
pub const FONT_SIZE = render_frame.FONT_SIZE;
/// Font ascent adjustment in pixels.
pub const FONT_ASCENT_OFFSET = render_frame.FONT_ASCENT_OFFSET;
/// Progress-bar horizontal margin in pixels.
pub const BAR_MARGIN_X = render_frame.BAR_MARGIN_X;
/// Progress-bar corner radius in pixels.
pub const BAR_RADIUS = render_frame.BAR_RADIUS;

/// Maps the active screen to list width and coverflow travel distance.
pub fn transitionLayout(ctx: *const Ctx, layout: UiLayout) launcher_transition.Layout {
    const metrics = render_frame.LauncherMetrics.init(layout);
    const travel = launcher_transition.Layout{
        .list_width = metrics.clip_right - metrics.clip_left,
        .header_travel = metrics.header_travel,
        .footer_travel = metrics.footer_travel,
    };
    return switch (ctx.screen) {
        .rom_browse => switch (ctx.view_mode) {
            .list => travel,
            .vertical_coverflow => .{
                .list_width = metrics.vertical_list_right - metrics.clip_left,
                .coverflow_height = @floatFromInt(layout.px(layout.viewport_height)),
                .header_travel = metrics.header_travel,
                .footer_travel = metrics.footer_travel,
            },
            .horizontal_coverflow => .{
                .list_width = 0.0,
                .coverflow_height = @floatFromInt(layout.px(layout.viewport_height)),
                .header_travel = metrics.header_travel,
                .footer_travel = metrics.footer_travel,
            },
        },
        else => travel,
    };
}

/// Maps the active screen and browse projection to a footer rendering variant.
pub fn screenKind(ctx: *Ctx) footer.ScreenKind {
    return switch (ctx.screen) {
        .console_list => .console_list,
        .rom_browse => |state| if (state.consoles.len == 0 and !state.is_recents and state.root_roms == null)
            .flat_rom_browse
        else if (state.consoles.len == 0 and !state.is_recents and state.selected < state.roms.len and browse.isConsoleFolderEntry(ctx.systems, state.roms[state.selected]))
            .flat_console_list
        else
            .rom_browse,
        .system_settings => .system_settings,
        .theme_browser => .theme_browser,
        .button_layout, .animations, .font => .button_layout,
    };
}

/// Renders theme-browser payload into the shared frame.
pub const renderThemeBrowser = render_theme_browser.render;
/// Renders the theme-browser breadcrumb into the shared frame.
pub const renderThemeBrowserBreadcrumb = render_theme_browser.renderThemeBrowserBreadcrumb;
/// Renders system-settings payload into the shared frame.
pub const renderSystemSettings = render_system_settings.render;
/// Renders the system-settings breadcrumb into the shared frame.
pub const renderSystemSettingsBreadcrumb = render_system_settings.renderSystemSettingsBreadcrumb;
/// Renders button-layout payload into the shared frame.
pub const renderButtonLayout = render_button_layout.render;
/// Renders the button-layout breadcrumb into the shared frame.
pub const renderButtonLayoutBreadcrumb = render_button_layout.renderButtonLayoutBreadcrumb;
/// Renders animation options into the shared frame.
pub const renderAnimations = @import("screens/animations/render.zig").render;
/// Renders the animation preference breadcrumb.
pub const renderAnimationsBreadcrumb = @import("screens/animations/render.zig").renderAnimationsBreadcrumb;
/// Renders console-list payload into the shared frame.
pub const renderConsoleList = render_console_list.render;
/// Renders the console-list breadcrumb into the shared frame.
pub const renderConsoleListBreadcrumb = render_console_list.renderConsoleListBreadcrumb;
/// Renders ROM-browse payload into the shared frame.
pub const renderRomBrowse = render_rom_browse.render;
/// Builds the active ROM cover card plan for hardware composition.
pub const buildRomBrowseArtPlan = render_rom_browse.buildArtPlan;
/// Renders the ROM-browser breadcrumb into the shared frame.
pub const renderRomBrowseBreadcrumb = render_rom_browse.renderRomBrowseBreadcrumb;

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Ctx = ModuleTestOwner.Ctx;
    /// Provides the original declaration for regression tests.
    pub const UiLayout = ModuleTestOwner.UiLayout;
    /// Provides the original declaration for regression tests.
    pub const launcher_transition = ModuleTestOwner.launcher_transition;
} else struct {};

/// Renders the bundled font selector.
pub const renderFont = @import("screens/font/render.zig").render;
/// Renders the font selector breadcrumb.
pub const renderFontBreadcrumb = @import("screens/font/render.zig").renderFontBreadcrumb;
