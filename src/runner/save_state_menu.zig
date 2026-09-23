//! Owns Save States slot selection, preview cards, actions, and transitions.

const std = @import("std");
const z2d = @import("z2d");
const device = @import("device");
const core_frame = @import("core_frame");
const input = @import("input.zig");
const savestate = @import("savestate.zig");
const video = @import("video.zig");
const atlas = @import("atlas");
const footer = @import("footer");
const theme_mod = @import("theme");

const slot_count = 11;
const max_preview_width: u32 = @as(u32, device.config.screen_width) * 4;
const max_preview_height: u32 = @as(u32, device.config.screen_height) * 4;
const preview_width: u32 = @as(u32, device.config.screen_width) / 2;
const preview_height: u32 = @as(u32, device.config.screen_height) / 2;
const transition_duration_ns: u64 = 200_000_000;
const selection_animation_duration_ns: u64 = 120_000_000;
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

const SelectionAnimation = struct {
    from_position: f32,
    started_ns: u64,
};

const CardGeometry = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
};

/// The active in-runner Save States menu.
pub const Menu = struct {
    /// Selects the face-button labels used in the runner footer.
    pub const ButtonLayout = enum { nintendo, playstation };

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
    /// Stores the starting position of the active slot-selection lerp.
    selection_animation: ?SelectionAnimation = null,
    /// Lazily caches preview compositions by slot while selection moves between them.
    preview_cards: [slot_count]PreviewCard = [_]PreviewCard{.{}} ** slot_count,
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

    /// Refreshes the selected slot and adjacent preview compositions.
    pub fn refreshVisiblePreviews(self: *Menu, allocator: std.mem.Allocator, io: std.Io) void {
        _ = io;
        self.clearPreviewCards(allocator);
        const current_position = self.selectionPositionAt(monotonicNs());
        self.ensurePreviewRange(allocator, current_position, @floatFromInt(self.selected));
    }

    fn ensurePreviewRange(self: *Menu, allocator: std.mem.Allocator, from_position: f32, to_position: f32) void {
        const first_index = @max(0, @as(i32, @intFromFloat(@floor(@min(from_position, to_position)))) - 1);
        const last_index = @min(@as(i32, slot_count - 1), @as(i32, @intFromFloat(@ceil(@max(from_position, to_position)))) + 1);
        var index = first_index;
        while (index <= last_index) : (index += 1) {
            const menu_index: u8 = @intCast(index);
            var card = &self.preview_cards[index];
            if (card.menu_index == menu_index) continue;
            card.menu_index = menu_index;
            if (!self.slots[index].occupied) continue;

            var path_buf: [1024]u8 = undefined;
            const path = self.previewPath(&path_buf, menu_index) orelse continue;
            var record = savestate.readFrameRecord(allocator, path, max_preview_width, max_preview_height) catch continue;
            defer record.deinit();

            const pixel_count = std.math.mul(usize, @as(usize, preview_width), preview_height) catch continue;
            const pixels = allocator.alloc(u32, pixel_count) catch continue;
            @memset(pixels, 0xff000000);
            if (!video.renderCorePreview(pixels, .{ .x = 0, .y = 0, .width = preview_width, .height = preview_height }, record.frame)) {
                allocator.free(pixels);
                continue;
            }
            card.pixels = pixels;
        }
    }

    fn selectionPositionAt(self: *const Menu, now_ns: u64) f32 {
        if (self.selection_animation) |animation| {
            return interpolatedSelectionPosition(
                animation.from_position,
                @floatFromInt(self.selected),
                animation.started_ns,
                now_ns,
            );
        }
        return @floatFromInt(self.selected);
    }

    fn selectAt(self: *Menu, target: u8, now_ns: u64, allocator: std.mem.Allocator) void {
        const from_position = self.selectionPositionAt(now_ns);
        self.selected = target;
        self.selection_animation = .{ .from_position = from_position, .started_ns = now_ns };
        self.ensurePreviewRange(allocator, from_position, @floatFromInt(target));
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
                    self.selectAt(self.selected - 1, monotonicNs(), allocator);
                }
            },
            .right => {
                if (@as(usize, self.selected) + 1 < slot_count) {
                    self.selectAt(self.selected + 1, monotonicNs(), allocator);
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

    /// Clears the runner canvas, draws screenshot cards, and renders launcher-style footer hints.
    pub fn renderWithLayout(
        self: *const Menu,
        allocator: std.mem.Allocator,
        pixels: []u32,
        now_ns: i64,
        theme: Menu.Theme,
        button_layout: ButtonLayout,
    ) void {
        const width: u32 = @intCast(device.config.screen_width);
        const height: u32 = @intCast(device.config.screen_height);
        const required = std.math.mul(usize, @as(usize, width), @as(usize, height)) catch return;
        if (pixels.len < required) return;
        @memset(pixels[0..required], theme.background);

        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        const transition_t = @min(1.0, @as(f32, @floatFromInt(now -| self.transition_started_ns)) / @as(f32, @floatFromInt(transition_duration_ns)));
        const entry_t = if (self.transition == .entry) easeOutCubic(transition_t) else 1.0;
        const close_t = if (self.transition == .closing) transition_t else 0.0;
        const selection_position = self.selectionPositionAt(now);

        const selected_width = width * 55 / 100;
        const selected_height = height * 55 / 100;
        const selected_y = (height - selected_height) / 2;
        const slide_y = @as(i32, @intFromFloat((1.0 - entry_t + close_t) * 44.0));

        var draw_order: [slot_count]u8 = undefined;
        for (&draw_order, 0..) |*index, value| index.* = @intCast(value);
        for (0..slot_count) |first| {
            for (first + 1..slot_count) |second| {
                const first_distance = @abs(@as(f32, @floatFromInt(draw_order[first])) - selection_position);
                const second_distance = @abs(@as(f32, @floatFromInt(draw_order[second])) - selection_position);
                if (first_distance < second_distance) {
                    const swap = draw_order[first];
                    draw_order[first] = draw_order[second];
                    draw_order[second] = swap;
                }
            }
        }
        for (draw_order, 0..) |index, order| {
            if (index == self.selected) {
                draw_order[order] = draw_order[slot_count - 1];
                draw_order[slot_count - 1] = index;
                break;
            }
        }

        for (draw_order) |menu_index| {
            const card_position = @as(f32, @floatFromInt(menu_index)) - selection_position;
            const geometry = selectionCardGeometry(width, height, card_position);
            const card_width: u32 = @intFromFloat(@max(1.0, @round(geometry.width)));
            const card_height: u32 = @intFromFloat(@max(1.0, @round(geometry.height)));
            const card_x: i32 = @intFromFloat(@floor(geometry.x));
            const card_y: i32 = @intFromFloat(@floor(geometry.y + @as(f32, @floatFromInt(slide_y))));
            if (card_y >= @as(i32, @intCast(height))) continue;

            const slot = self.slots[menu_index];
            const card = self.preview_cards[menu_index];
            if (card.menu_index == menu_index) {
                if (card.pixels) |preview| {
                    const shown = containedRect(card_width, card_height, preview_width, preview_height);
                    blitScaled(
                        pixels,
                        width,
                        height,
                        preview,
                        preview_width,
                        preview_height,
                        card_x + @as(i32, @intCast(shown.x)),
                        card_y + @as(i32, @intCast(shown.y)),
                        shown.width,
                        shown.height,
                    );
                } else {
                    const unavailable = if (slot.occupied) "NO PREVIEW" else "EMPTY SLOT";
                    const card_right = geometry.x + geometry.width;
                    if (geometry.x >= 0.0 and card_right <= @as(f32, @floatFromInt(width))) {
                        drawCenteredText(pixels, width, unavailable, theme.foreground, @intCast(card_x), @intCast(card_y + @as(i32, @intCast(card_height / 2)) - 10), card_width);
                    }
                }
            }
        }

        if (self.transition == .loading) {
            const loading_t = easeInCubic(transition_t);
            const expanded_w = @max(selected_width, @as(u32, @intFromFloat(@as(f32, @floatFromInt(width)) * loading_t)));
            const expanded_h = @max(selected_height, @as(u32, @intFromFloat(@as(f32, @floatFromInt(height)) * loading_t)));
            const expanded_x = (width -| expanded_w) / 2;
            const expanded_y = (height -| expanded_h) / 2;
            const selected_cache = self.preview_cards[self.selected].pixels;
            if (self.preview_cards[self.selected].menu_index == self.selected) {
                if (selected_cache) |preview| {
                    blitScaled(pixels, width, height, preview, preview_width, preview_height, @intCast(expanded_x), @intCast(expanded_y), expanded_w, expanded_h);
                }
            }
        }

        const selected_slot = self.slots[self.selected];
        const selected_title = if (selected_slot.is_restore) "RESTORE" else slotTitle(selected_slot.manual_slot);
        const selected_status: []const u8 = if (selected_slot.is_restore)
            (if (selected_slot.occupied) "LOAD ONLY" else "EMPTY")
        else if (selected_slot.occupied)
            "SAVED"
        else
            "EMPTY";
        const title_y = selected_y -| 62 + @as(u32, @intCast(@max(slide_y, 0)));
        drawCenteredTextWithAtlas(&atlas.bold_28, pixels, width, selected_title, theme.foreground, 0, title_y, width);
        drawCenteredText(pixels, width, selected_status, if (selected_slot.occupied) theme.accent else theme.foreground, 0, title_y + 30, width);

        if (self.message) |message| {
            if (now <= self.message_expiry_ns) {
                drawCenteredText(pixels, width, message, theme.accent, 110, height - footer.FOOTER_HEIGHT - 34, width - 220);
            }
        }

        var surface = z2d.Surface{ .image_surface_argb = .{
            .buf = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(pixels[0..required])),
            .width = @intCast(width),
            .height = @intCast(height),
        } };
        var footer_ctx = z2d.Context.init(self.io, allocator, &surface);
        defer footer_ctx.deinit();
        footer_ctx.translate(@floatFromInt(width), @floatFromInt(height));
        footer_ctx.rotate(std.math.pi);
        const footer_theme: theme_mod.Theme = .{
            .background = theme.background,
            .foreground = theme.foreground,
            .accent = theme.accent,
        };
        switch (button_layout) {
            .nintendo => footer.drawFooter(&footer_ctx, pixels, width, .save_states, footer_theme, false, .nintendo, 0.0) catch {},
            .playstation => footer.drawFooter(&footer_ctx, pixels, width, .save_states, footer_theme, false, .playstation, 0.0) catch {},
        }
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

/// Maps raw runner face-button actions to launcher semantics for PlayStation layout.
pub fn eventForButtonLayout(event: input.SaveStateMenuEvent, button_layout: Menu.ButtonLayout) input.SaveStateMenuEvent {
    return switch (button_layout) {
        .nintendo => event,
        .playstation => switch (event) {
            .load => .close,
            .close => .load,
            .save => .delete,
            .delete => .save,
            .left, .right => event,
        },
    };
}

fn easeOutCubic(t: f32) f32 {
    const clamped = @max(0.0, @min(1.0, t));
    const inverse = 1.0 - clamped;
    return 1.0 - inverse * inverse * inverse;
}

fn interpolatedSelectionPosition(from: f32, target: f32, started_ns: u64, now_ns: u64) f32 {
    const elapsed_ns = now_ns -| started_ns;
    const progress = @min(1.0, @as(f32, @floatFromInt(elapsed_ns)) / @as(f32, @floatFromInt(selection_animation_duration_ns)));
    return from + (target - from) * easeOutCubic(progress);
}

fn selectionCardGeometry(width: u32, height: u32, relative_position: f32) CardGeometry {
    const selected_width: f32 = @floatFromInt(width * 55 / 100);
    const selected_height: f32 = @floatFromInt(height * 55 / 100);
    const adjacent_width: f32 = @floatFromInt(width * 27 / 100);
    const adjacent_height: f32 = @floatFromInt(height * 27 / 100);
    const emphasis = 1.0 - @min(1.0, @abs(relative_position));
    const card_width = adjacent_width + (selected_width - adjacent_width) * emphasis;
    const card_height = adjacent_height + (selected_height - adjacent_height) * emphasis;
    const width_f: f32 = @floatFromInt(width);
    const height_f: f32 = @floatFromInt(height);
    const side_step = width_f / 2.0 - (24.0 + adjacent_width / 2.0);
    const center_x = width_f / 2.0 + relative_position * side_step;

    return .{
        .x = center_x - card_width / 2.0,
        .y = height_f / 2.0 - card_height / 2.0,
        .width = card_width,
        .height = card_height,
    };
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

fn blitScaled(destination: []u32, width: u32, height: u32, source: []const u32, source_width: u32, source_height: u32, x: i32, y: i32, draw_width: u32, draw_height: u32) void {
    if (source_width == 0 or source_height == 0 or draw_width == 0 or draw_height == 0) return;
    const left: i64 = @max(0, x);
    const top: i64 = @max(0, y);
    const right: i64 = @min(@as(i64, @intCast(width)), @as(i64, x) + @as(i64, @intCast(draw_width)));
    const bottom: i64 = @min(@as(i64, @intCast(height)), @as(i64, y) + @as(i64, @intCast(draw_height)));
    if (left >= right or top >= bottom) return;

    var destination_y = top;
    while (destination_y < bottom) : (destination_y += 1) {
        const source_offset_y: u64 = @intCast(destination_y - @as(i64, y));
        const source_y: u32 = @intCast(@min(@as(u64, source_height - 1), source_offset_y * source_height / draw_height));
        var destination_x = left;
        while (destination_x < right) : (destination_x += 1) {
            const source_offset_x: u64 = @intCast(destination_x - @as(i64, x));
            const source_x: u32 = @intCast(@min(@as(u64, source_width - 1), source_offset_x * source_width / draw_width));
            destination[physicalIndex(width, height, @intCast(destination_x), @intCast(destination_y))] = source[@as(usize, source_y) * source_width + source_x];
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
    drawCenteredTextWithAtlas(&atlas.regular_28, pixels, width, text, color, x, y, available_width);
}

fn drawCenteredTextWithAtlas(font_atlas: anytype, pixels: []u32, width: u32, text: []const u8, color: u32, x: u32, y: u32, available_width: u32) void {
    const text_width = atlas.measureText(font_atlas, text);
    const start_x: f32 = @as(f32, @floatFromInt(x)) + @max(0.0, (@as(f32, @floatFromInt(available_width)) - text_width) / 2.0);
    atlas.drawText(font_atlas, pixels, width, text, start_x, @floatFromInt(y), color);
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
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);

    const retained_preview = try std.testing.allocator.alloc(u32, @as(usize, preview_width) * preview_height);
    @memset(retained_preview, 0xff123456);
    menu.preview_cards[0] = .{ .menu_index = 0, .pixels = retained_preview };

    const started_ns: u64 = 10_000;
    menu.selectAt(1, started_ns, std.testing.allocator);
    try std.testing.expectEqual(@as(u8, 1), menu.selected);
    try std.testing.expect(menu.preview_cards[0].pixels != null);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), menu.selectionPositionAt(started_ns), 0.0001);

    const retarget_ns = started_ns + selection_animation_duration_ns / 2;
    const in_flight_position = menu.selectionPositionAt(retarget_ns);
    menu.selectAt(2, retarget_ns, std.testing.allocator);
    try std.testing.expectEqual(@as(u8, 2), menu.selected);
    try std.testing.expect(menu.preview_cards[0].pixels != null);
    try std.testing.expectApproxEqAbs(in_flight_position, menu.selectionPositionAt(retarget_ns), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), menu.selectionPositionAt(retarget_ns + selection_animation_duration_ns), 0.0001);
}

test "Save States Right input begins the selection animation" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    var fns: savestate.CoreFns = undefined;
    menu.transition = .none;

    try std.testing.expectEqual(Action.stay, menu.handle(.right, &fns, std.testing.allocator, null));

    try std.testing.expectEqual(@as(u8, 1), menu.selected);
    try std.testing.expect(menu.selection_animation != null);
}

test "Save States card geometry lerps between selected and side poses" {
    const width: u32 = @intCast(device.config.screen_width);
    const height: u32 = @intCast(device.config.screen_height);
    const selected_width = width * 55 / 100;
    const selected_height = height * 55 / 100;
    const adjacent_width = width * 27 / 100;
    const adjacent_height = height * 27 / 100;

    const selected = selectionCardGeometry(width, height, 0.0);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(width - selected_width)) / 2.0, selected.x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(height - selected_height)) / 2.0, selected.y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(selected_width)), selected.width, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(selected_height)), selected.height, 0.001);

    const side = selectionCardGeometry(width, height, 1.0);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(width - adjacent_width - 24)), side.x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(height - adjacent_height)) / 2.0, side.y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(adjacent_width)), side.width, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(adjacent_height)), side.height, 0.001);

    const midway = selectionCardGeometry(width, height, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(selected_width + adjacent_width)) / 2.0, midway.width, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(selected_height + adjacent_height)) / 2.0, midway.height, 0.001);
    const side_step = @as(f32, @floatFromInt(width)) / 2.0 - (24.0 + @as(f32, @floatFromInt(adjacent_width)) / 2.0);
    const midpoint_center = @as(f32, @floatFromInt(width)) / 2.0 + side_step / 2.0;
    try std.testing.expectApproxEqAbs(midpoint_center - midway.width / 2.0, midway.x, 0.001);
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
    menu.preview_cards[0] = .{ .menu_index = 0, .pixels = previous_preview };
    menu.preview_cards[1] = .{ .menu_index = 1, .pixels = selected_preview };
    menu.preview_cards[2] = .{ .menu_index = 2, .pixels = next_preview };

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
    try std.testing.expect(menu.slots[0].is_restore);
    try std.testing.expect(!menu.slots[0].occupied);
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
    menu.preview_cards[0] = .{ .menu_index = 0, .pixels = preview };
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

test "Save States menu close action completes its runner animation" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    var fns: savestate.CoreFns = undefined;

    try std.testing.expectEqual(Action.close, menu.handle(.close, &fns, std.testing.allocator, null));
    const closes_at = menu.transition_started_ns + transition_duration_ns;
    try std.testing.expect(!menu.transitionComplete(@intCast(closes_at - 1)));
    try std.testing.expect(menu.transitionComplete(@intCast(closes_at)));
}
