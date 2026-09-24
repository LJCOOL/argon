//! Schedules asynchronous artwork requests for launcher frames.

const std = @import("std");
const argon_mod = @import("argon");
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
    /// Allows placeholders while artwork settles after rapid navigation.
    art_settle_grace: bool,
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
    current_art_identity: art_worker_mod.ArtIdentity = .{},
    art_settle_grace: bool = false,
    last_palette: ?art_mod.PlaceholderPalette = null,

    /// Prepares the current screen's artwork requests.
    pub fn prepare(self: *ArtSchedule, ctx: *input_dispatch.Ctx, fast: fast_scroll.State, worker: *art_worker_mod.ArtWorker, art_frame: art_worker_mod.ArtSnapshot) void {
        switch (ctx.screen) {
            .console_list, .system_settings, .theme_browser, .button_layout => {},
            .rom_browse => |state| {
                if (state.roms.len > 0) {
                    const roms_ptr: usize = @intFromPtr(state.roms.ptr);
                    const cached = artWindowHasPixels(art_frame.cache, state.roms, state.selected);
                    const palette = art_mod.PlaceholderPalette{
                        .background = ctx.theme.background,
                        .foreground = ctx.theme.foreground,
                        .accent = ctx.theme.accent,
                    };
                    const palette_changed = if (self.last_palette) |previous| !previous.eql(palette) else true;
                    const palette_request = palette_changed and fast.allowsArtLoad(cached);
                    const selection_changed = roms_ptr != self.art_refresh.last_roms_ptr or state.selected != self.art_refresh.last_selected;
                    const fast_placeholder_request = fast.active and selection_changed;
                    if (palette_request or fast_placeholder_request or fast_scroll.shouldRequestArt(
                        fast,
                        cached,
                        roms_ptr,
                        state.selected,
                        self.art_refresh.last_roms_ptr,
                        self.art_refresh.last_selected,
                    )) {
                        self.art_refresh.last_roms_ptr = roms_ptr;
                        self.art_refresh.last_selected = state.selected;
                        self.last_palette = palette;
                        self.next_request_id +%= 1;
                        var neighborhood_hash: u64 = 14695981039346656037;
                        const start: usize = if (state.selected >= art_mod.CACHE_RADIUS) state.selected - art_mod.CACHE_RADIUS else 0;
                        const end: usize = @min(state.selected + art_mod.CACHE_RADIUS + 1, state.roms.len);
                        var hash_idx = start;
                        while (hash_idx < end) : (hash_idx += 1) {
                            neighborhood_hash = neighborhood_hash *% 1099511628211 ^ identityHash(&.{ state.roms[hash_idx].file_path, state.roms[hash_idx].display_name });
                            neighborhood_hash +%= hash_idx;
                        }
                        neighborhood_hash = neighborhood_hash *% 1099511628211 ^ palette.background;
                        neighborhood_hash = neighborhood_hash *% 1099511628211 ^ palette.foreground;
                        neighborhood_hash = neighborhood_hash *% 1099511628211 ^ palette.accent;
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
                            const display_name = state.roms[idx].display_name;
                            const name_len = @min(display_name.len, 255);
                            @memcpy(req.art.entries[slot].display_name[0..name_len], display_name[0..name_len]);
                            req.art.entries[slot].display_name[name_len] = 0;
                            req.art.entries[slot].rom_index = idx;
                            req.art.entries[slot].palette = palette;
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
            self.art_refresh.pending = false;
        }
        if (self.art_settle_grace and art_snapshot_identity.eql(self.current_art_identity)) {
            self.art_settle_grace = false;
        }
    }

    /// Clears artwork deduplication after rapid navigation settles.
    pub fn resetAfterFastScroll(self: *ArtSchedule) void {
        self.art_settle_grace = true;
        self.art_refresh.reset();
    }

    /// Clears policies that do not apply to the active screen.
    pub fn resetForScreen(self: *ArtSchedule, active: screen_mod.Screen) void {
        if (active != .rom_browse) {
            self.art_settle_grace = false;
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
            .art_settle_grace = self.art_settle_grace,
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
