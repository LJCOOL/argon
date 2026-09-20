//! Re-exports frame state and screen renderers.

const std = @import("std");
const device = @import("device");
const render_frame = @import("render_frame");
const render_theme_browser = @import("screens/theme_browser/render.zig");
const render_system_settings = @import("screens/system_settings/render.zig");
const render_console_list = @import("screens/console_list/render.zig");
const render_save_browser = @import("screens/save_browser/render.zig");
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

test "ROM transition layout follows the active browse view" {
    var ctx = Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = null,
        .saved_theme = .{},
        .view_mode = .list,
        .osd_last_read = 0,
        .brt_osd_last_read = 0,
        .screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .selected = 0,
            .scroll = 0,
            .is_recents = false,
            .root_roms = null,
            .root_selected = 0,
            .root_scroll = 0,
        } },
    });
    defer ctx.deinit();

    ctx.view_mode = .list;
    try std.testing.expectEqual(
        launcher_transition.Layout{ .list_width = 752.0, .media_width = 0.0 },
        transitionLayout(&ctx),
    );
    ctx.view_mode = .vertical_art;
    try std.testing.expectEqual(
        launcher_transition.Layout{ .list_width = 452.0, .media_width = 300.0 },
        transitionLayout(&ctx),
    );
    ctx.view_mode = .horizontal_coverflow;
    try std.testing.expectEqual(
        launcher_transition.Layout{ .list_width = 0.0, .media_width = 0.0, .coverflow_height = 560.0 },
        transitionLayout(&ctx),
    );

    const slots = try std.testing.allocator.alloc(screen_mod.SlotEntry, 1);
    slots[0] = .{ .slot_number = 1, .is_occupied = false };
    ctx.screen = .{ .save_browser = .{
        .caller = undefined,
        .selected_slot = 0,
        .scroll = 0,
        .slots = slots,
    } };
    try std.testing.expectEqual(
        launcher_transition.Layout{ .list_width = 0.0, .media_width = 0.0, .coverflow_height = 560.0 },
        transitionLayout(&ctx),
    );
}

/// Maps the active screen to panel widths and coverflow travel distance.
pub fn transitionLayout(ctx: *const Ctx) launcher_transition.Layout {
    return switch (ctx.screen) {
        .rom_browse => switch (ctx.view_mode) {
            .list => .{ .list_width = 752.0, .media_width = 0.0 },
            .horizontal_coverflow => .{
                .list_width = 0.0,
                .media_width = 0.0,
                .coverflow_height = @floatFromInt(device.config.screen_height),
            },
            .vertical_art => .{ .list_width = 452.0, .media_width = 300.0 },
        },
        .save_browser => .{
            .list_width = 0.0,
            .media_width = 0.0,
            .coverflow_height = @floatFromInt(device.config.screen_height),
        },
        else => .{ .list_width = 752.0, .media_width = 0.0 },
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
        .button_layout => .button_layout,
        .save_browser => .save_browser,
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
/// Renders console-list payload into the shared frame.
pub const renderConsoleList = render_console_list.render;
/// Renders the console-list breadcrumb into the shared frame.
pub const renderConsoleListBreadcrumb = render_console_list.renderConsoleListBreadcrumb;
/// Renders save-browser payload into the shared frame.
pub const renderSaveBrowser = render_save_browser.render;
/// Renders the save-state screenshot zoom above launcher chrome.
pub const renderSaveBrowserTransition = render_save_browser.renderTransition;
/// Renders the save-browser breadcrumb into the shared frame.
pub const renderSaveBrowserBreadcrumb = render_save_browser.renderSaveBrowserBreadcrumb;
/// Renders ROM-browse payload into the shared frame.
pub const renderRomBrowse = render_rom_browse.render;
/// Renders the ROM-browser breadcrumb into the shared frame.
pub const renderRomBrowseBreadcrumb = render_rom_browse.renderRomBrowseBreadcrumb;
