//! Schedules asynchronous artwork requests for launcher frames.

const std = @import("std");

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
            .console_list, .system_settings, .theme_browser, .button_layout, .animations, .font => {},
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const artWindowIsResolved = ModuleTestOwner.artWindowIsResolved;
    /// Provides the original declaration for regression tests.
    pub const art_mod = ModuleTestOwner.art_mod;
    /// Provides the original declaration for regression tests.
    pub const art_worker_mod = ModuleTestOwner.art_worker_mod;
    /// Provides the original declaration for regression tests.
    pub const browse = ModuleTestOwner.browse;
    /// Provides the original declaration for regression tests.
    pub const fast_scroll = ModuleTestOwner.fast_scroll;
    /// Provides the original declaration for regression tests.
    pub const identityHash = ModuleTestOwner.identityHash;
    /// Provides the original declaration for regression tests.
    pub const input_dispatch = ModuleTestOwner.input_dispatch;
} else struct {};
