//! Exercises render dispatch behavior and regression cases.

const subject = @import("render_dispatch.zig");
const Ctx = subject.TestAccess.Ctx;
const UiLayout = subject.TestAccess.UiLayout;
const launcher_transition = subject.TestAccess.launcher_transition;
const transitionLayout = subject.transitionLayout;

const std = @import("std");

test "ROM transition layout follows the active browse view" {
    var ctx = Ctx.init(.{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .in_fd_int = 0,
        .systems = &.{},
        .max_visible = 5,
        .theme = .{},
        .current_theme_name = .{},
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
        launcher_transition.Layout{ .list_width = 752.0 },
        transitionLayout(&ctx, UiLayout.init(752, 560, null, 2)),
    );
    ctx.view_mode = .horizontal_coverflow;
    try std.testing.expectEqual(
        launcher_transition.Layout{ .list_width = 0.0, .coverflow_height = 560.0 },
        transitionLayout(&ctx, UiLayout.init(752, 560, null, 2)),
    );
    ctx.view_mode = .vertical_coverflow;
    const layout = UiLayout.init(752, 560, null, 2);
    // The list panel ends 3/5 across, less an 8px gap, so it must travel that far to clear the screen.
    try std.testing.expectEqual(
        752.0 * 3.0 / 5.0 - @as(f64, @floatFromInt(layout.px(8))),
        transitionLayout(&ctx, layout).list_width,
    );
}
