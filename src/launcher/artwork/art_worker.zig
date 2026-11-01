//! Coordinates asynchronous artwork loading.

const std = @import("std");
const builtin = @import("builtin");
const art_mod = @import("art");
const log = @import("log");

/// Sets worker restart attempts after interruption.
pub const RESUME_ATTEMPTS: usize = 3;

/// Sets delay between worker restart attempts.
pub const RESUME_RETRY_DURATION: std.Io.Duration = std.Io.Duration.fromMilliseconds(50);

/// Describes one artwork request.
pub const ArtSlotReq = struct {
    rom_index: usize,
    path: [512:0]u8,
    valid: bool,
};

/// Identifies one ROM artwork window published by the worker.
pub const ArtIdentity = struct {
    request_id: u64 = 0,
    caller_id: u64 = 0,
    selected: usize = 0,
    neighborhood_id: u64 = 0,

    /// Reports whether two artwork windows describe the same browse state.
    pub fn eql(self: ArtIdentity, other: ArtIdentity) bool {
        return self.request_id == other.request_id and self.caller_id == other.caller_id and
            self.selected == other.selected and self.neighborhood_id == other.neighborhood_id;
    }
};

/// Pairs one artwork cache window with the identity it represents.
pub const ArtSnapshot = struct {
    /// Supplies the cache window held for one render frame.
    cache: *const art_mod.ArtCache,
    /// Supplies the identity paired with `cache`.
    identity: ArtIdentity,
};

/// Carries one artwork request.
pub const Request = union(enum) {
    art: struct {
        selected: usize,
        entries: [art_mod.CACHE_SIZE]ArtSlotReq,
        identity: ArtIdentity = .{},
        selected_only: bool = false,
        /// Prefetches higher ROM indices first when true.
        prefetch_forward: bool = false,
    },
};

/// Owns worker state and double-buffered caches.
pub const ArtWorker = struct {
    const ArtPhase = enum { selected, preceding, following };

    thread: ?std.Thread = null,

    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// Controls whether cache misses may decode artwork.
    art_loading_enabled: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),

    pending: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),

    ring: [3]Request = undefined,

    io: std.Io = undefined,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    art_frame_mutex: std.Io.Mutex = .init,

    newest_ready: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),

    win_identity: [2]ArtIdentity = .{ .{}, .{} },

    win0: art_mod.ArtCache = undefined,
    win1: art_mod.ArtCache = undefined,

    mma_source_mode: bool = false,
    max_ui_scale: u8 = 2,

    win_paths: [2][art_mod.CACHE_SIZE][512:0]u8 = undefined,
    win_path_valid: [2][art_mod.CACHE_SIZE]bool = std.mem.zeroes([2][art_mod.CACHE_SIZE]bool),

    request: Request = undefined,

    post_index: u8 = 0,

    /// Signals in-flight decode batches to abandon work for park.
    parking: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// Marks a request abandoned because the worker was parked.
    interrupted_by_park: bool = false,

    allocator: std.mem.Allocator = undefined,

    /// Counts published artwork windows.
    publish_count: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    /// Records when the current request first published, for latency logging.
    first_publish_ns: ?i64 = null,

    /// Runs after each successful cover decode in test builds only.
    test_after_decode: if (builtin.is_test) ?*const fn (*ArtWorker) void else void = if (builtin.is_test) null else {},

    started: bool = false,

    /// Starts worker; false means spawning failed.
    pub fn start(self: *ArtWorker, allocator: std.mem.Allocator, io: std.Io) bool {
        self.io = io;
        if (!self.started) {
            self.allocator = allocator;
            self.win0 = art_mod.ArtCache.initForScale(allocator, self.max_ui_scale);
            self.win1 = art_mod.ArtCache.initForScale(allocator, self.max_ui_scale);
            self.win0.mma_source_mode = self.mma_source_mode;
            self.win1.mma_source_mode = self.mma_source_mode;
            self.win_paths = std.mem.zeroes([2][art_mod.CACHE_SIZE][512:0]u8);
            self.win_path_valid = std.mem.zeroes([2][art_mod.CACHE_SIZE]bool);
            self.pending.store(-1, .release);
            self.newest_ready.store(0, .release);
            self.started = true;
        }
        self.parking.store(false, .release);
        self.running.store(true, .release);

        self.thread = std.Thread.spawn(.{}, loop, .{self}) catch |err| {
            var err_buf: [128]u8 = undefined;
            const err_msg = std.fmt.bufPrint(&err_buf, "art worker spawn failed: {}", .{err}) catch @constCast("art worker spawn failed");
            log.err(err_msg);
            self.running.store(false, .release);
            return false;
        };
        return true;
    }

    /// Enables or defers artwork cache-miss decoding without dropping requests.
    pub fn setArtLoadingEnabled(self: *ArtWorker, enabled: bool) void {
        self.art_loading_enabled.store(enabled, .release);
    }

    /// Changes cache source storage after stopping request processing and
    /// waiting for render snapshots to release both cache windows.
    pub fn setMmaSourceMode(self: *ArtWorker, enabled: bool) void {
        if (self.mma_source_mode == enabled) return;
        if (!self.started) {
            self.mma_source_mode = enabled;
            return;
        }
        const restart_worker = self.thread != null;
        self.park();

        self.art_frame_mutex.lockUncancelable(self.io);
        self.win0.mma_source_mode = enabled;
        self.win1.mma_source_mode = enabled;
        var seen: [art_mod.CACHE_SIZE * 2]?*art_mod.ArtSource = .{null} ** (art_mod.CACHE_SIZE * 2);
        var seen_len: usize = 0;
        for (0..2) |win_idx| {
            const win = self.windowPtr(@intCast(win_idx));
            for (0..art_mod.CACHE_SIZE) |slot| {
                if (!self.win_path_valid[win_idx][slot]) continue;
                const source = win.entries[slot].source orelse continue;
                var already_seen = false;
                for (seen[0..seen_len]) |prior| {
                    if (prior.? == source) {
                        already_seen = true;
                        break;
                    }
                }
                if (already_seen) continue;
                seen[seen_len] = source;
                seen_len += 1;
                if (enabled) {
                    _ = source.promoteToMma();
                } else {
                    _ = source.demoteToHeap();
                }
            }
        }
        self.mma_source_mode = enabled;
        self.art_frame_mutex.unlock(self.io);

        if (restart_worker) _ = self.@"resume"();
    }

    /// Stops processing and joins worker thread.
    pub fn park(self: *ArtWorker) void {
        if (self.thread) |t| {
            self.mutex.lockUncancelable(self.io);
            self.running.store(false, .release);
            self.parking.store(true, .release);
            self.mutex.unlock(self.io);
            self.cond.signal(self.io);
            t.join();
            self.thread = null;
        }
    }

    /// Restarts worker while preserving windows.
    pub fn @"resume"(self: *ArtWorker) bool {
        if (self.thread != null) return true;
        var attempt: usize = 0;
        while (attempt < RESUME_ATTEMPTS) : (attempt += 1) {
            if (self.start(self.allocator, self.io)) return true;
            if (attempt + 1 < RESUME_ATTEMPTS) {
                std.Io.sleep(self.io, RESUME_RETRY_DURATION, .awake) catch {}; // best-effort: an interrupted backoff sleep only shortens the retry delay
            }
        }
        return false;
    }

    /// Stops worker and releases cache ownership.
    pub fn stop(self: *ArtWorker) void {
        self.park();
        self.win0.freeOwned(&self.win_path_valid[0]);
        self.win1.freeOwned(&self.win_path_valid[1]);
        self.pending.store(-1, .release);
        self.started = false;
    }

    /// Queues the newest request for processing.
    pub fn post(self: *ArtWorker, req: Request) void {
        self.mutex.lockUncancelable(self.io);
        const i = self.post_index;
        self.ring[i] = req;
        self.post_index = (i + 1) % 3;
        self.pending.store(@intCast(i), .release);
        self.mutex.unlock(self.io);
        self.cond.signal(self.io);
    }

    /// Acquires the published artwork window for one render frame.
    pub fn beginArtFrame(self: *ArtWorker) ArtSnapshot {
        self.art_frame_mutex.lockUncancelable(self.io);
        const idx = self.newest_ready.load(.acquire);
        return .{
            .cache = self.window(idx),
            .identity = self.win_identity[idx],
        };
    }

    /// Releases the artwork window acquired for one render frame.
    pub fn endArtFrame(self: *ArtWorker) void {
        self.art_frame_mutex.unlock(self.io);
    }

    /// Returns the published artwork cache; callers must not read it while the worker runs.
    pub fn frontWindow(self: *const ArtWorker) *const art_mod.ArtCache {
        const idx = self.newest_ready.load(.acquire);
        return if (idx == 0) &self.win0 else &self.win1;
    }

    /// Returns the identity published with the current artwork window.
    pub fn frontArtIdentity(self: *ArtWorker) ArtIdentity {
        self.art_frame_mutex.lockUncancelable(self.io);
        defer self.art_frame_mutex.unlock(self.io);
        return self.win_identity[self.newest_ready.load(.acquire)];
    }

    /// Copies the newest posted request under the mutex so posts cannot tear it.
    fn takeRequest(self: *ArtWorker) ?usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const idx = self.pending.swap(-1, .acquire);
        if (idx < 0) return null;
        self.request = self.ring[@intCast(idx)];
        return @intCast(idx);
    }

    /// Re-queues an interrupted request unless a newer one has been posted.
    fn requeue(self: *ArtWorker, idx: usize) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        _ = self.pending.cmpxchgStrong(-1, @intCast(idx), .release, .monotonic);
    }

    fn loop(self: *ArtWorker) void {
        while (self.running.load(.acquire)) {
            if (self.takeRequest()) |idx| {
                self.interrupted_by_park = false;
                self.processRequest();
                if (self.interrupted_by_park) self.requeue(idx);
                continue;
            }
            self.mutex.lockUncancelable(self.io);
            if (self.pending.load(.acquire) < 0 and self.running.load(.acquire)) {
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
            self.mutex.unlock(self.io);
        }
    }

    fn processRequest(self: *ArtWorker) void {
        self.processArtRequest();
    }

    fn processArtRequest(self: *ArtWorker) void {
        const t0 = art_mod.monotonicNs();
        self.first_publish_ns = null;
        const publishes_before = self.publish_count.load(.monotonic);
        const before = self.win0.decode_count.load(.monotonic) +% self.win1.decode_count.load(.monotonic);

        var misses: usize = 0;
        var any_valid = false;
        for (&self.request.art.entries) |*req| {
            if (!req.valid) continue;
            any_valid = true;
            const front_idx = self.newest_ready.load(.acquire);
            if (self.findReusableSlot(front_idx, req) == null) misses += 1;
        }

        const front_idx = self.newest_ready.load(.acquire);
        const identity_changed = !self.win_identity[front_idx].eql(self.request.art.identity);

        if (any_valid and (misses > 0 or identity_changed)) {
            if (!self.processArtPhase(.selected)) return;
            const first: ArtPhase = if (self.request.art.prefetch_forward) .following else .preceding;
            const second: ArtPhase = if (self.request.art.prefetch_forward) .preceding else .following;
            if (!self.processArtPhase(first) or !self.processArtPhase(second)) return;
            for (4..art_mod.CACHE_RADIUS + 1) |distance| {
                if (!self.processArtRange(first, distance) or !self.processArtRange(second, distance)) return;
            }
        }

        const decodes = (self.win0.decode_count.load(.monotonic) +% self.win1.decode_count.load(.monotonic)) -% before;
        const publishes = self.publish_count.load(.monotonic) -% publishes_before;
        const first_ms: i64 = if (self.first_publish_ns) |ns| @divTrunc(ns - t0, 1_000_000) else -1;
        const ms = @divTrunc(art_mod.monotonicNs() - t0, 1_000_000);
        var lb: [160]u8 = undefined;
        const lm = std.fmt.bufPrint(&lb, "art cache: selected={d} decodes={d} publishes={d} first_ms={d} ms={d}", .{ self.request.art.selected, decodes, publishes, first_ms, ms }) catch "art cache: stats";
        log.info(lm);
    }

    fn processArtPhase(self: *ArtWorker, phase: ArtPhase) bool {
        return self.processArtRange(phase, if (phase == .selected) 0 else 3);
    }

    fn includes(self: *const ArtWorker, req: *const ArtSlotReq, phase: ArtPhase, radius: usize) bool {
        const selected = self.request.art.selected;
        const distance = if (req.rom_index > selected) req.rom_index - selected else selected - req.rom_index;
        return req.valid and distance <= radius and switch (phase) {
            .selected => req.rom_index == selected,
            .preceding => req.rom_index <= selected,
            .following => req.rom_index >= selected,
        };
    }

    fn nearer(selected: usize, a: ArtSlotReq, b: ArtSlotReq) bool {
        if (!a.valid) return false;
        if (!b.valid) return true;
        const a_distance = if (a.rom_index > selected) a.rom_index - selected else selected - a.rom_index;
        const b_distance = if (b.rom_index > selected) b.rom_index - selected else selected - b.rom_index;
        return a_distance < b_distance;
    }

    fn shouldAbort(self: *ArtWorker) bool {
        if (self.pending.load(.acquire) >= 0) return true;
        if (!self.parking.load(.acquire)) return false;
        self.interrupted_by_park = true;
        return true;
    }

    fn processArtRange(self: *ArtWorker, phase: ArtPhase, radius: usize) bool {
        if (self.shouldAbort()) return false;

        const front_idx = self.newest_ready.load(.acquire);
        if (radius > 3) {
            var needs_load = false;
            for (&self.request.art.entries) |*req| {
                if (self.includes(req, phase, radius) and self.findReusableSlot(front_idx, req) == null) {
                    needs_load = true;
                    break;
                }
            }
            if (!needs_load) return true;
        }
        std.sort.insertion(ArtSlotReq, &self.request.art.entries, self.request.art.selected, nearer);
        while (true) {
            switch (self.buildRangePass(phase, radius)) {
                .decoded => continue,
                .done => return true,
                .aborted => return false,
            }
        }
    }

    const PassResult = enum { decoded, done, aborted };

    /// Builds the back window, publishing after the first new cover; later misses wait for the next pass.
    fn buildRangePass(self: *ArtWorker, phase: ArtPhase, radius: usize) PassResult {
        const front_idx = self.newest_ready.load(.acquire);
        const back_idx: u8 = if (front_idx == 0) 1 else 0;
        const front = self.windowPtr(front_idx);
        if (phase == .selected) {
            self.resetWindow(back_idx);
        } else {
            self.art_frame_mutex.lockUncancelable(self.io);
            self.resetWindow(back_idx);
            self.art_frame_mutex.unlock(self.io);
        }
        const back = self.windowPtr(back_idx);
        var hit_slots: [art_mod.CACHE_SIZE]?usize = std.mem.zeroes([art_mod.CACHE_SIZE]?usize);
        var next_free: usize = 0;
        var phase_valid = false;
        var decoded = false;
        var changed = false;

        for (&self.request.art.entries) |*req| {
            if (!req.valid) continue;
            if (!decoded and self.shouldAbort()) {
                self.resetWindow(back_idx);
                return .aborted;
            }
            const phase_include = self.includes(req, phase, radius);
            const found_slot = self.findSlotByPath(front_idx, reqPath(req));
            if (!phase_include and found_slot == null) continue;
            phase_valid = true;
            const loading_enabled = self.art_loading_enabled.load(.acquire) or
                (self.request.art.selected_only and phase == .selected and req.rom_index == self.request.art.selected);
            const reusable = self.findReusableSlot(front_idx, req);
            // After a decode, only carry resident front entries so the publish never hides covers.
            if (reusable != null or (decoded and found_slot != null)) {
                const hit_slot = reusable orelse found_slot.?;
                back.cloneEntry(&back.entries[next_free], &front.entries[hit_slot]);
                back.entries[next_free].rom_index = req.rom_index;
                self.win_paths[back_idx][next_free] = self.win_paths[front_idx][hit_slot];
                self.win_path_valid[back_idx][next_free] = true;
                hit_slots[next_free] = hit_slot;
                next_free += 1;
                continue;
            }
            if (decoded) continue;
            changed = true;
            if (found_slot != null and front.entries[found_slot.?].status == .missing) {
                self.installUnavailable(back, &back.entries[next_free], req, .missing);
            } else if (!loading_enabled) {
                self.installUnavailable(back, &back.entries[next_free], req, .deferred);
            } else {
                back.loadArt(&back.entries[next_free], req.rom_index, reqPath(req));
                if (back.entries[next_free].source == null) {
                    self.installUnavailable(back, &back.entries[next_free], req, .missing);
                } else {
                    decoded = true;
                    if (builtin.is_test) {
                        if (self.test_after_decode) |hook| hook(self);
                    }
                }
            }
            self.win_paths[back_idx][next_free] = req.path;
            self.win_path_valid[back_idx][next_free] = true;
            next_free += 1;
        }

        if (decoded) {
            self.publishBack(front_idx, back_idx, hit_slots[0..next_free]);
            return .decoded;
        }
        if (!phase_valid or (!changed and self.win_identity[front_idx].eql(self.request.art.identity) and
            next_free == self.validSlotCount(front_idx)))
        {
            self.resetWindow(back_idx);
            return .done;
        }
        if (self.pending.load(.acquire) >= 0) {
            self.resetWindow(back_idx);
            return .aborted;
        }
        self.publishBack(front_idx, back_idx, hit_slots[0..next_free]);
        return .done;
    }

    /// Hands reused front sources to the back window and publishes it under the frame lock.
    fn publishBack(self: *ArtWorker, front_idx: u8, back_idx: u8, hit_slots: []const ?usize) void {
        self.art_frame_mutex.lockUncancelable(self.io);
        defer self.art_frame_mutex.unlock(self.io);
        const front = self.windowPtr(front_idx);
        for (hit_slots) |maybe_slot| {
            const hit_slot = maybe_slot orelse continue;
            self.win_path_valid[front_idx][hit_slot] = false;
            if (front.entries[hit_slot].source) |source| source.release();
            front.entries[hit_slot] = std.mem.zeroes(art_mod.ArtEntry);
        }
        self.win_identity[back_idx] = self.request.art.identity;
        self.newest_ready.store(back_idx, .release);
        _ = self.publish_count.fetchAdd(1, .monotonic);
        if (self.first_publish_ns == null) self.first_publish_ns = art_mod.monotonicNs();
    }

    fn validSlotCount(self: *const ArtWorker, win_idx: u8) usize {
        var count: usize = 0;
        for (self.win_path_valid[win_idx]) |valid| count += @intFromBool(valid);
        return count;
    }

    fn resetWindow(self: *ArtWorker, idx: u8) void {
        const win = if (idx == 0) &self.win0 else &self.win1;
        win.freeOwned(&self.win_path_valid[idx]);
        self.win_paths[idx] = std.mem.zeroes([art_mod.CACHE_SIZE][512:0]u8);
        self.win_path_valid[idx] = std.mem.zeroes([art_mod.CACHE_SIZE]bool);
    }

    fn installUnavailable(
        self: *ArtWorker,
        cache: *art_mod.ArtCache,
        entry: *art_mod.ArtEntry,
        req: *const ArtSlotReq,
        status: art_mod.ArtStatus,
    ) void {
        _ = self;
        cache.installUnavailable(
            entry,
            req.rom_index,
            reqPath(req),
            status,
        );
    }

    fn reqPath(req: *const ArtSlotReq) []const u8 {
        return std.mem.sliceTo(&req.path, 0);
    }

    fn findSlotByPath(self: *ArtWorker, win_idx: u8, path: []const u8) ?usize {
        for (0..art_mod.CACHE_SIZE) |slot| {
            if (!self.win_path_valid[win_idx][slot]) continue;
            const stored = std.mem.sliceTo(&self.win_paths[win_idx][slot], 0);
            if (std.mem.eql(u8, stored, path)) return slot;
        }
        return null;
    }

    fn findReusableSlot(self: *ArtWorker, win_idx: u8, req: *const ArtSlotReq) ?usize {
        const path_slot = self.findSlotByPath(win_idx, reqPath(req)) orelse return null;
        const entry = &self.windowPtr(win_idx).entries[path_slot];
        if (entry.source != null) return path_slot;
        if (entry.status == .missing) return path_slot;
        if (entry.status == .deferred and !self.art_loading_enabled.load(.acquire)) return path_slot;
        return null;
    }

    fn window(self: *const ArtWorker, idx: u8) *const art_mod.ArtCache {
        return if (idx == 0) &self.win0 else &self.win1;
    }

    fn windowPtr(self: *ArtWorker, idx: u8) *art_mod.ArtCache {
        return if (idx == 0) &self.win0 else &self.win1;
    }
};

/// Provides the launcher-wide artwork worker singleton.
pub var art_worker: ArtWorker = .{};

const red_bgra = [4]u8{ 0, 0, 255, 255 };
const blue_bgra = [4]u8{ 255, 0, 0, 255 };

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const art_mod = ModuleTestOwner.art_mod;
    /// Provides the original worker operation for regression tests.
    pub const processRequest = ModuleTestOwner.ArtWorker.processRequest;
    /// Provides the original worker operation for regression tests.
    pub const processArtPhase = ModuleTestOwner.ArtWorker.processArtPhase;
    /// Exposes the locked request hand-off to regression tests.
    pub const takeRequest = ModuleTestOwner.ArtWorker.takeRequest;
    /// Exposes the interrupted-request re-queue step to regression tests.
    pub const requeue = ModuleTestOwner.ArtWorker.requeue;
} else struct {};
