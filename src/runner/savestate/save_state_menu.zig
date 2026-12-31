//! Owns Save States history selection, preview cards, actions, and transitions.

const std = @import("std");
const easing = @import("easing");

const linux = std.os.linux;
const z2d = @import("z2d");
const device = @import("device");
const core_frame = @import("core_frame");
const input = @import("runner_input");
const savestate = @import("savestate.zig");
const rewind_clock = @import("rewind_clock.zig");
const rewind_store = @import("rewind_store.zig");
const cheats = @import("../cheats/root.zig");
const video = @import("../video/root.zig");
const atlas = @import("atlas");
const footer = @import("footer");
const widgets = @import("widgets");
const ui = @import("ui");
const theme_mod = @import("theme");
const UiLayout = @import("ui_layout");
const osd = @import("osd");

const preview_cache_count = 5;
const max_preview_width: u32 = @as(u32, device.config.screen_width) * 4;
const max_preview_height: u32 = @as(u32, device.config.screen_height) * 4;
const preview_width: u32 = @as(u32, device.config.screen_width) / 2;
const preview_height: u32 = @as(u32, device.config.screen_height) / 2;
/// Widest destination span a scaled blit can write.
const max_blit_width: usize = @max(device.config.screen_width, device.config.screen_height);
const transition_duration_ns: u64 = 200_000_000;
const selection_animation_duration_ns: u64 = 120_000_000;
const message_duration_ns: u64 = 1_500_000_000;

/// Result of one user action in the modal menu.
pub const Action = enum { stay, close, loaded };

/// Identifies Restore, one rewind state, the temporary capture, or one committed history item.
const Entry = union(enum) {
    restore,
    rewind: rewind_clock.RewindId,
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
    /// Stores Restore if present, rewinds oldest first, Pending if uncommitted, then committed states newest first.
    entries: []Entry,
    /// Lists the rewind states found when the menu opened; later writes do not change it.
    rewinds: rewind_store.Listing = .{},
    /// Gives the game's play time, from which rewind ages are counted.
    play_ms: u64 = 0,
    /// Records whether a Restore state existed when the menu opened.
    has_restore: bool = false,
    /// Identifies the temporary capture while it remains uncommitted.
    pending_index: ?usize = null,
    /// Borrows the latest retained game frame while the modal menu is open.
    pending_frame: ?core_frame.FrameView,
    /// Owns the paused game's preview independently of the history cache during closing.
    closing_preview: ?[]u32 = null,
    /// Sets the scale for menu text, spacing, and footer hints.
    ui_layout: UiLayout = UiLayout.init(device.config.screen_width, device.config.screen_height, null, device.config.default_ui_scale),
    /// Identifies the selected display-order entry.
    selected: usize = 0,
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
    /// Flags each entry whose cheat sidecar lists at least one cheat; parallel to `entries`.
    has_cheats: []bool = &.{},
    /// Borrows the game's cheat session so states keep and restore their cheat sets.
    cheats: ?*cheats.Session = null,
    /// Records the clock of the last presented frame; null until the first `markRendered`.
    rendered_now_ns: ?u64 = null,
    /// Records the preview cache state the last presented frame drew from.
    rendered_cache_sig: u64 = 0,
    /// Records the pending frame the last presented frame drew from.
    rendered_pending_sig: u64 = 0,
    /// Records whether the last presented frame showed the outcome message.
    rendered_message_visible: bool = false,
    /// Flags an input event handled since the last presented frame.
    event_dirty: bool = false,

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
        const rewinds = rewind_store.newest(slot_dir);
        const entries = try buildEntries(allocator, saved_states.restore_exists, rewinds.slice(), true, saved_states.ids);
        errdefer allocator.free(entries);
        const pending = pendingIndex(saved_states.restore_exists, rewinds.len);
        const flags = try cheatFlags(allocator, slot_dir, entries);
        errdefer allocator.free(flags);

        var menu: Menu = .{
            .slot_dir = owned_dir,
            .io = io,
            .entries = entries,
            .rewinds = rewinds,
            .has_cheats = flags,
            .has_restore = saved_states.restore_exists,
            .pending_index = pending,
            .pending_frame = pending_frame,
            .selected = pending,
            .transition_started_ns = monotonicNs(),
        };
        menu.refreshVisiblePreviews(allocator, io);
        menu.transition_started_ns = monotonicNs();
        if (menu.cachedPreview(pending)) |pending_card| {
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
            .restore => blk: {
                var path_buf: [1024]u8 = undefined;
                const path = savestate.restoreScreenshotPath(&path_buf, self.slot_dir) orelse return null;
                record = savestate.readFrameRecord(allocator, path, max_preview_width, max_preview_height) catch return null;
                break :blk record.?.frame;
            },
            .rewind => |id| blk: {
                var path_buf: [1024]u8 = undefined;
                const path = rewind_store.framePath(&path_buf, self.slot_dir, id) orelse return null;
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

        return composePreview(allocator, frame);
    }

    fn composePreview(allocator: std.mem.Allocator, frame: core_frame.FrameView) ?[]u32 {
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
        if (!osd.get().animations_enabled) return @floatFromInt(self.selected);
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
        if (!osd.get().animations_enabled or required_card_count > self.preview_cards.len) {
            // Snap when the animation's full card range exceeds the cache capacity.
            self.selection_animation = null;
            self.ensurePreviewRange(allocator, target_position, target_position);
            return;
        }
        // Preview loads decode on this thread; start the slide after them so a slow load does not eat the animation.
        const load_started_ns = monotonicNs();
        self.ensurePreviewRange(allocator, from_position, target_position);
        self.selection_animation = .{ .from_position = from_position, .started_ns = now_ns +| (monotonicNs() -| load_started_ns) };
    }

    /// Handles a modal input action against the paused live core.
    pub fn handle(
        self: *Menu,
        event: input.SaveStateMenuEvent,
        fns: *const savestate.CoreFns,
        allocator: std.mem.Allocator,
    ) Action {
        self.event_dirty = true;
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
                if (self.pending_index == null) return .stay;
                const sidecar = self.cheatSidecar(allocator);
                defer if (sidecar) |bytes| allocator.free(bytes);
                return self.finishSave(allocator, savestate.saveNewStateFromCore(fns, allocator, self.slot_dir, self.pending_frame, sidecar));
            },
            .load => {
                const entry = self.entries[self.selected];
                if (!entryIsLoadable(entry)) return .stay;
                var path_buf: [1024]u8 = undefined;
                const path = self.statePath(&path_buf, entry) orelse {
                    self.setMessage("Load failed");
                    return .stay;
                };
                const sidecar = self.cheatSidecar(allocator);
                defer if (sidecar) |bytes| allocator.free(bytes);
                // Read the target's set first: loading Restore rewrites restore.cheats with the live set.
                const target_set = self.targetCheatSet(allocator, path);
                defer if (target_set) |bytes| allocator.free(bytes);
                if (!savestate.loadWithRestore(fns, allocator, path, self.slot_dir, self.pending_frame, sidecar)) {
                    self.setMessage("Load failed");
                    return .stay;
                }
                if (self.cheats) |session| session.adoptBytes(target_set);
                self.transition = .loading;
                self.transition_started_ns = monotonicNs();
                return .loaded;
            },
            .delete => {
                const id = switch (self.entries[self.selected]) {
                    .saved => |saved_id| saved_id,
                    .restore, .rewind, .pending => return .stay,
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
                if (self.entries.len == 0) {
                    self.transition = .closing;
                    self.transition_started_ns = monotonicNs();
                    return .close;
                }
            },
            .close => return self.beginClose(allocator),
        }
        return .stay;
    }

    /// Returns to the game after a successful save; a failed save keeps the menu open.
    fn finishSave(self: *Menu, allocator: std.mem.Allocator, result: savestate.SavedStateResult) Action {
        switch (result) {
            .failed => {
                self.setMessage("Save failed");
                return .stay;
            },
            .saved, .saved_without_preview => {},
        }
        return self.beginClose(allocator);
    }

    fn beginClose(self: *Menu, allocator: std.mem.Allocator) Action {
        if (self.pending_frame) |frame| self.closing_preview = composePreview(allocator, frame);
        self.transition = .closing;
        self.transition_started_ns = monotonicNs();
        return .close;
    }

    fn refreshCommittedEntries(self: *Menu, allocator: std.mem.Allocator) !void {
        var saved_states = try savestate.enumerateSavedStates(allocator, self.slot_dir);
        defer saved_states.deinit();

        const entries = try buildEntries(allocator, self.has_restore, self.rewinds.slice(), self.pending_index != null, saved_states.ids);
        errdefer allocator.free(entries);
        const flags = try cheatFlags(allocator, self.slot_dir, entries);
        errdefer allocator.free(flags);

        self.clearPreviewCards(allocator);
        allocator.free(self.entries);
        allocator.free(self.has_cheats);
        self.entries = entries;
        self.has_cheats = flags;
        self.selected = @min(self.selected, entries.len -| 1);
        self.selection_animation = null;
        self.refreshVisiblePreviews(allocator, self.io);
    }

    /// Reports whether drawing now would differ from the last presented frame.
    pub fn needsFrame(self: *const Menu, now_ns: i64) bool {
        const rendered = self.rendered_now_ns orelse return true;
        if (self.event_dirty) return true;
        if (self.cacheSignature() != self.rendered_cache_sig) return true;
        if (self.pendingSignature() != self.rendered_pending_sig) return true;
        if (self.messageVisibleAt(now_ns) != self.rendered_message_visible) return true;
        if (!osd.get().animations_enabled) return false;
        // The last drawn frame was mid-animation, so the settled frame is still owed.
        if (self.transition != .none) {
            if (rendered -| self.transition_started_ns < transition_duration_ns) return true;
        }
        if (self.selection_animation) |animation| {
            if (rendered < animation.started_ns +| selection_animation_duration_ns) return true;
        }
        return false;
    }

    /// Decides whether this frame draws; `forced` covers overdraw sources outside the menu.
    pub fn shouldRender(self: *const Menu, now_ns: i64, forced: bool) bool {
        return forced or self.needsFrame(now_ns);
    }

    /// Marks the frame drawn only when it reached the screen, so a failed present retries.
    pub fn finishFrame(self: *Menu, now_ns: i64, presented: bool) void {
        if (presented) self.markRendered(now_ns) else self.event_dirty = true;
    }

    /// Records that the current state was drawn and presented at `now_ns`.
    pub fn markRendered(self: *Menu, now_ns: i64) void {
        self.rendered_now_ns = if (now_ns < 0) 0 else @intCast(now_ns);
        self.rendered_cache_sig = self.cacheSignature();
        self.rendered_pending_sig = self.pendingSignature();
        self.rendered_message_visible = self.messageVisibleAt(now_ns);
        self.event_dirty = false;
    }

    fn messageVisibleAt(self: *const Menu, now_ns: i64) bool {
        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        return self.message != null and now <= self.message_expiry_ns;
    }

    fn cacheSignature(self: *const Menu) u64 {
        var hasher = std.hash.Wyhash.init(0);
        for (self.preview_cards) |card| {
            const index: usize = if (card.entry_index) |i| i + 1 else 0;
            const pixels_addr: usize = if (card.pixels) |p| @intFromPtr(p.ptr) else 0;
            hasher.update(std.mem.asBytes(&index));
            hasher.update(std.mem.asBytes(&pixels_addr));
        }
        return hasher.final();
    }

    fn pendingSignature(self: *const Menu) u64 {
        const frame = self.pending_frame orelse return 0;
        var hasher = std.hash.Wyhash.init(1);
        const addr: usize = @intFromPtr(frame.pixels.ptr);
        hasher.update(std.mem.asBytes(&addr));
        hasher.update(std.mem.asBytes(&frame.pixels.len));
        hasher.update(std.mem.asBytes(&frame.width));
        hasher.update(std.mem.asBytes(&frame.height));
        hasher.update(std.mem.asBytes(&frame.format));
        return hasher.final();
    }

    /// Reports when a close or successful-load transition is complete.
    pub fn transitionComplete(self: *const Menu, now_ns: i64) bool {
        if (self.transition != .closing and self.transition != .loading) return false;
        if (!osd.get().animations_enabled) return true;
        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        return now -| self.transition_started_ns >= transition_duration_ns;
    }

    /// Releases the owned path, dynamic entry list, and cached preview pixels.
    pub fn deinit(self: *Menu, allocator: std.mem.Allocator) void {
        self.clearPreviewCards(allocator);
        if (self.closing_preview) |preview| allocator.free(preview);
        allocator.free(self.entries);
        allocator.free(self.has_cheats);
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
        // The canvas is an upright logical frame; the runner's display turns it for the panel.
        atlas.setPixelTarget(.hardware);
        defer atlas.setPixelTarget(previous_pixel_target);
        @memset(pixels[0..required], theme.background);
        // Deleting the last state leaves no card to draw while the menu closes.
        if (self.entries.len == 0) return;

        const now: u64 = if (now_ns < 0) 0 else @intCast(now_ns);
        const transition_t = if (!osd.get().animations_enabled) @as(f32, 1) else @min(1.0, @as(f32, @floatFromInt(now -| self.transition_started_ns)) / @as(f32, @floatFromInt(transition_duration_ns)));
        const entry_t = if (self.transition == .entry) easing.easeOutCubic(std.math.clamp(transition_t, 0.0, 1.0)) else 1.0;
        const last_entry: i64 = @intCast(self.entries.len - 1);
        const selection_position = @max(0.0, @min(@as(f32, @floatFromInt(last_entry)), self.selectionPositionAt(now)));

        const layout = menuLayout(width, height, self.ui_layout);
        const selected_rect = selectedCardRect(layout, width);
        const slide_y = @as(i32, @intFromFloat((1.0 - entry_t) * 44.0 * scale));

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

        var pill_surface = z2d.Surface{ .image_surface_argb = .{
            .buf = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(pixels[0..required])),
            .width = @intCast(width),
            .height = @intCast(height),
        } };
        var pill_ctx = z2d.Context.init(self.io, allocator, &pill_surface);
        defer pill_ctx.deinit();
        const pill_atlas = switch (self.ui_layout.scale) {
            1 => &atlas.bold_15,
            2 => &atlas.bold_18,
            else => &atlas.bold_30,
        };

        for (draw_order[0..draw_count]) |entry_index| {
            const card_position = @as(f32, @floatFromInt(entry_index)) - selection_position;
            const geometry = selectionCardGeometry(layout, width, card_position);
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
                self.drawBadges(&pill_ctx, pill_atlas, pixels, width, entry_index, card_x + @as(i32, @intCast(shown.x)), card_y + @as(i32, @intCast(shown.y)), shown.width, theme);
            } else {
                const unavailable: []const u8 = switch (self.entries[entry_index]) {
                    .restore, .rewind, .saved => "NO PREVIEW",
                    .pending => if (self.pending_frame == null) "NO FRAME" else "NO PREVIEW",
                };
                const card_right = geometry.x + geometry.width;
                if (geometry.x >= 0.0 and card_right <= @as(f32, @floatFromInt(width))) {
                    drawCenteredTextWithAtlas(body_atlas, pixels, width, unavailable, theme.foreground, @intCast(card_x), @intCast(card_y + @as(i32, @intCast(card_height / 2)) - @as(i32, @intFromFloat(10.0 * scale))), card_width);
                }
                self.drawBadges(&pill_ctx, pill_atlas, pixels, width, entry_index, card_x, card_y, card_width, theme);
            }
        }

        if (self.transition == .loading) {
            const loading_t = easing.easeInCubic(std.math.clamp(transition_t, 0.0, 1.0));
            const zoom = zoomRect(selected_rect, width, height, loading_t);
            if (self.cachedPreview(self.selected)) |selected_card| {
                if (selected_card.pixels) |preview| {
                    blitScaled(pixels, width, height, preview, preview_width, preview_height, @intCast(zoom.x), @intCast(zoom.y), zoom.width, zoom.height);
                }
            }
        } else if (self.transition == .pending_entry and transition_t < 1.0) {
            const reverse_zoom_t = easing.easeInCubic(std.math.clamp(1.0 - transition_t, 0.0, 1.0));
            const zoom = zoomRect(selected_rect, width, height, reverse_zoom_t);
            if (self.cachedPreview(self.pending_index orelse self.selected)) |pending_card| {
                if (pending_card.pixels) |preview| {
                    blitScaled(pixels, width, height, preview, preview_width, preview_height, @intCast(zoom.x), @intCast(zoom.y), zoom.width, zoom.height);
                }
            }
        }

        const selected_entry = self.entries[self.selected];
        var selected_title_buf: [32]u8 = undefined;
        const selected_title = entryTitle(selected_entry, self.play_ms, &selected_title_buf);
        const slide_down: u32 = @intCast(@max(slide_y, 0));
        drawCenteredTextWithAtlas(title_atlas, pixels, width, selected_title, theme.foreground, 0, layout.title_y + slide_down, width);
        if (self.message) |message| {
            if (now <= self.message_expiry_ns) {
                const message_margin = @as(u32, @intFromFloat(110.0 * scale));
                drawCenteredTextWithAtlas(body_atlas, pixels, width, message, theme.accent, message_margin, layout.message_y + slide_down, width -| message_margin * 2);
            }
        }

        var surface = z2d.Surface{ .image_surface_argb = .{
            .buf = std.mem.bytesAsSlice(z2d.pixel.ARGB, std.mem.sliceAsBytes(pixels[0..required])),
            .width = @intCast(width),
            .height = @intCast(height),
        } };
        var footer_ctx = z2d.Context.init(self.io, allocator, &surface);
        defer footer_ctx.deinit();
        const footer_theme: theme_mod.Theme = .{
            .background = theme.background,
            .foreground = theme.foreground,
            .accent = theme.accent,
        };
        const footer_screen: footer.ScreenKind = switch (self.entries[self.selected]) {
            .pending => .save_states,
            .restore, .rewind => .save_states_restore,
            .saved => .save_states_committed,
        };
        switch (button_layout) {
            .nintendo => footer.drawFooterScaled(&footer_ctx, pixels, width, footer_screen, footer_theme, false, .nintendo, 0.0, self.ui_layout) catch {}, // best-effort: a failed footer draw must not drop the menu frame
            .playstation => footer.drawFooterScaled(&footer_ctx, pixels, width, footer_screen, footer_theme, false, .playstation, 0.0, self.ui_layout) catch {}, // best-effort: a failed footer draw must not drop the menu frame
        }
        drawScrollDots(&footer_ctx, layout, width, selection_position, self.entries.len, slide_y, theme) catch {}; // best-effort: failed dots must not drop the menu frame
        if (self.transition == .closing) {
            if (self.closing_preview) |preview| {
                const grow_t = easing.easeInCubic(std.math.clamp(transition_t, 0.0, 1.0));
                const zoom = zoomRect(selected_rect, width, height, grow_t);
                blitScaled(pixels, width, height, preview, preview_width, preview_height, @intCast(zoom.x), @intCast(zoom.y), zoom.width, zoom.height);
            }
        }
    }

    fn clearPreviewCards(self: *Menu, allocator: std.mem.Allocator) void {
        for (&self.preview_cards) |*card| {
            if (card.pixels) |pixels| allocator.free(pixels);
            card.* = .{};
        }
    }

    fn entryHasCheats(self: *const Menu, index: usize) bool {
        return index < self.has_cheats.len and self.has_cheats[index];
    }

    fn statePath(self: *const Menu, buf: []u8, entry: Entry) ?[:0]const u8 {
        return entryStatePath(buf, self.slot_dir, entry);
    }

    /// Draws REWIND at a card's top left and CHEATS at its top right.
    fn drawBadges(self: *const Menu, ctx: *z2d.Context, font: *const atlas.Atlas, pixels: []u32, width: u32, index: usize, card_x: i32, card_y: i32, card_width: u32, theme: Menu.Theme) void {
        const is_rewind = self.entries[index] == .rewind;
        if (is_rewind) drawPill(ctx, font, pixels, width, "REWIND", .left, card_x, card_y, self.ui_layout, theme);
        if (!self.entryHasCheats(index)) return;
        const rewind_width = if (is_rewind) pillWidth(font, "REWIND", self.ui_layout) else 0.0;
        const top = cheatsPillTop(card_y, card_width, rewind_width, pillWidth(font, "CHEATS", self.ui_layout), self.ui_layout);
        drawPill(ctx, font, pixels, width, "CHEATS", .right, card_x + @as(i32, @intCast(card_width)), top, self.ui_layout, theme);
    }

    /// Encodes the live cheat set for a sidecar; null when cheats are unavailable.
    fn cheatSidecar(self: *const Menu, allocator: std.mem.Allocator) ?[]u8 {
        const session = self.cheats orelse return null;
        return session.sidecarBytes(allocator);
    }

    /// Reads the cheat sidecar beside `state_path`; null when absent or cheats are unavailable.
    fn targetCheatSet(self: *const Menu, allocator: std.mem.Allocator, state_path: [:0]const u8) ?[]u8 {
        const session = self.cheats orelse return null;
        if (!session.available()) return null;
        var buf: [1056]u8 = undefined;
        const sidecar_path = cheats.cheat_set.sidecarPath(&buf, state_path) orelse return null;
        return cheats.cheat_set.readFile(allocator, sidecar_path);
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

fn interpolatedSelectionPosition(from: f32, target: f32, started_ns: u64, now_ns: u64) f32 {
    const elapsed_ns = now_ns -| started_ns;
    const progress = @min(1.0, @as(f32, @floatFromInt(elapsed_ns)) / @as(f32, @floatFromInt(selection_animation_duration_ns)));
    return from + (target - from) * easing.easeOutCubic(std.math.clamp(progress, 0.0, 1.0));
}

/// Vertical anchors and card sizes for one screen size and UI scale.
const MenuLayout = struct {
    title_y: u32,
    band_top: f32,
    band_bottom: f32,
    dots_cy: f64,
    footer_top: f64,
    dot_spacing: f64,
    dot_radius: f64,
    message_y: u32,
    selected_width: f32,
    selected_height: f32,
    adjacent_width: f32,
    adjacent_height: f32,
};

/// Lays the menu out top-down: title and toast line at the top, dots above the footer, cards in the band between.
fn menuLayout(width: u32, height: u32, ui_layout: UiLayout) MenuLayout {
    const width_f: f32 = @floatFromInt(width);
    const height_f: f32 = @floatFromInt(height);
    const body_line = ui_layout.px(14) * 13 / 10;
    const title_y = ui_layout.origin_y + ui_layout.px(16);
    // One line under the title is kept for toasts.
    const message_y = title_y + ui_layout.px(15);
    const band_top: f32 = @floatFromInt(message_y + body_line + ui_layout.px(10));
    const footer_top = ui_layout.origin_y + ui_layout.px(ui_layout.viewport_height - UiLayout.footer_height);
    const dot_radius: f64 = @floatFromInt(ui_layout.px(3));
    const dots_cy: f64 = @floatFromInt(footer_top - ui_layout.px(6));
    const band_bottom: f32 = @floatCast(dots_cy - dot_radius - @as(f64, @floatFromInt(ui_layout.px(10))));
    var selected_height = @max(1.0, @min(height_f * 0.62, band_bottom - band_top));
    var selected_width = selected_height * width_f / height_f;
    if (selected_width > width_f * 0.62) {
        selected_width = width_f * 0.62;
        selected_height = selected_width * height_f / width_f;
    }
    return .{
        .title_y = title_y,
        .band_top = band_top,
        .band_bottom = band_bottom,
        .dots_cy = dots_cy,
        .footer_top = @floatFromInt(footer_top),
        .dot_spacing = @floatFromInt(ui_layout.px(14)),
        .dot_radius = dot_radius,
        .message_y = message_y,
        .selected_width = selected_width,
        .selected_height = selected_height,
        .adjacent_width = @floatFromInt(width * 27 / 100),
        .adjacent_height = @floatFromInt(height * 27 / 100),
    };
}

fn selectionCardGeometry(layout: MenuLayout, width: u32, relative_position: f32) CardGeometry {
    const emphasis = 1.0 - @min(1.0, @abs(relative_position));
    const card_width = layout.adjacent_width + (layout.selected_width - layout.adjacent_width) * emphasis;
    const card_height = layout.adjacent_height + (layout.selected_height - layout.adjacent_height) * emphasis;
    const width_f: f32 = @floatFromInt(width);
    const side_step = width_f / 2.0 - (24.0 + layout.adjacent_width / 2.0);
    const center_x = width_f / 2.0 + relative_position * side_step;

    return .{
        .x = center_x - card_width / 2.0,
        .y = (layout.band_top + layout.band_bottom) / 2.0 - card_height / 2.0,
        .width = card_width,
        .height = card_height,
    };
}

/// Draws the coverflow-style position dots above the footer, sliding with the entry transition.
fn drawScrollDots(ctx: *z2d.Context, layout: MenuLayout, width: u32, position: f32, len: usize, slide_y: i32, theme: Menu.Theme) !void {
    const window = @min(@as(usize, 15), @as(usize, @intFromFloat(@as(f64, @floatFromInt(width)) / layout.dot_spacing)) -| 2);
    const row = widgets.pageDotsLayout(@as(f64, @floatFromInt(width)) / 2.0, position, len, window, layout.dot_spacing, layout.dot_radius);
    const dot_color = (theme.foreground & 0x00ff_ffff) | 0x5000_0000;
    const active_color = theme.accent | 0xff00_0000;
    // The entry slide moves the dots down only as far as the footer top, so they never cover the hints.
    const max_drop = @max(0.0, layout.footer_top - layout.dots_cy - layout.dot_radius - 1.0);
    const cy = layout.dots_cy + @min(@as(f64, @floatFromInt(@max(slide_y, 0))), max_drop);
    try widgets.drawPageDots(ctx, cy, row, widgets.pageDotHighlightX(row, row.start, position), layout.dot_radius, dot_color, active_color);
}

const CardRect = struct { x: u32, y: u32, width: u32, height: u32 };

/// Rounds the settled selected card to pixels; the zoom animations start and end here.
fn selectedCardRect(layout: MenuLayout, width: u32) CardRect {
    const g = selectionCardGeometry(layout, width, 0.0);
    return .{
        .x = @intFromFloat(@max(0.0, @round(g.x))),
        .y = @intFromFloat(@max(0.0, @round(g.y))),
        .width = @intFromFloat(@max(1.0, @round(g.width))),
        .height = @intFromFloat(@max(1.0, @round(g.height))),
    };
}

/// Interpolates from the selected card rect (t = 0) to the full screen (t = 1).
fn zoomRect(card: CardRect, width: u32, height: u32, t: f32) CardRect {
    const lerp = struct {
        fn f(from: u32, to: u32, amount: f32) u32 {
            const a: f32 = @floatFromInt(from);
            const b: f32 = @floatFromInt(to);
            return @intFromFloat(@round(a + (b - a) * amount));
        }
    }.f;
    return .{ .x = lerp(card.x, 0, t), .y = lerp(card.y, 0, t), .width = lerp(card.width, width, t), .height = lerp(card.height, height, t) };
}

fn entryIsLoadable(entry: Entry) bool {
    return switch (entry) {
        .restore, .rewind, .saved => true,
        .pending => false,
    };
}

fn entryTitle(entry: Entry, play_ms: u64, buf: []u8) []const u8 {
    return switch (entry) {
        .restore => "RESTORE",
        .rewind => |id| rewind_clock.ageText(buf, play_ms -| id),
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

fn savedStateFileRemains(path: [:0]const u8) bool {
    const fd_raw: isize = @bitCast(linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_raw >= 0) {
        _ = linux.close(@intCast(fd_raw));
        return true;
    }
    return -fd_raw != @as(isize, @intFromEnum(linux.E.NOENT));
}

/// Indexes the upright canvas; the runner display turns the page for the panel.
fn physicalIndex(width: u32, height: u32, logical_x: u32, logical_y: u32) usize {
    _ = height;
    return @as(usize, logical_y) * width + logical_x;
}

/// Nearest-neighbour scale into the upright canvas with source columns resolved once per blit and one division per row, like the launcher coverflow's row blits; ARMv7 has no 64-bit divide, so per-pixel division stalls three-card frames.
fn blitScaled(destination: []u32, width: u32, height: u32, source: []const u32, source_width: u32, source_height: u32, x: i32, y: i32, draw_width: u32, draw_height: u32) void {
    if (source_width == 0 or source_height == 0 or draw_width == 0 or draw_height == 0) return;
    const left: i64 = @max(0, x);
    const top: i64 = @max(0, y);
    const right: i64 = @min(@as(i64, @intCast(width)), @as(i64, x) + @as(i64, @intCast(draw_width)));
    const bottom: i64 = @min(@as(i64, @intCast(height)), @as(i64, y) + @as(i64, @intCast(draw_height)));
    if (left >= right or top >= bottom) return;

    const span: usize = @intCast(right - left);
    var source_columns_buf: [max_blit_width]u32 = undefined;
    if (span > source_columns_buf.len) return;
    const source_columns = source_columns_buf[0..span];
    for (source_columns, 0..) |*column, i| {
        const source_offset_x: u64 = @intCast(left + @as(i64, @intCast(i)) - @as(i64, x));
        column.* = @intCast(@min(@as(u64, source_width - 1), source_offset_x * source_width / draw_width));
    }

    var destination_y = top;
    while (destination_y < bottom) : (destination_y += 1) {
        const source_offset_y: u64 = @intCast(destination_y - @as(i64, y));
        const source_y: u32 = @intCast(@min(@as(u64, source_height - 1), source_offset_y * source_height / draw_height));
        const source_row = source[@as(usize, source_y) * source_width ..][0..source_width];
        const row_start = physicalIndex(width, height, @intCast(left), @intCast(destination_y));
        for (destination[row_start..][0..span], source_columns) |*pixel, column| pixel.* = source_row[column];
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

/// UI time: the recording clock while a take captures this menu, monotonic otherwise.
const monotonicNs = video.uiNowNs;

/// Builds display-order entries: Restore if present, rewinds oldest first, Pending if uncommitted, then history.
fn buildEntries(
    allocator: std.mem.Allocator,
    has_restore: bool,
    rewinds: []const rewind_clock.RewindId,
    include_pending: bool,
    ids: []const savestate.StateId,
) ![]Entry {
    const extra_count = @as(usize, @intFromBool(has_restore)) + rewinds.len + @intFromBool(include_pending);
    const entries = try allocator.alloc(Entry, try std.math.add(usize, ids.len, extra_count));
    var next_entry: usize = 0;
    if (has_restore) {
        entries[next_entry] = .restore;
        next_entry += 1;
    }
    for (rewinds) |id| {
        entries[next_entry] = .{ .rewind = id };
        next_entry += 1;
    }
    if (include_pending) {
        entries[next_entry] = .pending;
        next_entry += 1;
    }
    for (ids) |id| {
        entries[next_entry] = .{ .saved = id };
        next_entry += 1;
    }
    return entries;
}

/// Formats the state path behind an entry; null for Pending, which has no file.
fn entryStatePath(buf: []u8, slot_dir: []const u8, entry: Entry) ?[:0]const u8 {
    return switch (entry) {
        .restore => savestate.restoreStatePath(buf, slot_dir),
        .rewind => |id| rewind_store.statePath(buf, slot_dir, id),
        .pending => null,
        .saved => |id| savestate.savedStatePath(buf, slot_dir, id),
    };
}

/// Reads each entry's cheat sidecar; Pending has none. Caller owns the slice.
fn cheatFlags(allocator: std.mem.Allocator, slot_dir: []const u8, entries: []const Entry) ![]bool {
    const flags = try allocator.alloc(bool, entries.len);
    for (entries, flags) |entry, *flag| {
        var state_buf: [1024]u8 = undefined;
        var side_buf: [1056]u8 = undefined;
        const state_path = entryStatePath(&state_buf, slot_dir, entry) orelse {
            flag.* = false;
            continue;
        };
        const side = cheats.cheat_set.sidecarPath(&side_buf, state_path) orelse {
            flag.* = false;
            continue;
        };
        flag.* = cheats.cheat_set.sidecarHasCheats(side);
    }
    return flags;
}

fn pillWidth(font: *const atlas.Atlas, label: []const u8, ui_layout: UiLayout) f32 {
    return atlas.measureText(font, label) + @as(f32, @floatFromInt(ui_layout.px(6))) * 2.0;
}

/// Gives the top edge for the CHEATS pill: beside the rewind pill when both fit, one row lower on a narrow card.
fn cheatsPillTop(card_y: i32, card_width: u32, rewind_width: f32, cheats_width: f32, ui_layout: UiLayout) i32 {
    const inset = ui_layout.px(6);
    if (rewind_width == 0.0) return card_y;
    const needed = rewind_width + cheats_width + @as(f32, @floatFromInt(inset)) * 3.0;
    if (needed <= @as(f32, @floatFromInt(card_width))) return card_y;
    return card_y + @as(i32, @intCast(ui_layout.px(18) + inset / 2));
}

/// Draws a theme-accent pill inset from a card's top edge and from its `side` edge at `edge_x`.
fn drawPill(ctx: *z2d.Context, font: *const atlas.Atlas, pixels: []u32, width: u32, label: []const u8, side: enum { left, right }, edge_x: i32, top: i32, ui_layout: UiLayout, theme: Menu.Theme) void {
    const fill = theme.accent | 0xff00_0000;
    const text = ui.accentTextColour(fill, theme.background, theme.foreground);
    const inset: f32 = @floatFromInt(ui_layout.px(6));
    const pad_x: f32 = @floatFromInt(ui_layout.px(6));
    const pill_h: f32 = @floatFromInt(ui_layout.px(18));
    const pill_w = pillWidth(font, label, ui_layout);
    const edge: f32 = @floatFromInt(edge_x);
    const x = switch (side) {
        .left => edge + inset,
        .right => edge - inset - pill_w,
    };
    const y = @as(f32, @floatFromInt(top)) + inset;
    if (x < 0.0 or y < 0.0) return;
    widgets.drawCard(ctx, x, y, pill_w, pill_h, pill_h / 2.0, fill, 255) catch return; // best-effort: a failed pill must not drop the menu frame
    atlas.drawText(font, pixels, width, label, x + pad_x, y + inkCentredOffset(font, label, pill_h), text);
}

/// Gives the text origin offset that centres the drawn glyph ink of `label` in a band `band_h` tall.
fn inkCentredOffset(font: *const atlas.Atlas, label: []const u8, band_h: f32) f32 {
    var top: f32 = std.math.floatMax(f32);
    var bottom: f32 = -std.math.floatMax(f32);
    for (label) |c| {
        const glyph = atlas.getGlyph(font, c) orelse continue;
        if (glyph.bitmap_h == 0) continue;
        top = @min(top, -glyph.bearing_y);
        bottom = @max(bottom, -glyph.bearing_y + @as(f32, @floatFromInt(glyph.bitmap_h)));
    }
    if (top > bottom) return (band_h - @as(f32, @floatFromInt(font.header.font_size))) / 2.0;
    return @round((band_h - (bottom - top)) / 2.0 - top);
}

/// Gives Pending's index, after Restore and the rewinds.
fn pendingIndex(has_restore: bool, rewind_count: usize) usize {
    return @as(usize, @intFromBool(has_restore)) + rewind_count;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Entry = ModuleTestOwner.Entry;
    /// Supplies display-order entry construction for layout regression tests.
    pub const buildEntries = ModuleTestOwner.buildEntries;
    /// Supplies the sidecar scan for entry cheat flags.
    pub const cheatFlags = ModuleTestOwner.cheatFlags;
    /// Supplies the Pending index after an optional Restore entry and the rewinds.
    pub const pendingIndex = ModuleTestOwner.pendingIndex;
    /// Supplies card titles.
    pub const entryTitle = ModuleTestOwner.entryTitle;
    /// Supplies the CHEATS pill's row beside a rewind pill.
    pub const cheatsPillTop = ModuleTestOwner.cheatsPillTop;
    /// Supplies timed selection changes for navigation regression tests.
    pub const selectAt = Menu.selectAt;
    /// Supplies save-outcome handling for regression tests without core I/O.
    pub const finishSave = Menu.finishSave;
    /// Supplies interpolated selection positions for navigation regression tests.
    pub const selectionPositionAt = Menu.selectionPositionAt;
    /// Provides the original declaration for regression tests.
    pub const UiLayout = ModuleTestOwner.UiLayout;
    /// Provides the original declaration for regression tests.
    pub const atlas = ModuleTestOwner.atlas;
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const footer = ModuleTestOwner.footer;
    /// Provides the original declaration for regression tests.
    pub const input = ModuleTestOwner.input;
    /// Provides the original declaration for regression tests.
    pub const interpolatedSelectionPosition = ModuleTestOwner.interpolatedSelectionPosition;
    /// Provides the original declaration for regression tests.
    pub const monotonicNs = ModuleTestOwner.monotonicNs;
    /// Exposes the UI clock override for regression tests.
    pub const video_clock = @import("../video/video_clock.zig");
    /// Provides the original declaration for regression tests.
    pub const physicalIndex = ModuleTestOwner.physicalIndex;
    /// Provides the original declaration for regression tests.
    pub const blitScaled = ModuleTestOwner.blitScaled;
    /// Provides the original declaration for regression tests.
    pub const preview_height = ModuleTestOwner.preview_height;
    /// Provides the original declaration for regression tests.
    pub const preview_width = ModuleTestOwner.preview_width;
    /// Provides the original declaration for regression tests.
    pub const savestate = ModuleTestOwner.savestate;
    /// Provides the original declaration for regression tests.
    pub const selectionCardGeometry = ModuleTestOwner.selectionCardGeometry;
    /// Provides the original declaration for regression tests.
    pub const MenuLayout = ModuleTestOwner.MenuLayout;
    /// Provides the original declaration for regression tests.
    pub const menuLayout = ModuleTestOwner.menuLayout;
    /// Provides the original declaration for regression tests.
    pub const widgets = ModuleTestOwner.widgets;
    /// Provides the original declaration for regression tests.
    pub const selectedCardRect = ModuleTestOwner.selectedCardRect;
    /// Provides the original declaration for regression tests.
    pub const selection_animation_duration_ns = ModuleTestOwner.selection_animation_duration_ns;
    /// Provides the original declaration for regression tests.
    pub const transition_duration_ns = ModuleTestOwner.transition_duration_ns;
    /// Supplies the message setter for frame-skip regression tests.
    pub const setMessage = Menu.setMessage;
} else struct {};
