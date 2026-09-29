//! Owns Save States history selection, preview cards, actions, and transitions.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const z2d = @import("z2d");
const device = @import("device");
const core_frame = @import("core_frame");
const input = @import("input.zig");
const savestate = @import("savestate.zig");
const video = @import("video.zig");
const atlas = @import("atlas");
const footer = @import("footer");
const theme_mod = @import("theme");
const UiLayout = @import("ui_layout");

const preview_cache_count = 5;
const max_preview_width: u32 = @as(u32, device.config.screen_width) * 4;
const max_preview_height: u32 = @as(u32, device.config.screen_height) * 4;
const preview_width: u32 = @as(u32, device.config.screen_width) / 2;
const preview_height: u32 = @as(u32, device.config.screen_height) / 2;
const transition_duration_ns: u64 = 200_000_000;
const selection_animation_duration_ns: u64 = 120_000_000;
const message_duration_ns: u64 = 1_500_000_000;

/// Result of one user action in the modal menu.
pub const Action = enum { stay, close, loaded };

/// Identifies Restore, the temporary capture, or one committed history item.
const Entry = union(enum) {
    restore: bool,
    pending,
    saved: savestate.StateId,
};

const PreviewCard = struct {
    entry_index: ?usize = null,
    pixels: ?[]u32 = null,
};

const PreviewRange = struct {
    first_index: usize,
    last_index: usize,
};

const Transition = enum { entry, pending_entry, none, closing, loading };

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

    /// Owns a NUL-terminated copy of the game's save-state directory.
    slot_dir: [:0]u8,
    /// Stores the I/O interface used for subsequent preview refreshes.
    io: std.Io,
    /// Stores Restore, Pending, then committed states newest first.
    entries: []Entry,
    /// Identifies the temporary capture while it remains uncommitted.
    pending_index: ?usize = 1,
    /// Borrows the latest retained game frame while the modal menu is open.
    pending_frame: ?core_frame.FrameView,
    /// Sets the scale for menu text, spacing, and footer hints.
    ui_layout: UiLayout = UiLayout.init(device.config.screen_width, device.config.screen_height, null, device.config.default_ui_scale),
    /// Identifies the selected display-order entry.
    selected: usize = 1,
    /// Stores the starting position of the active entry-selection lerp.
    selection_animation: ?SelectionAnimation = null,
    /// Lazily caches previews for the five cards nearest the selection.
    preview_cards: [preview_cache_count]PreviewCard = [_]PreviewCard{.{}} ** preview_cache_count,
    /// Stores a temporary outcome message.
    message: ?[]const u8 = null,
    /// Gives the message's expiry time in monotonic nanoseconds.
    message_expiry_ns: u64 = 0,
    /// Identifies the current menu transition.
    transition: Transition = .entry,
    /// Gives the transition start in monotonic nanoseconds.
    transition_started_ns: u64,

    /// Opens the modal menu, reads committed history, and prepares nearby previews.
    pub fn open(
        allocator: std.mem.Allocator,
        io: std.Io,
        slot_dir: [:0]const u8,
        pending_frame: ?core_frame.FrameView,
    ) !Menu {
        const owned_dir = try allocator.dupeZ(u8, slot_dir);
        errdefer allocator.free(owned_dir);

        var saved_states = try savestate.enumerateSavedStates(allocator, slot_dir);
        defer saved_states.deinit();
        const entry_count = try std.math.add(usize, saved_states.ids.len, 2);
        const entries = try allocator.alloc(Entry, entry_count);
        errdefer allocator.free(entries);
        entries[0] = .{ .restore = saved_states.restore_exists };
        entries[1] = .pending;
        for (saved_states.ids, 0..) |id, index| entries[index + 2] = .{ .saved = id };

        var menu: Menu = .{
            .slot_dir = owned_dir,
            .io = io,
            .entries = entries,
            .pending_index = 1,
            .pending_frame = pending_frame,
            .selected = 1,
            .transition_started_ns = monotonicNs(),
        };
        menu.refreshVisiblePreviews(allocator, io);
        menu.transition_started_ns = monotonicNs();
        if (menu.cachedPreview(1)) |pending_card| {
            if (pending_card.pixels != null) menu.transition = .pending_entry;
        }
        return menu;
    }

    /// Refreshes the selected entry and nearby preview compositions.
    pub fn refreshVisiblePreviews(self: *Menu, allocator: std.mem.Allocator, io: std.Io) void {
        _ = io;
        self.clearPreviewCards(allocator);
        const current_position = self.selectionPositionAt(monotonicNs());
        self.ensurePreviewRange(allocator, current_position, @floatFromInt(self.selected));
    }

    fn ensurePreviewRange(self: *Menu, allocator: std.mem.Allocator, from_position: f32, to_position: f32) void {
        if (self.entries.len == 0) return;
        const range = previewRangeForPositions(self.entries.len, from_position, to_position);

        for (&self.preview_cards) |*card| {
            if (card.entry_index) |index| {
                if (index < range.first_index or index > range.last_index) {
                    if (card.pixels) |pixels| allocator.free(pixels);
                    card.* = .{};
                }
            }
        }

        var index = range.first_index;
        while (index <= range.last_index) : (index += 1) {
            if (self.cachedPreview(index) != null) continue;
            var empty_card: ?*PreviewCard = null;
            for (&self.preview_cards) |*card| {
                if (card.entry_index == null) {
                    empty_card = card;
                    break;
                }
            }
            const card = empty_card orelse break;
            card.entry_index = index;
            card.pixels = self.loadPreview(allocator, index);
        }
    }

    fn cachedPreview(self: *const Menu, entry_index: usize) ?PreviewCard {
        for (self.preview_cards) |card| {
            if (card.entry_index) |cached_index| {
                if (cached_index == entry_index) return card;
            }
        }
        return null;
    }

    fn loadPreview(self: *const Menu, allocator: std.mem.Allocator, entry_index: usize) ?[]u32 {
        var record: ?savestate.FrameRecord = null;
        const frame = switch (self.entries[entry_index]) {
            .pending => self.pending_frame orelse return null,
            .restore => |exists| blk: {
                if (!exists) return null;
                var path_buf: [1024]u8 = undefined;
                const path = savestate.restoreScreenshotPath(&path_buf, self.slot_dir) orelse return null;
                record = savestate.readFrameRecord(allocator, path, max_preview_width, max_preview_height) catch return null;
                break :blk record.?.frame;
            },
            .saved => |id| blk: {
                var path_buf: [1024]u8 = undefined;
                const path = savestate.savedFramePath(&path_buf, self.slot_dir, id) orelse return null;
                record = savestate.readFrameRecord(allocator, path, max_preview_width, max_preview_height) catch return null;
                break :blk record.?.frame;
            },
        };
        defer if (record) |*owned_record| owned_record.deinit();

        const pixel_count = std.math.mul(usize, @as(usize, preview_width), preview_height) catch return null;
        const pixels = allocator.alloc(u32, pixel_count) catch return null;
        @memset(pixels, 0xff000000);
        if (!video.renderCorePreview(pixels, .{ .x = 0, .y = 0, .width = preview_width, .height = preview_height }, frame)) {
            allocator.free(pixels);
            return null;
        }
        return pixels;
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

    fn selectAt(self: *Menu, target: usize, now_ns: u64, allocator: std.mem.Allocator) void {
        const from_position = self.selectionPositionAt(now_ns);
        const target_position: f32 = @floatFromInt(target);
        self.selected = target;
        const range = previewRangeForPositions(self.entries.len, from_position, target_position);
        const required_card_count = range.last_index - range.first_index + 1;
        if (required_card_count > self.preview_cards.len) {
            // Snap when the animation's full card range exceeds the cache capacity.
            self.selection_animation = null;
            self.ensurePreviewRange(allocator, target_position, target_position);
            return;
        }
        self.selection_animation = .{ .from_position = from_position, .started_ns = now_ns };
        self.ensurePreviewRange(allocator, from_position, target_position);
    }

    /// Handles a modal input action against the paused live core.
    pub fn handle(
        self: *Menu,
        event: input.SaveStateMenuEvent,
        fns: *const savestate.CoreFns,
        allocator: std.mem.Allocator,
    ) Action {
        if (self.transition == .closing or self.transition == .loading) return .stay;
        const selected_pending = self.entries[self.selected] == .pending;
        const selected_event: input.SaveStateMenuEvent = if (selected_pending and event == .load) .save else event;
        switch (selected_event) {
            .left => {
                if (self.transition == .pending_entry) self.transition = .none;
                if (self.selected > 0) {
                    self.selectAt(self.selected - 1, monotonicNs(), allocator);
                }
            },
            .right => {
                if (self.transition == .pending_entry) self.transition = .none;
                if (self.selected + 1 < self.entries.len) {
                    self.selectAt(self.selected + 1, monotonicNs(), allocator);
                }
            },
            .save => {
                if (!selected_pending) return .stay;
                const pending_index = self.pending_index orelse return .stay;
                switch (savestate.saveNewStateFromCore(fns, allocator, self.slot_dir, self.pending_frame)) {
                    .failed => self.setMessage("Save failed"),
                    .saved => |id| {
                        self.commitPendingEntry(allocator, pending_index, id);
                        self.setMessage("Saved");
                    },
                    .saved_without_preview => |id| {
                        self.commitPendingEntry(allocator, pending_index, id);
                        self.setMessage("Saved without preview");
                    },
                }
            },
            .load => {
                const entry = self.entries[self.selected];
                if (!entryIsLoadable(entry)) return .stay;
                var path_buf: [1024]u8 = undefined;
                const path = self.statePath(&path_buf, entry) orelse {
                    self.setMessage("Load failed");
                    return .stay;
                };
                if (!savestate.loadWithRestore(fns, allocator, path, self.slot_dir, self.pending_frame)) {
                    self.setMessage("Load failed");
                    return .stay;
                }
                self.transition = .loading;
                self.transition_started_ns = monotonicNs();
                self.setMessage("Loaded");
                return .loaded;
            },
            .delete => {
                const id = switch (self.entries[self.selected]) {
                    .saved => |saved_id| saved_id,
                    .restore => return .stay,
                    .pending => return .stay,
                };
                var path_buf: [1024]u8 = undefined;
                const path = savestate.savedStatePath(&path_buf, self.slot_dir, id) orelse {
                    self.setMessage("Delete failed");
                    return .stay;
                };
                savestate.deleteSavedState(self.slot_dir, id);
                const state_remains = savedStateFileRemains(path);
                if (state_remains) {
                    self.setMessage("Delete failed");
                    return .stay;
                }
                self.refreshCommittedEntries(allocator) catch {
                    self.setMessage("Delete failed");
                    return .stay;
                };
                self.setMessage("Deleted");
            },
            .close => {
                self.transition = .closing;
                self.transition_started_ns = monotonicNs();
                return .close;
            },
        }
        return .stay;
    }

    fn commitPendingEntry(self: *Menu, allocator: std.mem.Allocator, pending_index: usize, id: savestate.StateId) void {
        self.entries[pending_index] = .{ .saved = id };
        self.pending_index = null;
        self.clearPreviewCards(allocator);
        self.selected = pending_index;
        self.selection_animation = null;
        self.ensurePreviewRange(allocator, @floatFromInt(pending_index), @floatFromInt(pending_index));
    }

    fn refreshCommittedEntries(self: *Menu, allocator: std.mem.Allocator) !void {
        var saved_states = try savestate.enumerateSavedStates(allocator, self.slot_dir);
        defer saved_states.deinit();

        const pending_exists = self.pending_index != null;
        const extra_count: usize = if (pending_exists) 2 else 1;
        const entry_count = try std.math.add(usize, saved_states.ids.len, extra_count);
        const entries = try allocator.alloc(Entry, entry_count);
        errdefer allocator.free(entries);
        entries[0] = .{ .restore = saved_states.restore_exists };
        var next_entry: usize = 1;
        if (pending_exists) {
            entries[next_entry] = .pending;
            next_entry += 1;
        }
        for (saved_states.ids) |id| {
            entries[next_entry] = .{ .saved = id };
            next_entry += 1;
        }

        self.clearPreviewCards(allocator);
        allocator.free(self.entries);
        self.entries = entries;
        self.selected = @min(self.selected, entries.len - 1);
        self.selection_animation = null;
        self.refreshVisiblePreviews(allocator, self.io);
    }

    /// Reports when a close or successful-load transition is complete.
    pub fn transitionComplete(self: *const Menu, now_ns: i64) bool {
        if (self.transition != .closing and self.transition != .loading) return false;
        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        return now -| self.transition_started_ns >= transition_duration_ns;
    }

    /// Releases the owned path, dynamic entry list, and cached preview pixels.
    pub fn deinit(self: *Menu, allocator: std.mem.Allocator) void {
        self.clearPreviewCards(allocator);
        allocator.free(self.entries);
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
        const scale = @as(f32, @floatFromInt(self.ui_layout.scale)) / 2.0;
        const body_atlas = atlas.getAtlas(.regular, @floatFromInt(self.ui_layout.px(14)));
        const title_atlas = switch (self.ui_layout.scale) {
            1 => &atlas.bold_15,
            2 => &atlas.bold_28,
            else => &atlas.bold_45,
        };
        const required = std.math.mul(usize, @as(usize, width), @as(usize, height)) catch return;
        if (pixels.len < required) return;
        const previous_pixel_target = atlas.pixelTarget();
        atlas.setPixelTarget(.software);
        defer atlas.setPixelTarget(previous_pixel_target);
        @memset(pixels[0..required], theme.background);

        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        const transition_t = @min(1.0, @as(f32, @floatFromInt(now -| self.transition_started_ns)) / @as(f32, @floatFromInt(transition_duration_ns)));
        const entry_t = if (self.transition == .entry) easeOutCubic(transition_t) else 1.0;
        const close_t = if (self.transition == .closing) transition_t else 0.0;
        const last_entry: i64 = @intCast(self.entries.len - 1);
        const selection_position = @max(0.0, @min(@as(f32, @floatFromInt(last_entry)), self.selectionPositionAt(now)));

        const selected_width = width * 55 / 100;
        const selected_height = height * 55 / 100;
        const selected_y = (height - selected_height) / 2;
        const slide_y = @as(i32, @intFromFloat((1.0 - entry_t + close_t) * 44.0 * scale));

        const first_visible: usize = @intCast(@max(0, @as(i64, @intFromFloat(@floor(selection_position))) - 1));
        const last_visible: usize = @intCast(@min(last_entry, @as(i64, @intFromFloat(@ceil(selection_position))) + 1));
        var draw_order: [preview_cache_count]usize = undefined;
        var draw_count: usize = 0;
        var visible_index = first_visible;
        while (visible_index <= last_visible and draw_count < draw_order.len) : (visible_index += 1) {
            draw_order[draw_count] = visible_index;
            draw_count += 1;
        }
        for (0..draw_count) |first| {
            for (first + 1..draw_count) |second| {
                const first_distance = @abs(@as(f32, @floatFromInt(draw_order[first])) - selection_position);
                const second_distance = @abs(@as(f32, @floatFromInt(draw_order[second])) - selection_position);
                if (first_distance < second_distance) {
                    const swap = draw_order[first];
                    draw_order[first] = draw_order[second];
                    draw_order[second] = swap;
                }
            }
        }
        for (draw_order[0..draw_count], 0..) |index, order| {
            if (index == self.selected) {
                draw_order[order] = draw_order[draw_count - 1];
                draw_order[draw_count - 1] = index;
                break;
            }
        }

        for (draw_order[0..draw_count]) |entry_index| {
            const card_position = @as(f32, @floatFromInt(entry_index)) - selection_position;
            const geometry = selectionCardGeometry(width, height, card_position);
            const card_width: u32 = @intFromFloat(@max(1.0, @round(geometry.width)));
            const card_height: u32 = @intFromFloat(@max(1.0, @round(geometry.height)));
            const card_x: i32 = @intFromFloat(@floor(geometry.x));
            const card_y: i32 = @intFromFloat(@floor(geometry.y + @as(f32, @floatFromInt(slide_y))));
            if (card_y >= @as(i32, @intCast(height))) continue;

            const card = self.cachedPreview(entry_index) orelse continue;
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
                const unavailable: []const u8 = switch (self.entries[entry_index]) {
                    .restore => |exists| if (exists) "NO PREVIEW" else "EMPTY",
                    .pending => if (self.pending_frame == null) "NO FRAME" else "NO PREVIEW",
                    .saved => "NO PREVIEW",
                };
                const card_right = geometry.x + geometry.width;
                if (geometry.x >= 0.0 and card_right <= @as(f32, @floatFromInt(width))) {
                    drawCenteredTextWithAtlas(body_atlas, pixels, width, unavailable, theme.foreground, @intCast(card_x), @intCast(card_y + @as(i32, @intCast(card_height / 2)) - @as(i32, @intFromFloat(10.0 * scale))), card_width);
                }
            }
        }

        if (self.transition == .loading) {
            const loading_t = easeInCubic(transition_t);
            const expanded_w = @max(selected_width, @as(u32, @intFromFloat(@as(f32, @floatFromInt(width)) * loading_t)));
            const expanded_h = @max(selected_height, @as(u32, @intFromFloat(@as(f32, @floatFromInt(height)) * loading_t)));
            const expanded_x = (width -| expanded_w) / 2;
            const expanded_y = (height -| expanded_h) / 2;
            if (self.cachedPreview(self.selected)) |selected_card| {
                if (selected_card.pixels) |preview| {
                    blitScaled(pixels, width, height, preview, preview_width, preview_height, @intCast(expanded_x), @intCast(expanded_y), expanded_w, expanded_h);
                }
            }
        } else if (self.transition == .pending_entry and transition_t < 1.0) {
            const reverse_zoom_t = easeInCubic(1.0 - transition_t);
            const expanded_w = @max(selected_width, @as(u32, @intFromFloat(@as(f32, @floatFromInt(width)) * reverse_zoom_t)));
            const expanded_h = @max(selected_height, @as(u32, @intFromFloat(@as(f32, @floatFromInt(height)) * reverse_zoom_t)));
            const expanded_x = (width -| expanded_w) / 2;
            const expanded_y = (height -| expanded_h) / 2;
            if (self.cachedPreview(1)) |pending_card| {
                if (pending_card.pixels) |preview| {
                    blitScaled(pixels, width, height, preview, preview_width, preview_height, @intCast(expanded_x), @intCast(expanded_y), expanded_w, expanded_h);
                }
            }
        }

        const selected_entry = self.entries[self.selected];
        var selected_title_buf: [32]u8 = undefined;
        const selected_title = entryTitle(selected_entry, &selected_title_buf);
        const selected_has_preview = if (self.cachedPreview(self.selected)) |card| card.pixels != null else false;
        const selected_status = entryStatus(selected_entry, selected_has_preview);
        const title_y = selected_y -| @as(u32, @intFromFloat(62.0 * scale)) + @as(u32, @intCast(@max(slide_y, 0)));
        drawCenteredTextWithAtlas(title_atlas, pixels, width, selected_title, theme.foreground, 0, title_y, width);
        drawCenteredTextWithAtlas(body_atlas, pixels, width, selected_status, if (entryIsLoadable(selected_entry) or entryIsPending(selected_entry)) theme.accent else theme.foreground, 0, title_y + @as(u32, @intFromFloat(30.0 * scale)), width);

        if (self.message) |message| {
            if (now <= self.message_expiry_ns) {
                const message_margin = @as(u32, @intFromFloat(110.0 * scale));
                drawCenteredTextWithAtlas(body_atlas, pixels, width, message, theme.accent, message_margin, height -| self.ui_layout.px(UiLayout.footer_height) -| @as(u32, @intFromFloat(34.0 * scale)), width -| message_margin * 2);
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
        const footer_screen: footer.ScreenKind = switch (self.entries[self.selected]) {
            .pending => .save_states,
            .restore => .save_states_restore,
            .saved => .save_states_committed,
        };
        switch (button_layout) {
            .nintendo => footer.drawFooterScaled(&footer_ctx, pixels, width, footer_screen, footer_theme, false, .nintendo, 0.0, self.ui_layout) catch {},
            .playstation => footer.drawFooterScaled(&footer_ctx, pixels, width, footer_screen, footer_theme, false, .playstation, 0.0, self.ui_layout) catch {},
        }
    }

    fn clearPreviewCards(self: *Menu, allocator: std.mem.Allocator) void {
        for (&self.preview_cards) |*card| {
            if (card.pixels) |pixels| allocator.free(pixels);
            card.* = .{};
        }
    }

    fn statePath(self: *const Menu, buf: []u8, entry: Entry) ?[:0]const u8 {
        return switch (entry) {
            .restore => savestate.restoreStatePath(buf, self.slot_dir),
            .pending => null,
            .saved => |id| savestate.savedStatePath(buf, self.slot_dir, id),
        };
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

fn entryIsPending(entry: Entry) bool {
    return switch (entry) {
        .pending => true,
        else => false,
    };
}

fn entryIsLoadable(entry: Entry) bool {
    return switch (entry) {
        .restore => |exists| exists,
        .pending => false,
        .saved => true,
    };
}

fn entryTitle(entry: Entry, buf: []u8) []const u8 {
    return switch (entry) {
        .restore => "RESTORE",
        .pending => "PENDING",
        .saved => |id| std.fmt.bufPrint(buf, "STATE {d}", .{id}) catch "STATE",
    };
}

fn previewRangeForPositions(entry_count: usize, from_position: f32, to_position: f32) PreviewRange {
    if (entry_count == 0) return .{ .first_index = 0, .last_index = 0 };
    const lower_position = @min(from_position, to_position);
    const upper_position = @max(from_position, to_position);
    const last_entry: i64 = @intCast(entry_count - 1);
    return .{
        .first_index = @intCast(@max(0, @as(i64, @intFromFloat(@floor(lower_position))) - 1)),
        .last_index = @intCast(@min(last_entry, @as(i64, @intFromFloat(@ceil(upper_position))) + 1)),
    };
}

fn entryStatus(entry: Entry, has_preview: bool) []const u8 {
    return switch (entry) {
        .restore => |exists| if (exists) "LOAD ONLY" else "EMPTY",
        .pending => "PENDING SAVE",
        .saved => if (has_preview) "SAVED" else "NO PREVIEW",
    };
}

fn savedStateFileRemains(path: [:0]const u8) bool {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw >= 0) {
        _ = linux.close(@intCast(fd_raw));
        return true;
    }
    return -fd_raw != @as(isize, @intFromEnum(linux.E.NOENT));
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
    const slot_dir = try std.testing.allocator.dupeZ(u8, "test-slots");
    errdefer std.testing.allocator.free(slot_dir);
    const entries = try std.testing.allocator.alloc(Entry, 5);
    errdefer std.testing.allocator.free(entries);
    entries[0] = .{ .restore = false };
    entries[1] = .pending;
    entries[2] = .{ .saved = 10 };
    entries[3] = .{ .saved = 9 };
    entries[4] = .{ .saved = 8 };
    var menu: Menu = .{
        .slot_dir = slot_dir,
        .io = std.testing.io,
        .entries = entries,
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
    menu.selectAt(1, started_ns, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), menu.selected);
    try std.testing.expect(menu.preview_cards[0].pixels != null);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), menu.selectionPositionAt(started_ns), 0.0001);

    const retarget_ns = started_ns + selection_animation_duration_ns / 2;
    const in_flight_position = menu.selectionPositionAt(retarget_ns);
    // The first range evicts entry 3; keep the host test's next preview cached.
    menu.preview_cards[3].entry_index = 3;
    menu.selectAt(2, retarget_ns, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), menu.selected);
    try std.testing.expect(menu.preview_cards[0].pixels != null);
    try std.testing.expectApproxEqAbs(in_flight_position, menu.selectionPositionAt(retarget_ns), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), menu.selectionPositionAt(retarget_ns + selection_animation_duration_ns), 0.0001);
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
    try std.testing.expect(switch (menu.entries[0]) {
        .restore => |exists| !exists,
        else => false,
    });
}

test "Save States text keeps software orientation after launcher hardware rendering" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    menu.transition = .none;

    const theme = Menu.Theme{ .background = 0xff102030, .foreground = 0xffffffff, .accent = 0xff00ff00 };
    const pixel_count = @as(usize, device.config.screen_width) * device.config.screen_height;
    const expected = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(expected);
    const actual = try std.testing.allocator.alloc(u32, pixel_count);
    defer std.testing.allocator.free(actual);

    const previous_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(previous_target);
    atlas.setPixelTarget(.software);
    menu.renderWithLayout(std.testing.allocator, expected, @intCast(menu.transition_started_ns), theme, .nintendo);
    atlas.setPixelTarget(.hardware);
    menu.renderWithLayout(std.testing.allocator, actual, @intCast(menu.transition_started_ns), theme, .nintendo);

    try std.testing.expectEqualSlices(u32, expected, actual);
    try std.testing.expectEqual(atlas.PixelTarget.hardware, atlas.pixelTarget());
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

test "Save States menu close action completes its runner animation" {
    var menu = try testMenu();
    defer menu.deinit(std.testing.allocator);
    var fns: savestate.CoreFns = undefined;

    try std.testing.expectEqual(Action.close, menu.handle(.close, &fns, std.testing.allocator));
    const closes_at = menu.transition_started_ns + transition_duration_ns;
    try std.testing.expect(!menu.transitionComplete(@intCast(closes_at - 1)));
    try std.testing.expect(menu.transitionComplete(@intCast(closes_at)));
}
