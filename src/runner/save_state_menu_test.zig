//! Exercises save state menu behavior and regression cases.

const subject = @import("savestate/save_state_menu.zig");
const Action = subject.Action;
const Entry = subject.TestAccess.Entry;
const Menu = subject.Menu;
const UiLayout = subject.TestAccess.UiLayout;
const atlas = subject.TestAccess.atlas;
const device = subject.TestAccess.device;
const eventForButtonLayout = subject.eventForButtonLayout;
const footer = subject.TestAccess.footer;
const input = subject.TestAccess.input;
const interpolatedSelectionPosition = subject.TestAccess.interpolatedSelectionPosition;
const monotonicNs = subject.TestAccess.monotonicNs;
const physicalIndex = subject.TestAccess.physicalIndex;
const preview_height = subject.TestAccess.preview_height;
const preview_width = subject.TestAccess.preview_width;
const savestate = subject.TestAccess.savestate;
const selectionCardGeometry = subject.TestAccess.selectionCardGeometry;
const menuLayout = subject.TestAccess.menuLayout;
const selectedCardRect = subject.TestAccess.selectedCardRect;
const widgets = subject.TestAccess.widgets;
const selection_animation_duration_ns = subject.TestAccess.selection_animation_duration_ns;
const std = @import("std");
const transition_duration_ns = subject.TestAccess.transition_duration_ns;

const builtin = @import("builtin");
const buildEntries = subject.TestAccess.buildEntries;
const pendingIndex = subject.TestAccess.pendingIndex;

test "Save States omits Restore when none exists" {
    const entries = try buildEntries(std.testing.allocator, false, &.{}, true, &.{ 10, 9 });
    defer std.testing.allocator.free(entries);
    try std.testing.expectEqual(@as(usize, 3), entries.len);
    try std.testing.expect(entries[0] == .pending);
    try std.testing.expectEqual(@as(usize, 0), pendingIndex(false, 0));
}

test "Save States lists Restore first when it exists" {
    const entries = try buildEntries(std.testing.allocator, true, &.{}, true, &.{10});
    defer std.testing.allocator.free(entries);
    try std.testing.expectEqual(@as(usize, 3), entries.len);
    try std.testing.expect(entries[0] == .restore);
    try std.testing.expect(entries[1] == .pending);
    try std.testing.expectEqual(@as(usize, 1), pendingIndex(true, 0));
}

test "Save States with no Restore and no history holds only Pending" {
    const entries = try buildEntries(std.testing.allocator, false, &.{}, true, &.{});
    defer std.testing.allocator.free(entries);
    try std.testing.expectEqual(@as(usize, 1), entries.len);
    try std.testing.expect(entries[0] == .pending);
}

test "Save States refresh after commit without Restore lists only history" {
    const entries = try buildEntries(std.testing.allocator, false, &.{}, false, &.{ 11, 10 });
    defer std.testing.allocator.free(entries);
    try std.testing.expectEqual(@as(usize, 2), entries.len);
    try std.testing.expectEqual(Entry{ .saved = 11 }, entries[0]);
}

fn testMenu() !Menu {
    const slot_dir = try std.testing.allocator.dupeZ(u8, "test-slots");
    errdefer std.testing.allocator.free(slot_dir);
    const entries = try std.testing.allocator.alloc(Entry, 5);
    errdefer std.testing.allocator.free(entries);
    entries[0] = .restore;
    entries[1] = .pending;
    entries[2] = .{ .saved = 10 };
    entries[3] = .{ .saved = 9 };
    entries[4] = .{ .saved = 8 };
    var menu: Menu = .{
        .slot_dir = slot_dir,
        .io = std.testing.io,
        .entries = entries,
        .has_restore = true,
        .pending_index = 1,
        .pending_frame = null,
        .selected = 0,
        .transition_started_ns = monotonicNs(),
    };
    // Navigation tests exercise selection, not Linux-only screenshot loading.
    for (&menu.preview_cards, 0..) |*card, index| card.entry_index = index;
    return menu;
}

test "Save States navigation lerp follows launcher timing and retargets smoothly" {
    const started_ns: u64 = 10_000;
    const midpoint_ns = started_ns + selection_animation_duration_ns / 2;
    const midpoint = interpolatedSelectionPosition(0.0, 1.0, started_ns, midpoint_ns);

    try std.testing.expectApproxEqAbs(@as(f32, 0.0), interpolatedSelectionPosition(0.0, 1.0, started_ns, started_ns), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.875), midpoint, 0.0001);
    try std.testing.expectApproxEqAbs(midpoint, interpolatedSelectionPosition(midpoint, 2.0, midpoint_ns, midpoint_ns), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), interpolatedSelectionPosition(midpoint, 2.0, midpoint_ns, midpoint_ns + selection_animation_duration_ns), 0.0001);
}

test "Save States navigation starts lerp and retargets from its current position" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const retained_preview = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    @memset(retained_preview, 0xff123456);
    menu.preview_cards[0] = .{ .entry_index = 0, .pixels = retained_preview };

    const started_ns: u64 = 10_000;
    subject.TestAccess.selectAt(&menu, 1, started_ns, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), menu.selected);
    try std.testing.expect(menu.preview_cards[0].pixels != null);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), subject.TestAccess.selectionPositionAt(&menu, started_ns), 0.0001);

    const retarget_ns = started_ns + selection_animation_duration_ns / 2;
    const in_flight_position = subject.TestAccess.selectionPositionAt(&menu, retarget_ns);
    // The first range evicts entry 3; keep the host test's next preview cached.
    menu.preview_cards[3].entry_index = 3;
    subject.TestAccess.selectAt(&menu, 2, retarget_ns, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), menu.selected);
    try std.testing.expect(menu.preview_cards[0].pixels != null);
    try std.testing.expectApproxEqAbs(in_flight_position, subject.TestAccess.selectionPositionAt(&menu, retarget_ns), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), subject.TestAccess.selectionPositionAt(&menu, retarget_ns + selection_animation_duration_ns), 0.0001);
}

test "Save States Right input begins the selection animation" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    var fns: savestate.CoreFns = undefined;
    menu.transition = .none;

    try std.testing.expectEqual(Action.stay, menu.handle(.right, &fns, std.testing.allocator));

    try std.testing.expectEqual(@as(usize, 1), menu.selected);
    try std.testing.expect(menu.selection_animation != null);
}

fn defaultLayout(scale: u8) UiLayout {
    return UiLayout.init(device.config.screen_width, device.config.screen_height, scale, device.config.default_ui_scale);
}

test "Save States layout keeps the selected card between title and dots" {
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    for ([_]u8{ 1, 2, 3 }) |scale| {
        const ui = defaultLayout(scale);
        const l = menuLayout(width, height, ui);
        try std.testing.expect(l.title_y < l.message_y);
        try std.testing.expect(@as(f32, @floatFromInt(l.message_y)) < l.band_top);
        const sel = selectionCardGeometry(l, width, 0.0);
        try std.testing.expect(sel.y >= l.band_top);
        try std.testing.expect(sel.y + sel.height <= l.band_bottom + 0.001);
        try std.testing.expect(l.band_bottom < l.dots_cy - l.dot_radius);
        const footer_top: f64 = @floatFromInt(ui.origin_y + ui.px(ui.viewport_height - UiLayout.footer_height));
        try std.testing.expect(l.dots_cy + l.dot_radius <= footer_top);
        try std.testing.expect(sel.width <= @as(f32, @floatFromInt(width)) * 0.62 + 0.5);
        try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(height)), sel.width / sel.height, 0.01);
        if (scale == 2) try std.testing.expect(sel.width > @as(f32, @floatFromInt(width)) * 0.55);
    }
}

test "Save States title sits near the top" {
    const ui = defaultLayout(2);
    const l = menuLayout(device.config.screen_width, device.config.screen_height, ui);
    try std.testing.expect(l.title_y <= ui.px(24));
}

test "Save States card geometry lerps between selected and side poses" {
    const width: u32 = @intCast(device.config.screen_width);
    const l = menuLayout(width, device.config.screen_height, defaultLayout(2));
    const center_y = (l.band_top + l.band_bottom) / 2.0;

    const selected = selectionCardGeometry(l, width, 0.0);
    try std.testing.expectApproxEqAbs((@as(f32, @floatFromInt(width)) - l.selected_width) / 2.0, selected.x, 0.001);
    try std.testing.expectApproxEqAbs(l.selected_width, selected.width, 0.001);
    try std.testing.expectApproxEqAbs(l.selected_height, selected.height, 0.001);

    const side = selectionCardGeometry(l, width, 1.0);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(width)) - l.adjacent_width - 24.0, side.x, 0.001);
    try std.testing.expectApproxEqAbs(l.adjacent_width, side.width, 0.001);
    try std.testing.expectApproxEqAbs(l.adjacent_height, side.height, 0.001);

    const midway = selectionCardGeometry(l, width, 0.5);
    try std.testing.expectApproxEqAbs((l.selected_width + l.adjacent_width) / 2.0, midway.width, 0.001);
    try std.testing.expectApproxEqAbs((l.selected_height + l.adjacent_height) / 2.0, midway.height, 0.001);
    const side_step = @as(f32, @floatFromInt(width)) / 2.0 - (24.0 + l.adjacent_width / 2.0);
    const midpoint_center = @as(f32, @floatFromInt(width)) / 2.0 + side_step / 2.0;
    try std.testing.expectApproxEqAbs(midpoint_center - midway.width / 2.0, midway.x, 0.001);

    for ([_]f32{ -1.0, -0.5, 0.0, 0.5, 1.0 }) |rel| {
        const g = selectionCardGeometry(l, width, rel);
        try std.testing.expectApproxEqAbs(center_y, g.y + g.height / 2.0, 0.001);
    }
}

test "Save States zoom starts from the selected card" {
    const width: u32 = @intCast(device.config.screen_width);
    const l = menuLayout(width, device.config.screen_height, defaultLayout(2));
    const g = selectionCardGeometry(l, width, 0.0);
    const r = selectedCardRect(l, width);
    try std.testing.expectEqual(@as(u32, @intFromFloat(@round(g.x))), r.x);
    try std.testing.expectEqual(@as(u32, @intFromFloat(@round(g.y))), r.y);
    try std.testing.expectEqual(@as(u32, @intFromFloat(@round(g.width))), r.width);
    try std.testing.expectEqual(@as(u32, @intFromFloat(@round(g.height))), r.height);
}

test "Save States navigation moves the selected screenshot through the center" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixel_count = @as(usize, width) * height;
    const preview_pixel_count = @as(usize, preview_width) * preview_height;
    const pixels = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(pixels);
    const previous_preview = try std.testing.allocator.alloc(u32, preview_pixel_count);
    @memset(previous_preview, 0xff123456);
    const selected_preview = try std.testing.allocator.alloc(u32, preview_pixel_count);
    @memset(selected_preview, 0xff456789);
    const next_preview = try std.testing.allocator.alloc(u32, preview_pixel_count);
    @memset(next_preview, 0xff789abc);

    const animation_started_ns: u64 = 10_000;
    menu.transition = .none;
    menu.selected = 1;
    menu.selection_animation = .{ .from_position = 0.0, .started_ns = animation_started_ns };
    menu.preview_cards[0] = .{ .entry_index = 0, .pixels = previous_preview };
    menu.preview_cards[1] = .{ .entry_index = 1, .pixels = selected_preview };
    menu.preview_cards[2] = .{ .entry_index = 2, .pixels = next_preview };

    const center_index = physicalIndex(width, height, width / 2, height / 2);
    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(animation_started_ns), .{
        .background = 0xff102030,
        .foreground = 0xffffffff,
        .accent = 0xff00ff00,
    }, .nintendo);
    try std.testing.expectEqual(@as(u32, 0xff123456), pixels[center_index]);

    const midpoint_ns = animation_started_ns + selection_animation_duration_ns / 2;
    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(midpoint_ns), .{
        .background = 0xff102030,
        .foreground = 0xffffffff,
        .accent = 0xff00ff00,
    }, .nintendo);
    try std.testing.expectEqual(@as(u32, 0xff456789), pixels[center_index]);

    const finished_ns = animation_started_ns + selection_animation_duration_ns;
    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(finished_ns), .{
        .background = 0xff102030,
        .foreground = 0xffffffff,
        .accent = 0xff00ff00,
    }, .nintendo);
    try std.testing.expectEqual(@as(u32, 0xff456789), pixels[center_index]);
}

test "Save States opening shrinks the pending preview throughout the transition" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    const preview = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    const preview_color: u32 = 0xff456789;
    @memset(preview, preview_color);
    menu.preview_cards[1].pixels = preview;
    menu.selected = 1;
    menu.transition = .pending_entry;
    menu.transition_started_ns = 10_000;
    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };

    var shown_widths: [3]u32 = undefined;
    for ([_]u64{ 0, transition_duration_ns / 2, transition_duration_ns }, 0..) |elapsed, index| {
        menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns + elapsed), theme, .nintendo);
        var left = width / 2;
        while (left > 0 and pixels[physicalIndex(width, height, left - 1, height / 2)] == preview_color) left -= 1;
        var right = width / 2;
        while (right < width and pixels[physicalIndex(width, height, right, height / 2)] == preview_color) right += 1;
        shown_widths[index] = right - left;
    }
    try std.testing.expectEqual(width, shown_widths[0]);
    try std.testing.expect(shown_widths[1] < shown_widths[0]);
    try std.testing.expect(shown_widths[1] > shown_widths[2]);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(selectedCardRect(menuLayout(width, height, menu.ui_layout), width).width)), @as(f32, @floatFromInt(shown_widths[2])), 1.0);
}

test "Save States menu renders over a solid theme background" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };
    const pixel_count = @as(usize, device.config.screen_width) * device.config.screen_height;
    const pixels = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0xffaabbcc);
    menu.transition = .none;

    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), theme, .nintendo);

    try std.testing.expectEqual(theme.background, pixels[0]);
    try std.testing.expect(menu.entries[0] == .restore);
}

test "Save States rendering changes with selected UI scale" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    menu.transition = .none;
    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };
    const pixel_count = @as(usize, device.config.screen_width) * device.config.screen_height;
    const small = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(small);
    const default = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(default);
    menu.ui_layout = UiLayout.init(device.config.screen_width, device.config.screen_height, 1, device.config.default_ui_scale);
    menu.renderWithLayout(std.testing.allocator, small, @intCast(menu.transition_started_ns), theme, .nintendo);
    menu.ui_layout = UiLayout.init(device.config.screen_width, device.config.screen_height, 2, device.config.default_ui_scale);
    menu.renderWithLayout(std.testing.allocator, default, @intCast(menu.transition_started_ns), theme, .nintendo);
    try std.testing.expect(!std.mem.eql(u32, small, default));
}

test "Save States preview cards show the screenshot composition directly" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    const preview = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    @memset(preview, 0xff123456);
    menu.preview_cards[0] = .{ .entry_index = 0, .pixels = preview };
    menu.transition = .none;

    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), theme, .nintendo);

    try std.testing.expectEqual(@as(u32, 0xff123456), pixels[physicalIndex(width, height, 170, 126)]);
}

test "Save States PlayStation face buttons follow launcher semantic actions" {
    const raw_events = [_]input.SaveStateMenuEvent{ .load, .close, .save, .delete, .left, .right };
    const expected_events = [_]input.SaveStateMenuEvent{ .close, .load, .delete, .save, .left, .right };

    for (raw_events, expected_events) |raw_event, expected_event| {
        try std.testing.expectEqual(expected_event, eventForButtonLayout(raw_event, .playstation));
        try std.testing.expectEqual(raw_event, eventForButtonLayout(raw_event, .nintendo));
    }
}

test "Save States menu draws controller hints in the launcher footer" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    menu.transition = .none;

    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), theme, .nintendo);

    var has_accent_footer_badge = false;
    var y = height - footer.FOOTER_HEIGHT;
    while (y < height) : (y += 1) {
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            if (pixels[physicalIndex(width, height, x, y)] == theme.accent) {
                has_accent_footer_badge = true;
                break;
            }
        }
        if (has_accent_footer_badge) break;
    }
    try std.testing.expect(has_accent_footer_badge);
}

test "Save States footer honors the configured PlayStation glyph layout" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels_nintendo = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels_nintendo);
    const pixels_playstation = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels_playstation);
    menu.transition = .none;

    menu.renderWithLayout(std.testing.allocator, pixels_nintendo, @intCast(menu.transition_started_ns), theme, .nintendo);
    menu.renderWithLayout(std.testing.allocator, pixels_playstation, @intCast(menu.transition_started_ns), theme, .playstation);

    var footer_differs = false;
    var y = height - footer.FOOTER_HEIGHT;
    while (y < height) : (y += 1) {
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            const index = physicalIndex(width, height, x, y);
            if (pixels_nintendo[index] != pixels_playstation[index]) {
                footer_differs = true;
                break;
            }
        }
        if (footer_differs) break;
    }
    try std.testing.expect(footer_differs);
}

test "Save States close grows the paused game even after saving and selecting history" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    const frame_pixels = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    defer std.testing.allocator.free(frame_pixels);
    const paused_color: u32 = 0xff456789;
    @memset(frame_pixels, paused_color);
    menu.pending_frame = .{ .width = preview_width, .height = preview_height, .format = .xrgb8888, .pixels = std.mem.sliceAsBytes(frame_pixels) };
    menu.pending_index = null;
    menu.entries[1] = .{ .saved = 11 };
    menu.selected = 4;
    const history_preview = try std.testing.allocator.alloc(u32, frame_pixels.len);
    @memset(history_preview, 0xff789abc);
    menu.preview_cards[4].pixels = history_preview;
    var fns: savestate.CoreFns = undefined;
    try std.testing.expectEqual(Action.close, menu.handle(.close, &fns, std.testing.allocator));
    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };
    var shown_widths: [3]u32 = undefined;
    for ([_]u64{ 0, transition_duration_ns / 2, transition_duration_ns }, 0..) |elapsed, index| {
        menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns + elapsed), theme, .nintendo);
        try std.testing.expectEqual(paused_color, pixels[physicalIndex(width, height, width / 2, height / 2)]);
        var left = width / 2;
        while (left > 0 and pixels[physicalIndex(width, height, left - 1, height / 2)] == paused_color) left -= 1;
        var right = width / 2;
        while (right < width and pixels[physicalIndex(width, height, right, height / 2)] == paused_color) right += 1;
        shown_widths[index] = right - left;
    }
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(selectedCardRect(menuLayout(width, height, menu.ui_layout), width).width)), @as(f32, @floatFromInt(shown_widths[0])), 1.0);
    try std.testing.expect(shown_widths[1] > shown_widths[0]);
    try std.testing.expect(shown_widths[1] < shown_widths[2]);
    try std.testing.expectEqual(width, shown_widths[2]);
    for (pixels) |pixel| try std.testing.expectEqual(paused_color, pixel);
}

test "Save States menu close action completes its runner animation" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    var fns: savestate.CoreFns = undefined;

    try std.testing.expectEqual(Action.close, menu.handle(.close, &fns, std.testing.allocator));
    const closes_at = menu.transition_started_ns + transition_duration_ns;
    try std.testing.expect(!menu.transitionComplete(@intCast(closes_at - 1)));
    try std.testing.expect(menu.transitionComplete(@intCast(closes_at)));
}

test "Save States stamps animations with the UI clock that renders them" {
    const video_clock = subject.TestAccess.video_clock;
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    var fns: savestate.CoreFns = undefined;
    menu.transition = .none;
    video_clock.test_clock = .{ .now_ns = 5_000 };
    defer video_clock.test_clock = .{};

    _ = menu.handle(.right, &fns, std.testing.allocator);
    try std.testing.expectEqual(@as(u64, 5_000), menu.selection_animation.?.started_ns);
    try std.testing.expectEqual(Action.close, menu.handle(.close, &fns, std.testing.allocator));
    try std.testing.expectEqual(@as(u64, 5_000), menu.transition_started_ns);
}

test "Save States Off snaps selection and completes close without delay" {
    const osd = @import("osd");
    osd.get().animations_enabled = false;
    defer osd.resetState();
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    menu.selected = 2;
    menu.selection_animation = .{ .from_position = 0, .started_ns = 1_000 };
    try std.testing.expectEqual(@as(f32, 2), subject.TestAccess.selectionPositionAt(&menu, 1_000));
    menu.transition = .closing;
    menu.transition_started_ns = 1_000;
    try std.testing.expect(menu.transitionComplete(1_000));
    menu.transition = .none;
    try std.testing.expect(!menu.transitionComplete(1_000));
}

test "Save States canvas indexes upright logical pixels" {
    try std.testing.expectEqual(@as(usize, 1 * 10 + 2), physicalIndex(10, 6, 2, 1));
}

fn menuWithEntries(entries: []Entry, pending_index: ?usize) !Menu {
    const slot_dir = try std.testing.allocator.dupeZ(u8, "test-slots");
    return .{
        .slot_dir = slot_dir,
        .io = std.testing.io,
        .entries = entries,
        .pending_index = pending_index,
        .pending_frame = null,
        .selected = pending_index orelse 0,
        .transition_started_ns = monotonicNs(),
    };
}

test "Save States opening without Restore zooms from the pending preview" {
    var menu = try menuWithEntries(try buildEntries(std.testing.allocator, false, &.{}, true, &.{10}), 0);
    defer menu.deinit(std.testing.allocator);

    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    const pending_preview = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    @memset(pending_preview, 0xff456789);
    const saved_preview = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    @memset(saved_preview, 0xff789abc);
    menu.preview_cards[0] = .{ .entry_index = 0, .pixels = pending_preview };
    menu.preview_cards[1] = .{ .entry_index = 1, .pixels = saved_preview };
    menu.transition = .pending_entry;
    menu.transition_started_ns = 10_000;

    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), .{
        .background = 0xff102030,
        .foreground = 0xffffffff,
        .accent = 0xff00ff00,
    }, .nintendo);
    try std.testing.expectEqual(@as(u32, 0xff456789), pixels[physicalIndex(width, height, 1, height / 2)]);
}

test "Save States renders after its last entry is deleted" {
    var menu = try menuWithEntries(try buildEntries(std.testing.allocator, false, &.{}, false, &.{}), null);
    defer menu.deinit(std.testing.allocator);
    menu.transition = .closing;

    const pixels = try std.testing.allocator.alloc(u32, @as(usize, device.config.screen_width) * device.config.screen_height);
    defer std.testing.allocator.free(pixels);
    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), .{
        .background = 0xff102030,
        .foreground = 0xffffffff,
        .accent = 0xff00ff00,
    }, .nintendo);
    try std.testing.expectEqual(@as(u32, 0xff102030), pixels[0]);
}

test "Save States returns to the game after a successful save" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    menu.selected = 1;

    try std.testing.expectEqual(Action.close, subject.TestAccess.finishSave(&menu, std.testing.allocator, .{ .saved = 11 }));
    try std.testing.expectEqual(@as(?[]const u8, null), menu.message);
    try std.testing.expect(menu.transitionComplete(@intCast(menu.transition_started_ns + transition_duration_ns)));
}

test "Save States stays open when a save fails" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    menu.selected = 1;
    menu.transition = .none;

    try std.testing.expectEqual(Action.stay, subject.TestAccess.finishSave(&menu, std.testing.allocator, .failed));
    try std.testing.expectEqual(@as(?usize, 1), menu.pending_index);
}

const dots_theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };

fn dotRowFor(menu: *const Menu, width: u32) widgets.DotRow {
    const l = menuLayout(width, device.config.screen_height, menu.ui_layout);
    const window = @min(@as(usize, 15), @as(usize, @intFromFloat(@as(f64, @floatFromInt(width)) / l.dot_spacing)) -| 2);
    return widgets.pageDotsLayout(@as(f64, @floatFromInt(width)) / 2.0, @floatFromInt(menu.selected), menu.entries.len, window, l.dot_spacing, l.dot_radius);
}

test "Save States draws scroll dots above the footer" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    menu.transition = .none;
    menu.selected = 2;
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), dots_theme, .nintendo);

    const l = menuLayout(width, height, menu.ui_layout);
    const row = dotRowFor(&menu, width);
    const cy: u32 = @intFromFloat(@round(l.dots_cy));
    const hx: u32 = @intFromFloat(@round(widgets.pageDotHighlightX(row, row.start, 2.0)));
    try std.testing.expectEqual(dots_theme.accent, pixels[physicalIndex(width, height, hx, cy)]);
    const other_x: u32 = @intFromFloat(@round(row.dots[0].cx));
    try std.testing.expect(pixels[physicalIndex(width, height, other_x, cy)] != dots_theme.background);
}

test "Save States hides scroll dots with a single entry" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    std.testing.allocator.free(menu.entries);
    menu.entries = try std.testing.allocator.alloc(Entry, 1);
    menu.entries[0] = .pending;
    menu.has_restore = false;
    menu.pending_index = 0;
    menu.selected = 0;
    menu.transition = .none;
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), dots_theme, .nintendo);
    const cy: u32 = @intFromFloat(@round(menuLayout(width, height, menu.ui_layout).dots_cy));
    for (0..width) |x| try std.testing.expectEqual(dots_theme.background, pixels[physicalIndex(width, height, @intCast(x), cy)]);
}

test "Save States toast stays clear of the cards and dots" {
    for ([_]u8{ 1, 2, 3 }) |scale| {
        const ui = defaultLayout(scale);
        const l = menuLayout(device.config.screen_width, device.config.screen_height, ui);
        const body_line: f64 = @floatFromInt(ui.px(14) * 13 / 10);
        try std.testing.expect(@as(f64, @floatFromInt(l.message_y)) + body_line < l.dots_cy - l.dot_radius);
        try std.testing.expect(@as(f32, @floatFromInt(l.message_y)) + @as(f32, @floatCast(body_line)) <= l.band_top);
    }
}

test "Save States dots follow the entry slide" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    menu.transition = .entry;
    menu.selected = 2;
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    menu.renderWithLayout(std.testing.allocator, pixels, @intCast(menu.transition_started_ns), dots_theme, .nintendo);
    const l = menuLayout(width, height, menu.ui_layout);
    const row = dotRowFor(&menu, width);
    const hx: u32 = @intFromFloat(@round(widgets.pageDotHighlightX(row, row.start, 2.0)));
    const settled_cy: u32 = @intFromFloat(@round(l.dots_cy));
    const footer_top = menu.ui_layout.origin_y + menu.ui_layout.px(menu.ui_layout.viewport_height - UiLayout.footer_height);
    for (footer_top..height) |y| try std.testing.expect(pixels[physicalIndex(width, height, hx, @intCast(y))] != dots_theme.accent);
    var found = false;
    for (settled_cy..footer_top) |y| found = found or pixels[physicalIndex(width, height, hx, @intCast(y))] == dots_theme.accent;
    try std.testing.expect(found);
}

fn referenceBlitScaled(destination: []u32, width: u32, height: u32, source: []const u32, source_width: u32, source_height: u32, x: i32, y: i32, draw_width: u32, draw_height: u32) void {
    var dy: i64 = @max(0, y);
    while (dy < @min(@as(i64, height), @as(i64, y) + draw_height)) : (dy += 1) {
        const sy: u32 = @intCast(@min(@as(u64, source_height - 1), @as(u64, @intCast(dy - y)) * source_height / draw_height));
        var dx: i64 = @max(0, x);
        while (dx < @min(@as(i64, width), @as(i64, x) + draw_width)) : (dx += 1) {
            const sx: u32 = @intCast(@min(@as(u64, source_width - 1), @as(u64, @intCast(dx - x)) * source_width / draw_width));
            destination[physicalIndex(width, height, @intCast(dx), @intCast(dy))] = source[@as(usize, sy) * source_width + sx];
        }
    }
}

test "Save States scaled blit matches the per-pixel reference" {
    const width: u32 = 96;
    const height: u32 = 64;
    const source_width: u32 = 37;
    const source_height: u32 = 23;
    var source: [source_width * source_height]u32 = undefined;
    for (&source, 0..) |*pixel, i| pixel.* = 0xff000000 | @as(u32, @intCast(i * 2654435761 % 0xffffff));
    const rects = [_][4]i32{
        .{ 10, 8, 50, 30 }, // downscale-ish, inside
        .{ -20, -5, 70, 40 }, // clipped top-left
        .{ 60, 40, 80, 50 }, // clipped bottom-right
        .{ 0, 0, 96, 64 }, // full screen upscale
        .{ 3, 2, 17, 9 }, // shrink below source size
    };
    for (rects) |r| {
        var expected = [_]u32{0} ** (width * height);
        var actual = [_]u32{0} ** (width * height);
        referenceBlitScaled(&expected, width, height, &source, source_width, source_height, r[0], r[1], @intCast(r[2]), @intCast(r[3]));
        subject.TestAccess.blitScaled(&actual, width, height, &source, source_width, source_height, r[0], r[1], @intCast(r[2]), @intCast(r[3]));
        try std.testing.expectEqualSlices(u32, &expected, &actual);
    }
}

const cheats = @import("cheats/root.zig");

const CheatCore = struct {
    var state: [4]u8 = .{ 'L', 'I', 'V', 'E' };
    var enabled: [2]bool = .{ false, false };

    fn size() usize {
        return state.len;
    }
    fn save(data: [*]u8, len: usize) bool {
        if (len != state.len) return false;
        @memcpy(data[0..len], &state);
        return true;
    }
    fn loadState(data: [*]const u8, len: usize) bool {
        if (len != state.len) return false;
        @memcpy(&state, data[0..len]);
        return true;
    }
    fn reset() callconv(.c) void {
        enabled = .{ false, false };
    }
    fn set(idx: c_uint, enable: bool, _: [*c]const u8) callconv(.c) void {
        if (idx < enabled.len) enabled[idx] = enable;
    }
};

test "loading a state adopts its sidecar" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    CheatCore.state = .{ 'L', 'I', 'V', 'E' };
    CheatCore.enabled = .{ false, false };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "Cheats");
    try tmp.dir.createDirPath(std.testing.io, "slot");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Cheats/g.cht", .data = "cheats = 2\ncheat0_desc = \"A\"\ncheat0_code = \"11\"\ncheat1_desc = \"B\"\ncheat1_code = \"22\"\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "slot/state_00000000000000000001.state", .data = "NEW!" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "slot/state_00000000000000000001.cheats", .data = "B\n" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var rom_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const rom = try std.fmt.bufPrint(&rom_buf, "{s}/g.gb", .{root_buf[0..root_len]});
    var slot_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const slot = try std.fmt.bufPrintZ(&slot_buf, "{s}/slot", .{root_buf[0..root_len]});

    const fns = savestate.CoreFns{
        .retro_serialize_size = CheatCore.size,
        .retro_serialize = CheatCore.save,
        .retro_unserialize = CheatCore.loadState,
        .retro_cheat_reset = CheatCore.reset,
        .retro_cheat_set = CheatCore.set,
    };
    var session = cheats.Session.init(std.testing.allocator, std.testing.io, &fns, "gambatte", rom, slot);
    defer session.deinit();
    try std.testing.expect(session.available());
    session.toggle(0);

    var menu = try Menu.open(std.testing.allocator, std.testing.io, slot, null);
    defer menu.deinit(std.testing.allocator);
    menu.cheats = &session;
    menu.transition = .none;
    const saved_index = for (menu.entries, 0..) |entry, i| {
        if (entry == .saved) break i;
    } else return error.TestUnexpectedResult;
    menu.selected = saved_index;

    try std.testing.expectEqual(Action.loaded, menu.handle(.load, &fns, std.testing.allocator));
    try std.testing.expectEqualStrings("NEW!", &CheatCore.state);
    try std.testing.expect(!session.isOn(0));
    try std.testing.expect(session.isOn(1));
    // Cheat B is the only one on, so it is packed into core slot 0.
    try std.testing.expectEqual([2]bool{ true, false }, CheatCore.enabled);

    const restore_cheats = try tmp.dir.readFileAlloc(std.testing.io, "slot/restore.cheats", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(restore_cheats);
    try std.testing.expectEqualStrings("A\n", restore_cheats);
}

test "saving a state from the menu writes the live cheat set" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    CheatCore.state = .{ 'L', 'I', 'V', 'E' };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "Cheats");
    try tmp.dir.createDirPath(std.testing.io, "slot");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Cheats/g.cht", .data = "cheats = 1\ncheat0_desc = \"A\"\ncheat0_code = \"11\"\n" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var rom_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const rom = try std.fmt.bufPrint(&rom_buf, "{s}/g.gb", .{root_buf[0..root_len]});
    var slot_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const slot = try std.fmt.bufPrintZ(&slot_buf, "{s}/slot", .{root_buf[0..root_len]});

    const fns = savestate.CoreFns{
        .retro_serialize_size = CheatCore.size,
        .retro_serialize = CheatCore.save,
        .retro_unserialize = CheatCore.loadState,
        .retro_cheat_reset = CheatCore.reset,
        .retro_cheat_set = CheatCore.set,
    };
    var session = cheats.Session.init(std.testing.allocator, std.testing.io, &fns, "gambatte", rom, slot);
    defer session.deinit();
    session.toggle(0);

    var menu = try Menu.open(std.testing.allocator, std.testing.io, slot, null);
    defer menu.deinit(std.testing.allocator);
    menu.cheats = &session;
    menu.transition = .none;
    menu.selected = menu.pending_index.?;

    try std.testing.expectEqual(Action.close, menu.handle(.save, &fns, std.testing.allocator));
    const sidecar = try tmp.dir.readFileAlloc(std.testing.io, "slot/state_00000000000000000001.cheats", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(sidecar);
    try std.testing.expectEqualStrings("A\n", sidecar);
}

test "loading Restore adopts Restore's set and keeps the live set as Restore" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    CheatCore.state = .{ 'L', 'I', 'V', 'E' };
    CheatCore.enabled = .{ false, false };

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "Cheats");
    try tmp.dir.createDirPath(std.testing.io, "slot");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Cheats/g.cht", .data = "cheats = 2\ncheat0_desc = \"A\"\ncheat0_code = \"11\"\ncheat1_desc = \"B\"\ncheat1_code = \"22\"\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "slot/restore.state", .data = "REST" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "slot/restore.cheats", .data = "B\n" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var rom_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const rom = try std.fmt.bufPrint(&rom_buf, "{s}/g.gb", .{root_buf[0..root_len]});
    var slot_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const slot = try std.fmt.bufPrintZ(&slot_buf, "{s}/slot", .{root_buf[0..root_len]});

    const fns = savestate.CoreFns{
        .retro_serialize_size = CheatCore.size,
        .retro_serialize = CheatCore.save,
        .retro_unserialize = CheatCore.loadState,
        .retro_cheat_reset = CheatCore.reset,
        .retro_cheat_set = CheatCore.set,
    };
    var session = cheats.Session.init(std.testing.allocator, std.testing.io, &fns, "gambatte", rom, slot);
    defer session.deinit();
    session.toggle(0);

    var menu = try Menu.open(std.testing.allocator, std.testing.io, slot, null);
    defer menu.deinit(std.testing.allocator);
    menu.cheats = &session;
    menu.transition = .none;
    try std.testing.expect(menu.entries[0] == .restore);
    menu.selected = 0;

    try std.testing.expectEqual(Action.loaded, menu.handle(.load, &fns, std.testing.allocator));
    try std.testing.expectEqualStrings("REST", &CheatCore.state);
    try std.testing.expect(!session.isOn(0));
    try std.testing.expect(session.isOn(1));
    // Cheat B is the only one on, so it is packed into core slot 0.
    try std.testing.expectEqual([2]bool{ true, false }, CheatCore.enabled);
    const restore_cheats = try tmp.dir.readFileAlloc(std.testing.io, "slot/restore.cheats", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(restore_cheats);
    try std.testing.expectEqualStrings("A\n", restore_cheats);
}

test "entries flag states with cheats" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "state_00000000000000000001.state", .data = "S" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "state_00000000000000000001.cheats", .data = "A\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "state_00000000000000000002.state", .data = "S" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "state_00000000000000000002.cheats", .data = "" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const slot = try std.testing.allocator.dupeZ(u8, root_buf[0..root_len]);
    defer std.testing.allocator.free(slot);

    var menu = try Menu.open(std.testing.allocator, std.testing.io, slot, null);
    defer menu.deinit(std.testing.allocator);
    // Pending first, then ids newest first: 2 (empty sidecar), 1 (one cheat).
    try std.testing.expectEqual(@as(usize, 3), menu.entries.len);
    try std.testing.expectEqualSlices(bool, &.{ false, false, true }, menu.has_cheats);
}

test "Save States draws a CHEATS pill on flagged cards including dimmed neighbours" {
    var plain = try testMenu();
    defer plain.deinit(std.testing.allocator);
    var flagged = try testMenu();
    defer flagged.deinit(std.testing.allocator);
    flagged.has_cheats = try std.testing.allocator.alloc(bool, flagged.entries.len);
    @memset(flagged.has_cheats, true);
    plain.transition = .none;
    flagged.transition = .none;
    flagged.selected = 2;
    plain.selected = 2;
    const theme = Menu.Theme{ .background = 0xff101010, .foreground = 0xfff0f0f0, .accent = 0xffe94560 };
    const count = @as(usize, device.config.screen_width) * device.config.screen_height;
    const a = try std.testing.allocator.alloc(u32, count);
    defer std.testing.allocator.free(a);
    const b = try std.testing.allocator.alloc(u32, count);
    defer std.testing.allocator.free(b);
    plain.renderWithLayout(std.testing.allocator, a, 0, theme, .nintendo);
    flagged.renderWithLayout(std.testing.allocator, b, 0, theme, .nintendo);
    // The pill fills with the theme accent, so flagged cards add accent pixels.
    try std.testing.expect(std.mem.count(u32, b, &.{theme.accent}) > std.mem.count(u32, a, &.{theme.accent}));
    try std.testing.expect(std.mem.indexOfScalar(u32, b, 0xfff0b429) == null);
}

fn settledMenu() !Menu {
    var menu = try testMenu();
    menu.transition = .entry;
    menu.transition_started_ns = 1_000;
    return menu;
}

test "Save States idle menu needs no frame" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    const settled: i64 = @intCast(1_000 + transition_duration_ns + 1_000);
    try std.testing.expect(menu.needsFrame(settled));
    menu.markRendered(settled);
    try std.testing.expect(!menu.needsFrame(settled + 16_000_000));
}

test "Save States selection animation needs frames until settled" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    const t0: u64 = 1_000 + transition_duration_ns + 1_000;
    menu.selection_animation = .{ .from_position = 0.0, .started_ns = t0 };
    menu.markRendered(@intCast(t0 + 1_000));
    try std.testing.expect(menu.needsFrame(@intCast(t0 + 17_000_000)));
    menu.markRendered(@intCast(t0 + selection_animation_duration_ns - 1));
    try std.testing.expect(menu.needsFrame(@intCast(t0 + selection_animation_duration_ns + 1)));
    // The settled frame is drawn once, then the menu goes idle.
    menu.markRendered(@intCast(t0 + selection_animation_duration_ns + 1));
    try std.testing.expect(!menu.needsFrame(@intCast(t0 + selection_animation_duration_ns + 17_000_000)));
}

test "Save States entry and loading transitions need every frame" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    menu.markRendered(2_000);
    try std.testing.expect(menu.needsFrame(3_000));
    menu.markRendered(@intCast(1_000 + transition_duration_ns - 1));
    try std.testing.expect(menu.needsFrame(@intCast(1_000 + transition_duration_ns + 1)));
    menu.markRendered(@intCast(1_000 + transition_duration_ns + 1));
    try std.testing.expect(!menu.needsFrame(@intCast(1_000 + transition_duration_ns + 2)));

    menu.transition = .loading;
    menu.transition_started_ns = 50_000_000;
    menu.event_dirty = false;
    menu.markRendered(50_000_001);
    try std.testing.expect(menu.needsFrame(60_000_000));
}

test "Save States preview load needs one frame" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    const now: i64 = @intCast(1_000 + transition_duration_ns + 1_000);
    menu.preview_cards[4] = .{};
    menu.markRendered(now);
    try std.testing.expect(!menu.needsFrame(now + 16_000_000));
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    menu.preview_cards[4] = .{ .entry_index = 4, .pixels = pixels };
    try std.testing.expect(menu.needsFrame(now + 16_000_000));
    menu.markRendered(now + 16_000_000);
    try std.testing.expect(!menu.needsFrame(now + 32_000_000));
}

test "Save States event needs a frame" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    const now: i64 = @intCast(1_000 + transition_duration_ns + 1_000);
    menu.markRendered(now);
    try std.testing.expect(!menu.needsFrame(now));
    var fns: savestate.CoreFns = undefined;
    _ = menu.handle(.delete, &fns, std.testing.allocator);
    try std.testing.expect(menu.needsFrame(now));
    menu.markRendered(now);
    try std.testing.expect(!menu.needsFrame(now));
}

test "Save States pending frame change and message expiry need a frame" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    const now: i64 = @intCast(1_000 + transition_duration_ns + 1_000);
    var pixels_a = [_]u8{0} ** 8;
    var pixels_b = [_]u8{0} ** 8;
    menu.pending_frame = .{ .width = 2, .height = 2, .format = .rgb565, .pixels = &pixels_a };
    menu.markRendered(now);
    try std.testing.expect(!menu.needsFrame(now + 1));
    menu.pending_frame = .{ .width = 2, .height = 2, .format = .rgb565, .pixels = &pixels_b };
    try std.testing.expect(menu.needsFrame(now + 1));
    menu.markRendered(now + 1);

    subject.TestAccess.setMessage(&menu, "Deleted");
    menu.message_expiry_ns = @intCast(now + 100);
    try std.testing.expect(menu.needsFrame(now + 2));
    menu.markRendered(now + 2);
    try std.testing.expect(!menu.needsFrame(now + 50));
    try std.testing.expect(menu.needsFrame(now + 200));
}

test "Save States shouldRender honours forcing and a failed present retries" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    const now: i64 = @intCast(1_000 + transition_duration_ns + 1_000);
    try std.testing.expect(menu.shouldRender(now, false));
    // A failed present must not mark the frame as drawn.
    menu.finishFrame(now, false);
    try std.testing.expect(menu.shouldRender(now + 16_000_000, false));
    menu.finishFrame(now + 16_000_000, true);
    try std.testing.expect(!menu.shouldRender(now + 32_000_000, false));
    try std.testing.expect(menu.shouldRender(now + 32_000_000, true));
}

test "Save States failed present keeps a forced redraw owed" {
    var menu = try settledMenu();
    defer menu.deinit(std.testing.allocator);
    const now: i64 = @intCast(1_000 + transition_duration_ns + 1_000);
    menu.markRendered(now);
    try std.testing.expect(!menu.shouldRender(now + 1, false));
    menu.finishFrame(now + 1, false);
    try std.testing.expect(menu.shouldRender(now + 2, false));
}

test "Save States lists Restore, rewinds oldest first, Pending, then saves newest first" {
    const entries = try buildEntries(std.testing.allocator, true, &.{ 30_000, 60_000, 90_000 }, true, &.{ 2, 1 });
    defer std.testing.allocator.free(entries);
    try std.testing.expectEqualSlices(Entry, &.{
        .restore,
        .{ .rewind = 30_000 },
        .{ .rewind = 60_000 },
        .{ .rewind = 90_000 },
        .pending,
        .{ .saved = 2 },
        .{ .saved = 1 },
    }, entries);
}

test "Save States finds Pending after Restore and any rewinds" {
    try std.testing.expectEqual(@as(usize, 0), pendingIndex(false, 0));
    try std.testing.expectEqual(@as(usize, 1), pendingIndex(false, 1));
    try std.testing.expectEqual(@as(usize, 3), pendingIndex(false, 3));
    try std.testing.expectEqual(@as(usize, 4), pendingIndex(true, 3));
}

test "Save States titles a rewind with its age in play time" {
    const title = subject.TestAccess.entryTitle;
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("20 SECONDS AGO", title(.{ .rewind = 90_000 }, 110_500, &buf));
    try std.testing.expectEqualStrings("1 MIN 20 SEC AGO", title(.{ .rewind = 30_000 }, 110_500, &buf));
    // Play time never runs behind a state, but a wrong value must not underflow.
    try std.testing.expectEqualStrings("JUST NOW", title(.{ .rewind = 90_000 }, 0, &buf));
    try std.testing.expectEqualStrings("STATE 7", title(.{ .saved = 7 }, 0, &buf));
}

/// Restore, three rewinds, Pending and one save, with no previews on file.
fn rewindMenu() !Menu {
    const rewinds = [_]u64{ 30_000, 60_000, 90_000 };
    var menu = try menuWithEntries(try buildEntries(std.testing.allocator, true, &rewinds, true, &.{1}), 4);
    menu.has_restore = true;
    menu.rewinds = .{ .ids = rewinds, .len = 3 };
    menu.play_ms = 110_000;
    menu.transition = .none;
    for (&menu.preview_cards, 0..) |*card, index| card.entry_index = index;
    return menu;
}

test "Save States ignores Delete on a rewind" {
    var menu = try rewindMenu();
    defer menu.deinit(std.testing.allocator);
    menu.selected = 2;
    var fns: savestate.CoreFns = undefined;
    try std.testing.expectEqual(Action.stay, menu.handle(.delete, &fns, std.testing.allocator));
    try std.testing.expectEqual(@as(?[]const u8, null), menu.message);
    try std.testing.expectEqual(@as(usize, 6), menu.entries.len);
}

test "Save States rewind footer matches Restore's" {
    var menu = try rewindMenu();
    defer menu.deinit(std.testing.allocator);
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const count = @as(usize, width) * height;
    const pixels = try std.testing.allocator.alloc(u32, count * 3);
    defer std.testing.allocator.free(pixels);
    const footer_start = count - @as(usize, width) * footer.FOOTER_HEIGHT;
    // Restore, a rewind, then a save, which also offers Delete.
    for ([_]usize{ 0, 2, 5 }, 0..) |selected, i| {
        menu.selected = selected;
        menu.renderWithLayout(std.testing.allocator, pixels[i * count ..][0..count], 0, dots_theme, .nintendo);
    }
    try std.testing.expectEqualSlices(u32, pixels[footer_start..count], pixels[count + footer_start .. 2 * count]);
    try std.testing.expect(!std.mem.eql(u32, pixels[footer_start..count], pixels[2 * count + footer_start .. 3 * count]));
}

/// Counts pixels of `colour` in a rectangle of the upright canvas.
fn countIn(pixels: []const u32, x0: u32, x1: u32, y0: u32, y1: u32, colour: u32) usize {
    var n: usize = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        for (pixels[@as(usize, y) * device.config.screen_width ..][x0..x1]) |pixel| n += @intFromBool(pixel == colour);
    }
    return n;
}

test "Save States draws REWIND at the top left and CHEATS at the top right" {
    var menu = try rewindMenu();
    defer menu.deinit(std.testing.allocator);
    menu.selected = 2;
    menu.has_cheats = try std.testing.allocator.alloc(bool, menu.entries.len);
    @memset(menu.has_cheats, false);
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * height);
    defer std.testing.allocator.free(pixels);
    const card = selectedCardRect(menuLayout(width, height, menu.ui_layout), width);
    const middle = card.x + card.width / 2;
    const right = card.x + card.width;
    const bottom = card.y + card.height / 4;

    menu.renderWithLayout(std.testing.allocator, pixels, 0, dots_theme, .nintendo);
    try std.testing.expect(countIn(pixels, card.x, middle, card.y, bottom, dots_theme.accent) > 0);
    try std.testing.expectEqual(@as(usize, 0), countIn(pixels, middle, right, card.y, bottom, dots_theme.accent));

    menu.has_cheats[2] = true;
    menu.renderWithLayout(std.testing.allocator, pixels, 0, dots_theme, .nintendo);
    try std.testing.expect(countIn(pixels, card.x, middle, card.y, bottom, dots_theme.accent) > 0);
    try std.testing.expect(countIn(pixels, middle, right, card.y, bottom, dots_theme.accent) > 0);

    menu.selected = 5;
    menu.renderWithLayout(std.testing.allocator, pixels, 0, dots_theme, .nintendo);
    try std.testing.expectEqual(@as(usize, 0), countIn(pixels, card.x, right, card.y, bottom, dots_theme.accent));
}

test "Save States title and badges use the selected font at every scale" {
    defer atlas.setFont(.exo2);
    var menu = try rewindMenu();
    defer menu.deinit(std.testing.allocator);
    menu.selected = 2;
    menu.has_cheats = try std.testing.allocator.alloc(bool, menu.entries.len);
    @memset(menu.has_cheats, true);
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const count = @as(usize, width) * height;
    const pixels = try std.testing.allocator.alloc(u32, count * 2);
    defer std.testing.allocator.free(pixels);
    const exo2 = pixels[0..count];
    const other = pixels[count..];

    for ([_]u8{ 1, 2, 3 }) |scale| {
        menu.ui_layout = defaultLayout(scale);
        const card = selectedCardRect(menuLayout(width, height, menu.ui_layout), width);
        const middle = card.x + card.width / 2;
        const badges_bottom = card.y + card.height / 4;
        atlas.setFont(.exo2);
        menu.renderWithLayout(std.testing.allocator, exo2, 0, dots_theme, .nintendo);
        for ([_]atlas.Font{ .roboto, .iosevka }) |font| {
            atlas.setFont(font);
            menu.renderWithLayout(std.testing.allocator, other, 0, dots_theme, .nintendo);
            try std.testing.expect(differsIn(exo2, other, 0, width, 0, card.y));
            try std.testing.expect(differsIn(exo2, other, card.x, middle, card.y, badges_bottom));
            try std.testing.expect(differsIn(exo2, other, middle, card.x + card.width, card.y, badges_bottom));
        }
    }
}

/// Reports whether two upright canvases differ anywhere in a rectangle.
fn differsIn(a: []const u32, b: []const u32, x0: u32, x1: u32, y0: u32, y1: u32) bool {
    var y = y0;
    while (y < y1) : (y += 1) {
        const row = @as(usize, y) * device.config.screen_width;
        if (!std.mem.eql(u32, a[row..][x0..x1], b[row..][x0..x1])) return true;
    }
    return false;
}

test "Save States badges that do not fit side by side are stacked" {
    const top = subject.TestAccess.cheatsPillTop;
    const ui = defaultLayout(2);
    try std.testing.expectEqual(@as(i32, 50), top(50, 500, 100.0, 90.0, ui));
    try std.testing.expect(top(50, 180, 100.0, 90.0, ui) >= 50 + @as(i32, @intCast(ui.px(18))));
}

/// A state folder on disk for tests that open the real menu.
const RewindFolder = struct {
    tmp: std.testing.TmpDir,
    buf: [std.fs.max_path_bytes + 1]u8 = undefined,
    len: usize = 0,

    fn init(self: *RewindFolder) !void {
        self.* = .{ .tmp = std.testing.tmpDir(.{}) };
        self.len = try self.tmp.dir.realPath(std.testing.io, self.buf[0..std.fs.max_path_bytes]);
        self.buf[self.len] = 0;
    }
    fn deinit(self: *RewindFolder) void {
        self.tmp.cleanup();
    }
    fn path(self: *const RewindFolder) [:0]const u8 {
        return self.buf[0..self.len :0];
    }
    fn put(self: *RewindFolder, name: []const u8, data: []const u8) !void {
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = data });
    }
};

const rewind_names = [_][]const u8{
    "rewind_00000000000000030000.state",
    "rewind_00000000000000060000.state",
    "rewind_00000000000000090000.state",
};

test "Save States opens on Pending with any number of rewinds" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    for ([_]usize{ 0, 1, 3 }) |count| {
        var folder: RewindFolder = undefined;
        try folder.init();
        defer folder.deinit();
        try folder.put("restore.state", "S");
        for (rewind_names[0..count]) |name| try folder.put(name, "S");
        var menu = try Menu.open(std.testing.allocator, std.testing.io, folder.path(), null);
        defer menu.deinit(std.testing.allocator);
        try std.testing.expectEqual(count + 2, menu.entries.len);
        try std.testing.expectEqual(count + 1, menu.selected);
        try std.testing.expect(menu.entries[menu.selected] == .pending);
        try std.testing.expectEqual(@as(?usize, count + 1), menu.pending_index);
    }
}

test "deleting a save keeps the rewinds and Pending in place" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var folder: RewindFolder = undefined;
    try folder.init();
    defer folder.deinit();
    for (rewind_names) |name| try folder.put(name, "S");
    try folder.put("state_00000000000000000001.state", "S");
    try folder.put("state_00000000000000000002.state", "S");
    var menu = try Menu.open(std.testing.allocator, std.testing.io, folder.path(), null);
    defer menu.deinit(std.testing.allocator);
    menu.transition = .none;
    // A write that was running when the menu opened finishes; the open menu keeps its three.
    try folder.put("rewind_00000000000000120000.state", "S");
    menu.selected = 4;
    var fns: savestate.CoreFns = undefined;
    try std.testing.expectEqual(Action.stay, menu.handle(.delete, &fns, std.testing.allocator));
    try std.testing.expectEqualStrings("Deleted", menu.message.?);
    try std.testing.expectEqualSlices(Entry, &.{
        .{ .rewind = 30_000 },
        .{ .rewind = 60_000 },
        .{ .rewind = 90_000 },
        .pending,
        .{ .saved = 1 },
    }, menu.entries);
    try std.testing.expectEqual(@as(?usize, 3), menu.pending_index);
}

test "loading a rewind brings back its cheats and fills Restore" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    CheatCore.state = .{ 'L', 'I', 'V', 'E' };
    CheatCore.enabled = .{ false, false };
    var folder: RewindFolder = undefined;
    try folder.init();
    defer folder.deinit();
    try folder.tmp.dir.createDirPath(std.testing.io, "Cheats");
    try folder.put("Cheats/g.cht", "cheats = 2\ncheat0_desc = \"A\"\ncheat0_code = \"11\"\ncheat1_desc = \"B\"\ncheat1_code = \"22\"\n");
    try folder.put(rewind_names[0], "PAST");
    try folder.put("rewind_00000000000000030000.cheats", "B\n");
    var rom_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    const rom = try std.fmt.bufPrint(&rom_buf, "{s}/g.gb", .{folder.path()});
    const fns = savestate.CoreFns{
        .retro_serialize_size = CheatCore.size,
        .retro_serialize = CheatCore.save,
        .retro_unserialize = CheatCore.loadState,
        .retro_cheat_reset = CheatCore.reset,
        .retro_cheat_set = CheatCore.set,
    };
    var session = cheats.Session.init(std.testing.allocator, std.testing.io, &fns, "gambatte", rom, folder.path());
    defer session.deinit();
    session.toggle(0);
    var menu = try Menu.open(std.testing.allocator, std.testing.io, folder.path(), null);
    defer menu.deinit(std.testing.allocator);
    menu.cheats = &session;
    menu.transition = .none;
    try std.testing.expectEqualSlices(bool, &.{ true, false }, menu.has_cheats);
    menu.selected = 0;

    try std.testing.expectEqual(Action.loaded, menu.handle(.load, &fns, std.testing.allocator));
    try std.testing.expectEqualStrings("PAST", &CheatCore.state);
    try std.testing.expect(!session.isOn(0));
    try std.testing.expect(session.isOn(1));
    var restore_buf: [std.fs.max_path_bytes + 32]u8 = undefined;
    try std.testing.expect(savestate.load(&fns, std.testing.allocator, savestate.restoreStatePath(&restore_buf, folder.path()).?));
    try std.testing.expectEqualStrings("LIVE", &CheatCore.state);
}

test "a damaged rewind reports a failed load and leaves the game and Restore alone" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    CheatCore.state = .{ 'L', 'I', 'V', 'E' };
    var folder: RewindFolder = undefined;
    try folder.init();
    defer folder.deinit();
    // A sparse header promising a page that is missing.
    try folder.put(rewind_names[0], "ARGNSPS1" ++ "\x04\x00\x00\x00\x00\x00\x00\x00" ++ "\x01");
    try folder.put("restore.state", "REST");
    const fns = savestate.CoreFns{
        .retro_serialize_size = CheatCore.size,
        .retro_serialize = CheatCore.save,
        .retro_unserialize = CheatCore.loadState,
    };
    var menu = try Menu.open(std.testing.allocator, std.testing.io, folder.path(), null);
    defer menu.deinit(std.testing.allocator);
    menu.transition = .none;
    menu.selected = 1;
    try std.testing.expectEqual(Action.stay, menu.handle(.load, &fns, std.testing.allocator));
    try std.testing.expectEqualStrings("Load failed", menu.message.?);
    try std.testing.expectEqualStrings("LIVE", &CheatCore.state);
    const restore = try folder.tmp.dir.readFileAlloc(std.testing.io, "restore.state", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(restore);
    try std.testing.expectEqualStrings("REST", restore);
}

test "the overlay reports a load once" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const video = @import("video/root.zig");
    const overlay = @import("savestate/save_state_overlay.zig");
    var video_state: video.State = .{};
    video.bind(&video_state);
    defer video.unbind();
    CheatCore.state = .{ 'L', 'I', 'V', 'E' };
    var folder: RewindFolder = undefined;
    try folder.init();
    defer folder.deinit();
    try folder.put(rewind_names[0], "PAST");
    const fns = savestate.CoreFns{
        .retro_serialize_size = CheatCore.size,
        .retro_serialize = CheatCore.save,
        .retro_unserialize = CheatCore.loadState,
    };
    const config: overlay.Config = .{
        .io = std.testing.io,
        .slot_dir = folder.path(),
        .ui_layout = defaultLayout(2),
        .button_layout = .nintendo,
        .background = 0,
        .foreground = 0,
        .accent = 0,
        .play_ms = 95_000,
    };
    var input_state: input.State = .{};
    input_state.pending_save_state_open = true;
    var shown: overlay.Overlay = .{};
    defer shown.deinit(std.testing.allocator);
    shown.openIfRequested(std.testing.allocator, &input_state, config);
    const menu = &shown.menu.?;
    try std.testing.expectEqual(@as(u64, 95_000), menu.play_ms);
    menu.transition = .none;

    input_state.save_state_menu_events[0] = .left;
    input_state.save_state_menu_event_count = 1;
    try std.testing.expect(shown.runFrame(std.testing.allocator, &input_state, &fns, config));
    try std.testing.expect(!shown.consumeLoaded());

    input_state.save_state_menu_events[input_state.save_state_menu_event_head] = .load;
    input_state.save_state_menu_event_count = 1;
    try std.testing.expect(shown.runFrame(std.testing.allocator, &input_state, &fns, config));
    try std.testing.expectEqualStrings("PAST", &CheatCore.state);
    try std.testing.expect(shown.consumeLoaded());
    try std.testing.expect(!shown.consumeLoaded());
}
