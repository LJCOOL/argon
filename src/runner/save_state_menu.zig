//! Owns Save States slot selection, preview cards, actions, and transitions.

const std = @import("std");
const device = @import("device");
const core_frame = @import("core_frame");
const input = @import("input.zig");
const savestate = @import("savestate.zig");
const video = @import("video.zig");
const atlas = @import("atlas");

const slot_count = 11;
const max_preview_width: u32 = @as(u32, device.config.screen_width) * 4;
const max_preview_height: u32 = @as(u32, device.config.screen_height) * 4;
const preview_width: u32 = @as(u32, device.config.screen_width) / 2;
const preview_height: u32 = @as(u32, device.config.screen_height) / 2;
const transition_duration_ns: u64 = 200_000_000;
const message_duration_ns: u64 = 1_500_000_000;

/// Result of one user action in the modal menu.
pub const Action = enum { stay, close, loaded };

/// Describes one Restore or manual slot.
pub const Slot = struct {
    /// Uses display order: Restore is 0 and manual slot 01 is 1.
    menu_index: u8,
    /// Is true only for the load-only Restore slot.
    is_restore: bool,
    /// Stores the manual slot number, or zero for Restore.
    manual_slot: u8,
    /// Indicates whether the corresponding state file exists.
    occupied: bool,
};

const PreviewCard = struct {
    menu_index: ?u8 = null,
    pixels: ?[]u32 = null,
};

const Transition = enum { entry, none, closing, loading };

/// The active in-runner Save States menu.
pub const Menu = struct {
    /// The three theme colors used by the in-runner Save States view.
    pub const Theme = struct {
        background: u32,
        foreground: u32,
        accent: u32,
    };

    /// Owns a NUL-terminated copy of the game's per-slot directory.
    slot_dir: [:0]u8,
    /// Stores the I/O interface used for subsequent preview refreshes.
    io: std.Io,
    /// Stores Restore followed by manual slots 01 through 10.
    slots: [slot_count]Slot,
    /// Identifies the selected display-order slot.
    selected: u8 = 0,
    /// Caches the selected and adjacent card previews.
    preview_cards: [3]PreviewCard = .{ .{}, .{}, .{} },
    /// Stores a temporary outcome message.
    message: ?[]const u8 = null,
    /// Gives the message's expiry time in monotonic nanoseconds.
    message_expiry_ns: u64 = 0,
    /// Identifies the current menu transition.
    transition: Transition = .entry,
    /// Gives the transition start in monotonic nanoseconds.
    transition_started_ns: u64,

    /// Opens the modal menu, reads state-file occupancy, and prepares visible previews.
    pub fn open(allocator: std.mem.Allocator, io: std.Io, slot_dir: [:0]const u8) !Menu {
        const owned_dir = try allocator.dupeZ(u8, slot_dir);
        errdefer allocator.free(owned_dir);

        const bitmap = savestate.enumerateManualSlots(slot_dir);
        var slots: [slot_count]Slot = undefined;
        slots[0] = .{
            .menu_index = 0,
            .is_restore = true,
            .manual_slot = 0,
            .occupied = (bitmap & (@as(u128, 1) << savestate.restore_slot_bit)) != 0,
        };
        for (1..slot_count) |index| {
            const manual_slot: u8 = @intCast(index);
            slots[index] = .{
                .menu_index = manual_slot,
                .is_restore = false,
                .manual_slot = manual_slot,
                .occupied = (bitmap & (@as(u128, 1) << @intCast(manual_slot - 1))) != 0,
            };
        }

        var menu: Menu = .{
            .slot_dir = owned_dir,
            .io = io,
            .slots = slots,
            .transition_started_ns = monotonicNs(),
        };
        menu.refreshVisiblePreviews(allocator, io);
        return menu;
    }

    /// Loads the selected and adjacent records into small transformed card buffers.
    pub fn refreshVisiblePreviews(self: *Menu, allocator: std.mem.Allocator, io: std.Io) void {
        _ = io;
        self.clearPreviewCards(allocator);

        const selected: usize = self.selected;
        const visible_indices = [_]?u8{
            if (selected > 0) @intCast(selected - 1) else null,
            @intCast(selected),
            if (selected + 1 < slot_count) @intCast(selected + 1) else null,
        };
        for (&self.preview_cards, visible_indices) |*card, maybe_index| {
            const index = maybe_index orelse continue;
            card.menu_index = index;
            if (!self.slots[index].occupied) continue;

            var path_buf: [1024]u8 = undefined;
            const path = self.previewPath(&path_buf, index) orelse continue;
            var record = savestate.readFrameRecord(allocator, path, max_preview_width, max_preview_height) catch continue;
            defer record.deinit();

            const pixel_count = std.math.mul(usize, @as(usize, preview_width), @as(usize, preview_height)) catch continue;
            const pixels = allocator.alloc(u32, pixel_count) catch continue;
            @memset(pixels, 0xff000000);
            if (!video.renderCorePreview(pixels, .{ .x = 0, .y = 0, .width = preview_width, .height = preview_height }, record.frame)) {
                allocator.free(pixels);
                continue;
            }
            card.pixels = pixels;
        }
    }

    /// Handles a modal input action against the paused live core.
    pub fn handle(
        self: *Menu,
        event: input.SaveStateMenuEvent,
        fns: *const savestate.CoreFns,
        allocator: std.mem.Allocator,
        frame: ?core_frame.FrameView,
    ) Action {
        if (self.transition == .closing or self.transition == .loading) return .stay;
        switch (event) {
            .left => {
                if (self.selected > 0) {
                    self.selected -= 1;
                    self.refreshVisiblePreviews(allocator, self.io);
                }
            },
            .right => {
                if (@as(usize, self.selected) + 1 < slot_count) {
                    self.selected += 1;
                    self.refreshVisiblePreviews(allocator, self.io);
                }
            },
            .save => {
                const slot = self.slots[self.selected];
                if (slot.is_restore) return .stay;
                switch (savestate.saveManualFromCore(fns, allocator, self.slot_dir, slot.manual_slot, frame)) {
                    .failed => self.setMessage("Save failed"),
                    .saved => {
                        self.slots[self.selected].occupied = true;
                        self.setMessage("Saved");
                        self.refreshVisiblePreviews(allocator, self.io);
                    },
                    .saved_without_preview => {
                        self.slots[self.selected].occupied = true;
                        self.setMessage("Saved without preview");
                        self.refreshVisiblePreviews(allocator, self.io);
                    },
                }
            },
            .load => {
                const slot = self.slots[self.selected];
                if (!slot.occupied) return .stay;
                var path_buf: [1024]u8 = undefined;
                const path = self.statePath(&path_buf, self.selected) orelse {
                    self.setMessage("Load failed");
                    return .stay;
                };
                if (!savestate.load(fns, allocator, path)) {
                    self.setMessage("Load failed");
                    return .stay;
                }
                self.transition = .loading;
                self.transition_started_ns = monotonicNs();
                self.setMessage("Loaded");
                return .loaded;
            },
            .delete => {
                const slot = self.slots[self.selected];
                if (slot.is_restore or !slot.occupied) return .stay;
                savestate.deleteManualSlot(self.slot_dir, slot.manual_slot);
                const bitmap = savestate.enumerateManualSlots(self.slot_dir);
                const still_occupied = (bitmap & (@as(u128, 1) << @intCast(slot.manual_slot - 1))) != 0;
                self.slots[self.selected].occupied = still_occupied;
                if (still_occupied) {
                    self.setMessage("Delete failed");
                } else {
                    self.setMessage("Deleted");
                    self.refreshVisiblePreviews(allocator, self.io);
                }
            },
            .close => {
                self.transition = .closing;
                self.transition_started_ns = monotonicNs();
                return .close;
            },
        }
        return .stay;
    }

    /// Reports when a close or successful-load transition is complete.
    pub fn transitionComplete(self: *const Menu, now_ns: i64) bool {
        if (self.transition != .closing and self.transition != .loading) return false;
        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        return now -| self.transition_started_ns >= transition_duration_ns;
    }

    /// Releases the owned slot path and cached preview pixels.
    pub fn deinit(self: *Menu, allocator: std.mem.Allocator) void {
        self.clearPreviewCards(allocator);
        allocator.free(self.slot_dir);
    }

    /// Clears the full runner canvas and draws the Save States view.
    pub fn render(self: *const Menu, pixels: []u32, now_ns: i64, theme: Menu.Theme) void {
        const width: u32 = @intCast(device.config.screen_width);
        const height: u32 = @intCast(device.config.screen_height);
        const required = std.math.mul(usize, @as(usize, width), @as(usize, height)) catch return;
        if (pixels.len < required) return;
        @memset(pixels[0..required], theme.background);

        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        const transition_t = @min(1.0, @as(f32, @floatFromInt(now -| self.transition_started_ns)) / @as(f32, @floatFromInt(transition_duration_ns)));
        const entry_t = if (self.transition == .entry) easeOutCubic(transition_t) else 1.0;
        const close_t = if (self.transition == .closing) transition_t else 0.0;

        const selected_width = width * 46 / 100;
        const selected_height = height * 52 / 100;
        const adjacent_width = width * 27 / 100;
        const adjacent_height = height * 42 / 100;
        const selected_x = (width - selected_width) / 2;
        const selected_y = (height - selected_height) / 2;
        const adjacent_y = (height - adjacent_height) / 2;
        const slide_y = @as(i32, @intFromFloat((1.0 - entry_t + close_t) * 44.0));

        const draw_order = [_]i32{ -1, 1, 0 };
        for (draw_order) |relative| {
            const raw_index = @as(i32, self.selected) + relative;
            if (raw_index < 0 or raw_index >= slot_count) continue;
            const menu_index: u8 = @intCast(raw_index);
            const is_selected = relative == 0;
            const card_width = if (is_selected) selected_width else adjacent_width;
            const card_height = if (is_selected) selected_height else adjacent_height;
            const card_x = if (is_selected)
                selected_x
            else if (relative < 0)
                @as(u32, 24)
            else
                width - adjacent_width - 24;
            const card_y = (if (is_selected) selected_y else adjacent_y) + @as(u32, @intCast(@max(slide_y, 0)));
            if (card_y >= height) continue;

            const card_fill: u32 = if (is_selected) 0xff201d28 else 0xff17151c;
            fillRect(pixels, width, height, card_x, card_y, card_width, card_height, card_fill);
            outlineRect(pixels, width, height, card_x, card_y, card_width, card_height, if (is_selected) theme.accent else 0xff57515f, if (is_selected) 3 else 2);

            const slot = self.slots[menu_index];
            const title = if (slot.is_restore) "RESTORE" else slotTitle(slot.manual_slot);
            atlas.drawText(&atlas.regular_28, pixels, width, title, @floatFromInt(card_x + 18), @floatFromInt(card_y + 14), theme.foreground);

            const inset: u32 = if (is_selected) 18 else 12;
            const preview_x = card_x + inset;
            const preview_y = card_y + 60;
            const preview_w = card_width -| inset * 2;
            const preview_h = card_height -| 124;
            fillRect(pixels, width, height, preview_x, preview_y, preview_w, preview_h, 0xff080808);
            const cache_index: usize = @intCast(relative + 1);
            if (self.preview_cards[cache_index].menu_index == menu_index) {
                if (self.preview_cards[cache_index].pixels) |preview| {
                    const shown = containedRect(preview_w, preview_h, preview_width, preview_height);
                    blitScaled(pixels, width, height, preview, preview_width, preview_height, preview_x + shown.x, preview_y + shown.y, shown.width, shown.height);
                } else {
                    const unavailable = if (slot.occupied) "NO PREVIEW" else "EMPTY SLOT";
                    drawCenteredText(pixels, width, unavailable, theme.foreground, preview_x, preview_y + preview_h / 2 - 10, preview_w);
                }
            }

            const slot_state: []const u8 = if (slot.is_restore)
                (if (slot.occupied) "LOAD ONLY" else "EMPTY")
            else if (slot.occupied)
                "SAVED"
            else
                "EMPTY";
            atlas.drawText(&atlas.regular_28, pixels, width, slot_state, @floatFromInt(card_x + 18), @floatFromInt(card_y + card_height - 48), if (slot.occupied) theme.accent else theme.foreground);
        }

        if (self.transition == .loading) {
            const loading_t = easeInCubic(transition_t);
            const expanded_w = @max(selected_width, @as(u32, @intFromFloat(@as(f32, @floatFromInt(width)) * loading_t)));
            const expanded_h = @max(selected_height, @as(u32, @intFromFloat(@as(f32, @floatFromInt(height)) * loading_t)));
            const expanded_x = (width -| expanded_w) / 2;
            const expanded_y = (height -| expanded_h) / 2;
            const selected_cache = self.preview_cards[1].pixels;
            if (self.preview_cards[1].menu_index == self.selected) {
                if (selected_cache) |preview| {
                    blitScaled(pixels, width, height, preview, preview_width, preview_height, expanded_x, expanded_y, expanded_w, expanded_h);
                }
            }
        }

        if (self.message) |message| {
            if (now <= self.message_expiry_ns) {
                drawCenteredText(pixels, width, message, theme.accent, 110, height - 122, width - 220);
            }
        }
        drawCenteredText(pixels, width, "LEFT / RIGHT SELECT    A LOAD    B CLOSE", theme.foreground, 70, height - 78, width - 140);
        const selected_hint = if (self.slots[self.selected].is_restore) "RESTORE IS LOAD ONLY" else "Y SAVE    X DELETE";
        drawCenteredText(pixels, width, selected_hint, theme.foreground, 70, height - 44, width - 140);
    }

    fn clearPreviewCards(self: *Menu, allocator: std.mem.Allocator) void {
        for (&self.preview_cards) |*card| {
            if (card.pixels) |pixels| allocator.free(pixels);
            card.* = .{};
        }
    }

    fn previewPath(self: *const Menu, buf: []u8, menu_index: u8) ?[:0]const u8 {
        if (menu_index == 0) return savestate.restoreScreenshotPath(buf, self.slot_dir);
        return savestate.manualScreenshotPath(buf, self.slot_dir, menu_index);
    }

    fn statePath(self: *const Menu, buf: []u8, menu_index: u8) ?[:0]const u8 {
        if (menu_index == 0) return savestate.restoreStatePath(buf, self.slot_dir);
        return savestate.manualStatePath(buf, self.slot_dir, menu_index);
    }

    fn setMessage(self: *Menu, message: []const u8) void {
        self.message = message;
        self.message_expiry_ns = monotonicNs() + message_duration_ns;
    }
};

fn easeOutCubic(t: f32) f32 {
    const clamped = @max(0.0, @min(1.0, t));
    const inverse = 1.0 - clamped;
    return 1.0 - inverse * inverse * inverse;
}

fn easeInCubic(t: f32) f32 {
    const clamped = @max(0.0, @min(1.0, t));
    return clamped * clamped * clamped;
}

fn slotTitle(slot_num: u8) []const u8 {
    return switch (slot_num) {
        1 => "SLOT 01",
        2 => "SLOT 02",
        3 => "SLOT 03",
        4 => "SLOT 04",
        5 => "SLOT 05",
        6 => "SLOT 06",
        7 => "SLOT 07",
        8 => "SLOT 08",
        9 => "SLOT 09",
        10 => "SLOT 10",
        else => "SLOT",
    };
}

fn physicalIndex(width: u32, height: u32, logical_x: u32, logical_y: u32) usize {
    const physical_x = width - 1 - logical_x;
    const physical_y = height - 1 - logical_y;
    return @as(usize, physical_y) * width + physical_x;
}

fn fillRect(pixels: []u32, width: u32, height: u32, x: u32, y: u32, rect_width: u32, rect_height: u32, color: u32) void {
    if (x >= width or y >= height) return;
    const end_x = @min(width, x +| rect_width);
    const end_y = @min(height, y +| rect_height);
    var logical_y = y;
    while (logical_y < end_y) : (logical_y += 1) {
        var logical_x = x;
        while (logical_x < end_x) : (logical_x += 1) {
            pixels[physicalIndex(width, height, logical_x, logical_y)] = color;
        }
    }
}

fn outlineRect(pixels: []u32, width: u32, height: u32, x: u32, y: u32, rect_width: u32, rect_height: u32, color: u32, thickness: u32) void {
    fillRect(pixels, width, height, x, y, rect_width, thickness, color);
    fillRect(pixels, width, height, x, y +| rect_height -| thickness, rect_width, thickness, color);
    fillRect(pixels, width, height, x, y, thickness, rect_height, color);
    fillRect(pixels, width, height, x +| rect_width -| thickness, y, thickness, rect_height, color);
}

fn blitScaled(destination: []u32, width: u32, height: u32, source: []const u32, source_width: u32, source_height: u32, x: u32, y: u32, draw_width: u32, draw_height: u32) void {
    if (source_width == 0 or source_height == 0 or draw_width == 0 or draw_height == 0 or x >= width or y >= height) return;
    const copy_width = @min(draw_width, width - x);
    const copy_height = @min(draw_height, height - y);
    var row: u32 = 0;
    while (row < copy_height) : (row += 1) {
        const source_y = @min(@as(u32, @intCast((@as(u64, row) * source_height) / draw_height)), source_height - 1);
        var col: u32 = 0;
        while (col < copy_width) : (col += 1) {
            const source_x = @min(@as(u32, @intCast((@as(u64, col) * source_width) / draw_width)), source_width - 1);
            destination[physicalIndex(width, height, x + col, y + row)] = source[@as(usize, source_y) * source_width + source_x];
        }
    }
}

fn containedRect(width: u32, height: u32, source_width: u32, source_height: u32) struct { x: u32, y: u32, width: u32, height: u32 } {
    if (width == 0 or height == 0 or source_width == 0 or source_height == 0) return .{ .x = 0, .y = 0, .width = 0, .height = 0 };
    if (@as(u64, width) * source_height > @as(u64, height) * source_width) {
        const shown_width: u32 = @intCast((@as(u64, height) * source_width) / source_height);
        return .{ .x = (width -| shown_width) / 2, .y = 0, .width = shown_width, .height = height };
    }
    const shown_height: u32 = @intCast((@as(u64, width) * source_height) / source_width);
    return .{ .x = 0, .y = (height -| shown_height) / 2, .width = width, .height = shown_height };
}

fn drawCenteredText(pixels: []u32, width: u32, text: []const u8, color: u32, x: u32, y: u32, available_width: u32) void {
    const text_width = atlas.measureText(&atlas.regular_28, text);
    const start_x: f32 = @as(f32, @floatFromInt(x)) + @max(0.0, (@as(f32, @floatFromInt(available_width)) - text_width) / 2.0);
    atlas.drawText(&atlas.regular_28, pixels, width, text, start_x, @floatFromInt(y), color);
}

fn monotonicNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn testMenu() !Menu {
    var slots: [slot_count]Slot = undefined;
    slots[0] = .{ .menu_index = 0, .is_restore = true, .manual_slot = 0, .occupied = false };
    for (1..slot_count) |index| {
        const slot: u8 = @intCast(index);
        slots[index] = .{ .menu_index = slot, .is_restore = false, .manual_slot = slot, .occupied = false };
    }
    return .{
        .slot_dir = try std.testing.allocator.dupeZ(u8, "test-slots"),
        .io = std.testing.io,
        .slots = slots,
        .transition_started_ns = monotonicNs(),
    };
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

    menu.render(pixels, @intCast(menu.transition_started_ns), theme);

    try std.testing.expectEqual(theme.background, pixels[0]);
    try std.testing.expect(menu.slots[0].is_restore);
    try std.testing.expect(!menu.slots[0].occupied);
}

test "Save States menu close action completes its runner animation" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    var fns: savestate.CoreFns = undefined;

    try std.testing.expectEqual(Action.close, menu.handle(.close, &fns, std.testing.allocator, null));
    const closes_at = menu.transition_started_ns + transition_duration_ns;
    try std.testing.expect(!menu.transitionComplete(@intCast(closes_at - 1)));
    try std.testing.expect(menu.transitionComplete(@intCast(closes_at)));
}
