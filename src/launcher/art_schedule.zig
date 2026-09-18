//! Schedules asynchronous artwork and screenshot requests for launcher frames.

const std = @import("std");
const argon_mod = @import("argon");
const art_mod = @import("art");
const art_worker_mod = @import("art_worker");
const browse = @import("browse");
const fast_scroll = @import("fast_scroll");
const input_dispatch = @import("input_dispatch");
const screenshot = @import("screenshot");
const screenshot_cache_mod = @import("screenshot_cache");
const screen_mod = @import("screen");
const scheduler = @import("scheduler");

/// Carries published artwork and screenshot state into the renderer.
pub const FrameData = struct {
    /// Published artwork cache snapshot.
    art_snap: *const art_mod.ArtCache,
    /// Published screenshot cache snapshot.
    ss_snap: *const screenshot_cache_mod.ScreenshotCache,
    /// Whether the artwork snapshot remained stable during capture.
    art_snap_valid: bool,
    /// Whether the screenshot snapshot remained stable during capture.
    ss_snap_valid: bool,
    /// Current save-state caller system tag.
    ss_caller_tag: []const u8,
    /// Current save-state caller ROM stem.
    ss_caller_stem: []const u8,
    /// Allows placeholders while artwork settles after rapid navigation.
    art_settle_grace: bool,
    /// Current requested artwork identity.
    art_identity: art_worker_mod.ArtIdentity,
    /// Current requested screenshot identity.
    ss_identity: art_worker_mod.ScreenshotIdentity,
    /// Identity published with the artwork snapshot.
    art_snapshot_identity: art_worker_mod.ArtIdentity,
    /// Identity published with the screenshot snapshot.
    ss_snapshot_identity: art_worker_mod.ScreenshotIdentity,
};

/// Owns artwork and screenshot request policy while borrowing launcher resources.
pub const ArtSchedule = struct {
    /// Tracks the latest ROM artwork request and pending publication state.
    art_refresh: scheduler.ArtRefreshState = .{},

    /// Records whether the latest screenshot tuple was posted to the worker.
    last_ss_posted: bool = false,
    /// Stores the truncated system tag used by the latest screenshot tuple.
    last_ss_tag_buf: [128]u8 = undefined,
    /// Gives the valid length of the latest screenshot system tag.
    last_ss_tag_len: usize = 0,
    /// Stores the truncated ROM stem used by the latest screenshot tuple.
    last_ss_stem_buf: [256]u8 = undefined,
    /// Gives the valid length of the latest screenshot ROM stem.
    last_ss_stem_len: usize = 0,
    /// Identifies the selected save slot in the latest screenshot tuple.
    last_ss_selected: usize = std.math.maxInt(usize),
    /// Stores occupancy bits from the latest screenshot tuple.
    last_ss_occ: u64 = std.math.maxInt(u64),
    /// Stores the save epoch from the latest screenshot tuple.
    last_ss_epoch: u64 = std.math.maxInt(u64),

    /// Borrows the current screenshot caller system tag for frame metadata.
    frame_ss_tag: []const u8 = "",
    /// Borrows the current screenshot caller ROM stem for frame metadata.
    frame_ss_stem: []const u8 = "",
    /// Monotonically identifies posted artwork and screenshot requests with wrapping arithmetic.
    next_request_id: u64 = 0,
    /// Identifies the artwork window currently requested by the launcher.
    current_art_identity: art_worker_mod.ArtIdentity = .{},
    /// Identifies the screenshot window currently requested by the launcher.
    current_ss_identity: art_worker_mod.ScreenshotIdentity = .{},
    /// Allows artwork placeholders while rapid-navigation requests settle.
    art_settle_grace: bool = false,

    /// Prepares the current screen's artwork and screenshot requests.
    pub fn prepare(self: *ArtSchedule, ctx: *input_dispatch.Ctx, fast: fast_scroll.State, worker: *art_worker_mod.ArtWorker, art_frame: art_worker_mod.ArtSnapshot) void {
        switch (ctx.screen) {
            .console_list, .system_settings, .theme_browser, .button_layout => {},
            .rom_browse => |state| {
                if (state.roms.len > 0) {
                    const roms_ptr: usize = @intFromPtr(state.roms.ptr);
                    const cached = artWindowHasPixels(art_frame.cache, state.roms, state.selected);
                    if (fast_scroll.shouldRequestArt(
                        fast,
                        cached,
                        roms_ptr,
                        state.selected,
                        self.art_refresh.last_roms_ptr,
                        self.art_refresh.last_selected,
                    )) {
                        self.art_refresh.last_roms_ptr = roms_ptr;
                        self.art_refresh.last_selected = state.selected;
                        self.next_request_id +%= 1;
                        var neighborhood_hash: u64 = 14695981039346656037;
                        const start: usize = if (state.selected >= art_mod.CACHE_RADIUS) state.selected - art_mod.CACHE_RADIUS else 0;
                        const end: usize = @min(state.selected + art_mod.CACHE_RADIUS + 1, state.roms.len);
                        var hash_idx = start;
                        while (hash_idx < end) : (hash_idx += 1) {
                            neighborhood_hash = neighborhood_hash *% 1099511628211 ^ identityHash(&.{state.roms[hash_idx].file_path});
                            neighborhood_hash +%= hash_idx;
                        }
                        self.current_art_identity = .{
                            .request_id = self.next_request_id,
                            .caller_id = roms_ptr,
                            .selected = state.selected,
                            .neighborhood_id = neighborhood_hash,
                        };
                        var req: art_worker_mod.Request = .{
                            .art = .{
                                .selected = state.selected,
                                .entries = std.mem.zeroes([art_mod.CACHE_SIZE]art_worker_mod.ArtSlotReq),
                                .identity = self.current_art_identity,
                            },
                        };
                        var slot: usize = 0;
                        var idx = start;
                        while (idx < end and slot < art_mod.CACHE_SIZE) : (idx += 1) {
                            const fp = state.roms[idx].file_path;
                            const n = @min(fp.len, 511);
                            @memcpy(req.art.entries[slot].path[0..n], fp[0..n]);
                            req.art.entries[slot].path[n] = 0;
                            req.art.entries[slot].rom_index = idx;
                            req.art.entries[slot].valid = true;
                            slot += 1;
                        }
                        worker.post(req);
                        self.art_refresh.pending = true;
                    }
                } else {
                    self.art_refresh.reset();
                }
            },
            .save_browser => |state| {
                var caller_system_tag: []const u8 = "";
                var caller_stem: []const u8 = "";
                switch (state.caller.screen) {
                    .rom_browse => {
                        if (state.caller.roms.len > 0 and state.caller.selected < state.caller.roms.len) {
                            const rom_entry = state.caller.roms[state.caller.selected];
                            caller_system_tag = rom_entry.system.tag;
                            caller_stem = screenshot.romStem(std.fs.path.basename(rom_entry.file_path));
                        }
                    },
                    else => {},
                }

                self.frame_ss_tag = caller_system_tag;
                self.frame_ss_stem = caller_stem;
                if (caller_system_tag.len > 0 and state.slots.len > 0 and state.selected_slot < state.slots.len) {
                    var occ: u64 = 0;
                    for (state.slots, 0..) |s, i| {
                        if (i < 64 and s.is_occupied) occ |= @as(u64, 1) << @intCast(i);
                    }
                    const tag_ok = self.last_ss_posted and
                        self.last_ss_tag_len == caller_system_tag.len and
                        std.mem.eql(u8, self.last_ss_tag_buf[0..self.last_ss_tag_len], caller_system_tag);
                    const stem_ok = self.last_ss_posted and
                        self.last_ss_stem_len == caller_stem.len and
                        std.mem.eql(u8, self.last_ss_stem_buf[0..self.last_ss_stem_len], caller_stem);
                    const epoch = screenshot.save_epoch;
                    const tuple_changed = !tag_ok or !stem_ok or
                        state.selected_slot != self.last_ss_selected or
                        occ != self.last_ss_occ or
                        epoch != self.last_ss_epoch;
                    if (tuple_changed) {
                        const tag_n = @min(caller_system_tag.len, 128);
                        const stem_n = @min(caller_stem.len, 256);
                        self.next_request_id +%= 1;
                        var neighborhood_hash: u64 = occ ^ (@as(u64, state.selected_slot) *% 1099511628211);
                        for (state.slots) |slot_entry| {
                            neighborhood_hash = neighborhood_hash *% 1099511628211 +% slot_entry.slot_number;
                            if (slot_entry.is_occupied) neighborhood_hash +%= 1;
                        }
                        self.current_ss_identity = .{
                            .request_id = self.next_request_id,
                            .caller_id = identityHash(&.{ caller_system_tag, caller_stem }),
                            .selected_slot = state.selected_slot,
                            .neighborhood_id = neighborhood_hash,
                            .save_generation = @truncate(epoch),
                        };
                        @memcpy(self.last_ss_tag_buf[0..tag_n], caller_system_tag[0..tag_n]);
                        self.last_ss_tag_len = tag_n;
                        @memcpy(self.last_ss_stem_buf[0..stem_n], caller_stem[0..stem_n]);
                        self.last_ss_stem_len = stem_n;
                        self.last_ss_selected = state.selected_slot;
                        self.last_ss_occ = occ;
                        self.last_ss_epoch = epoch;
                        self.last_ss_posted = !fast.active;
                        if (!fast.active) {
                            var req: art_worker_mod.Request = .{
                                .screenshot = .{
                                    .caller_tag = std.mem.zeroes([128]u8),
                                    .tag_len = @intCast(tag_n),
                                    .caller_stem = std.mem.zeroes([256]u8),
                                    .stem_len = @intCast(stem_n),
                                    .selected_slot = state.selected_slot,
                                    .slots = std.mem.zeroes([3]art_worker_mod.SsSlotReq),
                                    .save_generation = @truncate(epoch),
                                    .identity = self.current_ss_identity,
                                },
                            };
                            @memcpy(req.screenshot.caller_tag[0..tag_n], caller_system_tag[0..tag_n]);
                            @memcpy(req.screenshot.caller_stem[0..stem_n], caller_stem[0..stem_n]);
                            const start: usize = if (state.selected_slot >= 1) state.selected_slot - 1 else 0;
                            const end: usize = @min(state.selected_slot + 2, state.slots.len);
                            var slot: usize = 0;
                            var idx = start;
                            while (idx < end and slot < 3) : (idx += 1) {
                                req.screenshot.slots[slot] = .{
                                    .slot_index = idx,
                                    .slot_number = state.slots[idx].slot_number,
                                    .is_occupied = state.slots[idx].is_occupied,
                                    .valid = true,
                                };
                                slot += 1;
                            }
                            worker.post(req);
                        }
                    }
                }
            },
        }

        const art_snapshot_identity = art_frame.identity;
        if (self.art_refresh.pending and art_snapshot_identity.eql(self.current_art_identity)) {
            self.art_refresh.pending = false;
        }
        if (self.art_settle_grace and art_snapshot_identity.eql(self.current_art_identity)) {
            self.art_settle_grace = false;
        }
    }

    /// Clears artwork and screenshot deduplication after rapid navigation settles.
    pub fn resetAfterFastScroll(self: *ArtSchedule) void {
        self.art_settle_grace = true;
        self.art_refresh.reset();
        self.last_ss_posted = false;
        self.last_ss_selected = std.math.maxInt(usize);
        self.last_ss_occ = std.math.maxInt(u64);
        self.last_ss_epoch = std.math.maxInt(u64);
    }

    /// Clears policies that do not apply to the active screen.
    pub fn resetForScreen(self: *ArtSchedule, active: screen_mod.Screen) void {
        if (active != .rom_browse) {
            self.art_settle_grace = false;
            self.art_refresh.reset();
        }
        if (active != .save_browser) {
            self.last_ss_posted = false;
            self.last_ss_selected = std.math.maxInt(usize);
        }
    }

    /// Clears pending artwork publication after the leaving frame is presented.
    pub fn resetAfterLaunch(self: *ArtSchedule) void {
        self.art_refresh.reset();
    }

    /// Reports whether the renderer should continue polling for artwork publication.
    pub fn pending(self: *const ArtSchedule) bool {
        return self.art_refresh.pending;
    }

    /// Captures stable worker snapshots and scheduler metadata for one frame.
    pub fn frameData(self: *const ArtSchedule, worker: *const art_worker_mod.ArtWorker, fast_active: bool, art_frame: art_worker_mod.ArtSnapshot) FrameData {
        _ = fast_active;
        const ss_snap = worker.screenshotFrontWindow();
        const ss_snapshot_identity = worker.frontScreenshotIdentity();
        return .{
            .art_snap = art_frame.cache,
            .ss_snap = ss_snap,
            .art_snap_valid = true,
            .ss_snap_valid = worker.screenshotFrontWindow() == ss_snap,
            .ss_caller_tag = self.frame_ss_tag,
            .ss_caller_stem = self.frame_ss_stem,
            .art_settle_grace = self.art_settle_grace,
            .art_identity = self.current_art_identity,
            .ss_identity = self.current_ss_identity,
            .art_snapshot_identity = art_frame.identity,
            .ss_snapshot_identity = ss_snapshot_identity,
        };
    }
};

fn identityHash(parts: []const []const u8) u64 {
    var hash: u64 = 14695981039346656037;
    for (parts) |part| {
        for (part) |byte| {
            hash ^= byte;
            hash *%= 1099511628211;
        }
        hash ^= 0xff;
        hash *%= 1099511628211;
    }
    return hash;
}

fn artWindowHasPixels(cache: anytype, roms: []const browse.RomEntry, selected: usize) bool {
    if (roms.len == 0 or selected >= roms.len) return false;
    const start: usize = if (selected >= art_mod.CACHE_RADIUS) selected - art_mod.CACHE_RADIUS else 0;
    const end: usize = @min(selected + art_mod.CACHE_RADIUS + 1, roms.len);
    var idx = start;
    while (idx < end) : (idx += 1) {
        if (cache.getPixels(idx, roms[idx].file_path) == null) return false;
    }
    return true;
}

test "identity hash separates adjacent path parts" {
    try std.testing.expect(identityHash(&.{ "ab", "c" }) != identityHash(&.{ "a", "bc" }));
}

test "artwork window requires every visible slot" {
    const TestCache = struct {
        pixels: [7]bool,

        fn getPixels(self: *const @This(), index: usize, file_path: []const u8) ?[]const u8 {
            _ = file_path;
            return if (self.pixels[index]) "pixel" else null;
        }
    };

    var system: argon_mod.System = undefined;
    var test_roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("A"), .file_path = @constCast("/a"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("B"), .file_path = @constCast("/b"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("C"), .file_path = @constCast("/c"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("D"), .file_path = @constCast("/d"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("E"), .file_path = @constCast("/e"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("F"), .file_path = @constCast("/f"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("G"), .file_path = @constCast("/g"), .system = &system, .is_bundle = false },
    };
    var cache = TestCache{ .pixels = .{ true, true, true, true, true, true, false } };
    try std.testing.expect(!artWindowHasPixels(&cache, &test_roms, 3));
}

test "fast-scroll reset clears deduplication and pending publication state" {
    var schedule = ArtSchedule{};
    schedule.art_refresh = .{ .last_roms_ptr = 42, .last_selected = 3, .pending = true };
    schedule.last_ss_posted = true;
    schedule.last_ss_selected = 2;
    schedule.last_ss_occ = 7;
    schedule.last_ss_epoch = 8;

    schedule.resetAfterFastScroll();

    try std.testing.expectEqual(scheduler.ArtRefreshState{}, schedule.art_refresh);
    try std.testing.expect(!schedule.last_ss_posted);
    try std.testing.expectEqual(std.math.maxInt(usize), schedule.last_ss_selected);
    try std.testing.expectEqual(std.math.maxInt(u64), schedule.last_ss_occ);
    try std.testing.expectEqual(std.math.maxInt(u64), schedule.last_ss_epoch);
}

test "frame metadata preserves published worker identities" {
    var schedule = ArtSchedule{};
    const art_identity = art_worker_mod.ArtIdentity{ .request_id = 4, .caller_id = 5, .selected = 6, .neighborhood_id = 7 };
    const ss_identity = art_worker_mod.ScreenshotIdentity{ .request_id = 8, .caller_id = 9, .selected_slot = 10, .neighborhood_id = 11, .save_generation = 12 };
    schedule.current_art_identity = art_identity;
    schedule.current_ss_identity = ss_identity;

    var worker: art_worker_mod.ArtWorker = .{};
    worker.win_identity[0] = art_identity;
    worker.ss_win0.identity = ss_identity;
    worker.published_ss_request_id.store(@intCast(ss_identity.request_id), .release);

    const frame = schedule.frameData(&worker, false, .{
        .cache = worker.frontWindow(),
        .identity = worker.frontArtIdentity(),
    });

    try std.testing.expect(frame.art_snap == worker.frontWindow());
    try std.testing.expect(frame.ss_snap == worker.screenshotFrontWindow());
    try std.testing.expect(frame.art_snap_valid);
    try std.testing.expect(frame.ss_snap_valid);
    try std.testing.expectEqual(art_identity, frame.art_identity);
    try std.testing.expectEqual(ss_identity, frame.ss_identity);
    try std.testing.expectEqual(art_identity, frame.art_snapshot_identity);
    try std.testing.expectEqual(ss_identity, frame.ss_snapshot_identity);
}
