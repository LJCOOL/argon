//! Schedules asynchronous artwork requests for launcher frames.

const std = @import("std");
const argon_mod = @import("systems");
const art_mod = @import("art");
const art_worker_mod = @import("art_worker");
const browse = @import("browse");
const fast_scroll = @import("fast_scroll");
const input_dispatch = @import("input_dispatch");
const screen_mod = @import("screen");
const scheduler = @import("scheduler");

/// Carries published artwork state into the renderer.
pub const FrameData = struct {
    /// Published artwork cache snapshot.
    art_snap: *const art_mod.ArtCache,
    /// Whether the artwork snapshot remained stable during capture.
    art_snap_valid: bool,
    /// Identifies the latest request submitted by the scheduler.
    art_identity: art_worker_mod.ArtIdentity,
    /// Identity published with the artwork snapshot.
    art_snapshot_identity: art_worker_mod.ArtIdentity,
};

/// Owns artwork request policy while borrowing launcher resources.
pub const ArtSchedule = struct {
    /// Tracks the latest ROM artwork request and pending publication state.
    art_refresh: scheduler.ArtRefreshState = .{},

    /// Monotonically identifies posted artwork requests with wrapping arithmetic.
    next_request_id: u64 = 0,
    /// Identifies the latest requested artwork window.
    current_art_identity: art_worker_mod.ArtIdentity = .{},

    /// Prepares the current screen's artwork requests.
    pub fn prepare(self: *ArtSchedule, ctx: *input_dispatch.Ctx, fast: fast_scroll.State, worker: *art_worker_mod.ArtWorker, art_frame: art_worker_mod.ArtSnapshot) void {
        switch (ctx.screen) {
            .console_list, .system_settings, .theme_browser, .button_layout => {},
            .rom_browse => |state| {
                if (state.roms.len > 0) {
                    const roms_ptr: usize = @intFromPtr(state.roms.ptr);
                    const selection_changed = roms_ptr != self.art_refresh.last_roms_ptr or state.selected != self.art_refresh.last_selected;
                    if (selection_changed) {
                        const prefetch_forward = if (fast.direction) |direction|
                            direction == .right or direction == .down
                        else
                            roms_ptr != self.art_refresh.last_roms_ptr or state.selected >= self.art_refresh.last_selected;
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
                                .prefetch_forward = prefetch_forward,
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
        }

        const art_snapshot_identity = art_frame.identity;
        if (self.art_refresh.pending and art_snapshot_identity.eql(self.current_art_identity)) {
            if (ctx.screen == .rom_browse) {
                const state = ctx.screen.rom_browse;
                self.art_refresh.pending = !artWindowIsResolved(art_frame.cache, state.roms, state.selected);
            }
        }
    }

    /// Clears artwork deduplication after rapid navigation settles.
    pub fn resetAfterFastScroll(self: *ArtSchedule) void {
        self.art_refresh.reset();
    }

    /// Clears policies that do not apply to the active screen.
    pub fn resetForScreen(self: *ArtSchedule, active: screen_mod.Screen) void {
        if (active != .rom_browse) {
            self.art_refresh.reset();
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

    /// Captures stable worker artwork and scheduler metadata for one frame.
    pub fn frameData(self: *const ArtSchedule, art_frame: art_worker_mod.ArtSnapshot) FrameData {
        return .{
            .art_snap = art_frame.cache,
            .art_snap_valid = true,
            .art_identity = self.current_art_identity,
            .art_snapshot_identity = art_frame.identity,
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

fn artWindowIsResolved(cache: anytype, roms: []const browse.RomEntry, selected: usize) bool {
    if (roms.len == 0 or selected >= roms.len) return false;
    const start: usize = if (selected >= art_mod.CACHE_RADIUS) selected - art_mod.CACHE_RADIUS else 0;
    const end: usize = @min(selected + art_mod.CACHE_RADIUS + 1, roms.len);
    var idx = start;
    while (idx < end) : (idx += 1) {
        if (!cache.isResolved(idx, roms[idx].file_path)) return false;
    }
    return true;
}

test "identity hash separates adjacent path parts" {
    try std.testing.expect(identityHash(&.{ "ab", "c" }) != identityHash(&.{ "a", "bc" }));
}

test "artwork window requires every requested slot" {
    const TestCache = struct {
        pixels: [7]bool,

        fn isResolved(self: *const @This(), index: usize, file_path: []const u8) bool {
            _ = file_path;
            return self.pixels[index];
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
    try std.testing.expect(!artWindowIsResolved(&cache, &test_roms, 3));
}

test "artwork polling waits for neighbors and resolves missing covers without reposting" {
    var system: argon_mod.System = undefined;
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("A"), .file_path = @constCast("/a.gb"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("B"), .file_path = @constCast("/b.gb"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("C"), .file_path = @constCast("/c.gb"), .system = &system, .is_bundle = false },
    };
    var ctx: input_dispatch.Ctx = undefined;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };
    var worker = art_worker_mod.ArtWorker{ .io = std.testing.io };
    var cache = art_mod.ArtCache.init(std.testing.allocator);
    defer cache.deinit();
    var schedule = ArtSchedule{};
    const rapid = fast_scroll.State{ .active = true, .direction = .right };
    schedule.prepare(&ctx, rapid, &worker, .{ .cache = &cache, .identity = .{} });
    const request = worker.ring[0];
    try std.testing.expect(schedule.pending());
    cache.installUnavailable(&cache.entries[0], 1, roms[1].file_path, .missing);
    schedule.prepare(&ctx, rapid, &worker, .{ .cache = &cache, .identity = request.art.identity });
    try std.testing.expect(schedule.pending());
    cache.installUnavailable(&cache.entries[1], 0, roms[0].file_path, .missing);
    cache.installUnavailable(&cache.entries[2], 2, roms[2].file_path, .missing);
    schedule.prepare(&ctx, rapid, &worker, .{ .cache = &cache, .identity = request.art.identity });
    try std.testing.expect(!schedule.pending());
    try std.testing.expectEqual(@as(u64, 1), schedule.next_request_id);
    try std.testing.expect(!request.art.selected_only);
}

test "artwork requests cover twelve neighbors and follow direction reversals" {
    var system: argon_mod.System = undefined;
    var roms: [27]browse.RomEntry = undefined;
    var paths: [27][24]u8 = undefined;
    for (&roms, &paths, 0..) |*rom, *path, index| {
        rom.* = .{
            .display_name = @constCast("Cover"),
            .file_path = try std.fmt.bufPrint(path, "/cover-{d}.gb", .{index}),
            .system = &system,
            .is_bundle = false,
        };
    }
    var ctx: input_dispatch.Ctx = undefined;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 12,
        .scroll = 0,
        .is_recents = false,
    } };
    var worker = art_worker_mod.ArtWorker{ .io = std.testing.io };
    var cache = art_mod.ArtCache.init(std.testing.allocator);
    defer cache.deinit();
    var schedule = ArtSchedule{};
    schedule.prepare(&ctx, .{ .active = true, .direction = .right }, &worker, .{ .cache = &cache, .identity = .{} });
    const first = worker.ring[0].art;
    var valid: usize = 0;
    for (first.entries) |entry| {
        if (entry.valid) valid += 1;
    }
    try std.testing.expectEqual(@as(usize, 25), valid);
    try std.testing.expectEqual(@as(usize, 0), first.entries[0].rom_index);
    try std.testing.expectEqual(@as(usize, 24), first.entries[24].rom_index);
    try std.testing.expect(first.prefetch_forward);
    try std.testing.expect(!first.selected_only);

    ctx.screen.rom_browse.selected = 11;
    schedule.prepare(&ctx, .{ .active = true, .direction = .left }, &worker, .{ .cache = &cache, .identity = .{} });
    const second = worker.ring[1].art;
    try std.testing.expect(!second.prefetch_forward);
    try std.testing.expect(!second.entries[24].valid);
    try std.testing.expectEqual(@as(usize, 23), second.entries[23].rom_index);

    ctx.screen.rom_browse.selected = 12;
    schedule.prepare(&ctx, .{}, &worker, .{ .cache = &cache, .identity = .{} });
    try std.testing.expect(worker.ring[2].art.prefetch_forward);
}
