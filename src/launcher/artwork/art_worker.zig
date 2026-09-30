//! Coordinates asynchronous artwork loading.

const std = @import("std");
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

    allocator: std.mem.Allocator = undefined,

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
                std.Io.sleep(self.io, RESUME_RETRY_DURATION, .awake) catch {};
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
        const i = self.post_index;
        self.ring[i] = req;
        self.mutex.lockUncancelable(self.io);
        self.pending.store(@intCast(i), .release);
        self.mutex.unlock(self.io);
        self.cond.signal(self.io);
        self.post_index = (i + 1) % 3;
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

    /// Returns the published artwork cache.
    pub fn frontWindow(self: *const ArtWorker) *const art_mod.ArtCache {
        const idx = self.newest_ready.load(.acquire);
        return if (idx == 0) &self.win0 else &self.win1;
    }

    /// Returns the identity published with the current artwork window.
    pub fn frontArtIdentity(self: *const ArtWorker) ArtIdentity {
        const idx = self.newest_ready.load(.acquire);
        return self.win_identity[idx];
    }

    fn loop(self: *ArtWorker) void {
        while (self.running.load(.acquire)) {
            const req = self.pending.swap(-1, .acquire);
            if (req >= 0) {
                self.request = self.ring[@intCast(req)];
                self.processRequest();
                continue;
            }
            self.mutex.lockUncancelable(self.io);
            const req2 = self.pending.swap(-1, .acquire);
            if (req2 >= 0) {
                self.mutex.unlock(self.io);
                self.request = self.ring[@intCast(req2)];
                self.processRequest();
            } else if (self.running.load(.acquire)) {
                self.cond.waitUncancelable(self.io, &self.mutex);
                self.mutex.unlock(self.io);
            } else {
                self.mutex.unlock(self.io);
            }
        }
    }

    fn processRequest(self: *ArtWorker) void {
        self.processArtRequest();
    }

    fn processArtRequest(self: *ArtWorker) void {
        const t0 = art_mod.monotonicNs();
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
        const ms = @divTrunc(art_mod.monotonicNs() - t0, 1_000_000);
        var lb: [128]u8 = undefined;
        const lm = std.fmt.bufPrint(&lb, "art cache: selected={d} decodes={d} ms={d}", .{ self.request.art.selected, decodes, ms }) catch "art cache: stats";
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

    fn processArtRange(self: *ArtWorker, phase: ArtPhase, radius: usize) bool {
        if (self.pending.load(.acquire) >= 0) return false;

        const front_idx = self.newest_ready.load(.acquire);
        const back_idx: u8 = if (front_idx == 0) 1 else 0;
        const front = self.windowPtr(front_idx);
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

        for (&self.request.art.entries) |*req| {
            if (!req.valid) continue;
            if (self.pending.load(.acquire) >= 0) {
                self.resetWindow(back_idx);
                return false;
            }
            const phase_include = self.includes(req, phase, radius);
            const include = phase_include or self.findSlotByPath(front_idx, reqPath(req)) != null;
            if (!include) continue;
            phase_valid = true;
            const found_slot = self.findSlotByPath(front_idx, reqPath(req));
            const loading_enabled = self.art_loading_enabled.load(.acquire) or
                (self.request.art.selected_only and phase == .selected and req.rom_index == self.request.art.selected);
            if (self.findReusableSlot(front_idx, req)) |hit_slot| {
                back.cloneEntry(&back.entries[next_free], &front.entries[hit_slot]);
                back.entries[next_free].rom_index = req.rom_index;
                self.win_paths[back_idx][next_free] = self.win_paths[front_idx][hit_slot];
                self.win_path_valid[back_idx][next_free] = true;
                hit_slots[next_free] = hit_slot;
            } else if (found_slot) |hit_slot| {
                const existing = &front.entries[hit_slot];
                if (existing.status == .missing) {
                    self.installUnavailable(back, &back.entries[next_free], req, .missing);
                } else if (!loading_enabled) {
                    self.installUnavailable(back, &back.entries[next_free], req, .deferred);
                } else {
                    back.loadArt(&back.entries[next_free], req.rom_index, reqPath(req));
                    if (back.entries[next_free].source == null) {
                        self.installUnavailable(back, &back.entries[next_free], req, .missing);
                    }
                }
                self.win_paths[back_idx][next_free] = req.path;
                self.win_path_valid[back_idx][next_free] = true;
            } else {
                if (!loading_enabled) {
                    self.installUnavailable(back, &back.entries[next_free], req, .deferred);
                } else {
                    back.loadArt(&back.entries[next_free], req.rom_index, reqPath(req));
                    if (back.entries[next_free].source == null) {
                        self.installUnavailable(back, &back.entries[next_free], req, .missing);
                    }
                }
                self.win_paths[back_idx][next_free] = req.path;
                self.win_path_valid[back_idx][next_free] = true;
            }
            next_free += 1;
        }

        if (!phase_valid) {
            self.resetWindow(back_idx);
            return true;
        }
        if (self.pending.load(.acquire) >= 0) {
            self.resetWindow(back_idx);
            return false;
        }
        self.art_frame_mutex.lockUncancelable(self.io);
        defer self.art_frame_mutex.unlock(self.io);

        if (self.pending.load(.acquire) >= 0) {
            self.resetWindow(back_idx);
            return false;
        }

        for (0..next_free) |slot| {
            if (hit_slots[slot]) |hit_slot| {
                self.win_path_valid[back_idx][slot] = true;
                self.win_path_valid[front_idx][hit_slot] = false;
                if (front.entries[hit_slot].source) |source| source.release();
                front.entries[hit_slot] = std.mem.zeroes(art_mod.ArtEntry);
            }
        }
        self.win_identity[back_idx] = self.request.art.identity;
        self.newest_ready.store(back_idx, .release);
        return true;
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

const testing = std.testing;
const fixture_png = @embedFile("testdata/art_fixture_quad.png");

const TestRom = struct { file_path: []const u8 };

fn writeArtFixture(tmp: *std.testing.TmpDir, names: []const []const u8, missing_art: []const usize) !void {
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms");
    for (names, 0..) |nm, i| {
        const gb_path = try std.fmt.allocPrint(std.testing.allocator, "Roms/{s}", .{nm});
        defer std.testing.allocator.free(gb_path);
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = gb_path, .data = "x" });

        var has_art = true;
        for (missing_art) |m| {
            if (m == i) has_art = false;
        }
        if (has_art) {
            const png_name = try std.fmt.allocPrint(std.testing.allocator, "Roms/{s}.png", .{nm[0 .. nm.len - 3]});
            defer std.testing.allocator.free(png_name);
            try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = png_name, .data = fixture_png });
        }
    }
}

fn makeRoms(tmp: *std.testing.TmpDir, names: []const []const u8) !struct { roms: []TestRom, paths: [][]const u8 } {
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const paths = try std.testing.allocator.alloc([]const u8, names.len);
    errdefer std.testing.allocator.free(paths);
    const roms = try std.testing.allocator.alloc(TestRom, names.len);
    errdefer std.testing.allocator.free(roms);
    for (names, 0..) |nm, i| {
        paths[i] = try std.fmt.allocPrint(std.testing.allocator, "{s}/Roms/{s}", .{ abs_buf[0..n], nm });
        roms[i] = .{ .file_path = paths[i] };
    }
    return .{ .roms = roms, .paths = paths };
}

fn makeWindowRequest(selected: usize, roms: []const TestRom) Request {
    return makeWindowRequestRadius(selected, roms, 3);
}

fn makeWindowRequestRadius(selected: usize, roms: []const TestRom, radius: usize) Request {
    var req = Request{
        .art = .{
            .selected = selected,
            .entries = std.mem.zeroes([art_mod.CACHE_SIZE]ArtSlotReq),
        },
    };
    const start: usize = if (selected >= radius) selected - radius else 0;
    const end: usize = @min(selected + radius + 1, roms.len);
    var slot: usize = 0;
    var idx = start;
    while (idx < end and slot < art_mod.CACHE_SIZE) : (idx += 1) {
        const fp = roms[idx].file_path;
        const n = @min(fp.len, 511);
        @memcpy(req.art.entries[slot].path[0..n], fp[0..n]);
        req.art.entries[slot].path[n] = 0;
        req.art.entries[slot].rom_index = idx;
        req.art.entries[slot].valid = true;
        slot += 1;
    }
    return req;
}

fn initWorker(worker: *ArtWorker) void {
    worker.* = ArtWorker{};
    worker.io = std.testing.io;
    worker.win0 = art_mod.ArtCache.init(std.testing.allocator);
    worker.win1 = art_mod.ArtCache.init(std.testing.allocator);
    worker.win_paths = std.mem.zeroes([2][art_mod.CACHE_SIZE][512:0]u8);
    worker.win_path_valid = std.mem.zeroes([2][art_mod.CACHE_SIZE]bool);
    worker.started = true;
}

test "art targets and byte budgets follow largest offered UI scale" {
    const flip = art_mod.targetForScale(2);
    const brick = art_mod.targetForScale(3);
    try testing.expectEqual(@as(u32, 240), flip.width);
    try testing.expectEqual(@as(u32, 360), flip.height);
    try testing.expectEqual(@as(u32, 360), brick.width);
    try testing.expectEqual(@as(u32, 540), brick.height);
    try testing.expectEqual(@as(usize, 345_600), flip.bytes_per_source);
    try testing.expectEqual(@as(usize, 777_600), brick.bytes_per_source);
    try testing.expectEqual(flip.bytes_per_source * art_mod.CACHE_SIZE, flip.window_budget);
    try testing.expectEqual(brick.bytes_per_source * art_mod.CACHE_SIZE, brick.window_budget);
}

test "art worker reuses sliding windows at Flip and Brick decode targets" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    for ([_]u8{ 2, 3 }) |scale| {
        var worker = ArtWorker{ .max_ui_scale = scale };
        worker.io = std.testing.io;
        worker.win0 = art_mod.ArtCache.initForScale(std.testing.allocator, scale);
        worker.win1 = art_mod.ArtCache.initForScale(std.testing.allocator, scale);
        worker.win_paths = std.mem.zeroes([2][art_mod.CACHE_SIZE][512:0]u8);
        worker.started = true;
        defer worker.stop();
        worker.post(makeWindowRequest(3, fixture.roms));
        processPosted(&worker);
        try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
        const source = worker.frontWindow().getSource(3, fixture.paths[3]).?;
        try testing.expectEqual(art_mod.targetForScale(scale).width, source.width);
        try testing.expectEqual(art_mod.targetForScale(scale).height, source.height);
        try testing.expectEqual(art_mod.targetForScale(scale).bytes_per_source, source.byte_len);
        worker.post(makeWindowRequest(4, fixture.roms));
        processPosted(&worker);
        try testing.expectEqual(@as(u32, 8), totalDecodes(&worker));
        try testing.expect(source == worker.frontWindow().getSource(3, fixture.paths[3]).?);
    }
}

fn processPosted(worker: *ArtWorker) void {
    const idx = worker.pending.load(.acquire);
    worker.pending.store(-1, .release);
    worker.request = worker.ring[@intCast(idx)];
    worker.processRequest();
}

fn totalDecodes(worker: *const ArtWorker) u32 {
    return worker.win0.decode_count.load(.monotonic) +% worker.win1.decode_count.load(.monotonic);
}

fn waitForFlip(worker: *ArtWorker, timeout_ns: i64) bool {
    const front_before = worker.newest_ready.load(.acquire);
    const deadline = art_mod.monotonicNs() + timeout_ns;
    while (art_mod.monotonicNs() < deadline) {
        if (worker.newest_ready.load(.acquire) != front_before) return true;
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
    }
    return false;
}

fn waitForDecodes(worker: *const ArtWorker, expected: u32, timeout_ns: i64) bool {
    const deadline = art_mod.monotonicNs() + timeout_ns;
    while (art_mod.monotonicNs() < deadline) {
        if (totalDecodes(worker) >= expected) return true;
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
    }
    return false;
}

fn waitForArtSelection(worker: *const ArtWorker, selected: usize, timeout_ns: i64) bool {
    const deadline = art_mod.monotonicNs() + timeout_ns;
    while (art_mod.monotonicNs() < deadline) {
        if (worker.frontArtIdentity().selected == selected) return true;
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
    }
    return false;
}

test "art worker: seed fills all available artwork slots and flips" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
}

test "art worker: seed fills the seven-image artwork window" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(3, fixture.roms));
    processPosted(&worker);

    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
    for (fixture.paths, 0..) |path, index| {
        try testing.expect(worker.frontWindow().getPixels(index, path) != null);
    }
}

test "art worker: selected artwork publishes before neighboring misses" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.request = makeWindowRequest(1, fixture.roms);
    worker.pending.store(-1, .release);
    _ = worker.processArtPhase(.selected);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(1, fixture.paths[1]) != null);
    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) == null);
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) == null);
}

test "art worker: neighbor phases preserve selected artwork in order" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.request = makeWindowRequest(1, fixture.roms);
    worker.pending.store(-1, .release);
    _ = worker.processArtPhase(.selected);
    const selected = worker.frontWindow().getPixels(1, fixture.paths[1]) orelse return error.TestUnexpectedResult;
    _ = worker.processArtPhase(.preceding);
    try testing.expectEqual(@as(u32, 2), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) != null);
    try testing.expectEqualSlices(u8, selected, worker.frontWindow().getPixels(1, fixture.paths[1]).?);
    _ = worker.processArtPhase(.following);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) != null);
    try testing.expectEqualSlices(u8, selected, worker.frontWindow().getPixels(1, fixture.paths[1]).?);
}

test "art worker: pending request stops stale neighbor publication" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.request = makeWindowRequest(1, fixture.roms);
    worker.pending.store(-1, .release);
    _ = worker.processArtPhase(.selected);
    const before = worker.newest_ready.load(.acquire);
    worker.request = makeWindowRequest(2, fixture.roms);
    worker.pending.store(0, .release);
    try testing.expect(!worker.processArtPhase(.preceding));
    try testing.expectEqual(before, worker.newest_ready.load(.acquire));
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
}

test "art worker: single-step slide decodes exactly one new entry" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(3, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
    worker.post(makeWindowRequest(4, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 8), totalDecodes(&worker));
}

test "art worker: resident slide decodes zero and does not flip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    const before = worker.newest_ready.load(.acquire);
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    try testing.expectEqual(before, worker.newest_ready.load(.acquire));
}

test "art worker: empty ROM list is a no-op" {
    const empty: [0]TestRom = .{};
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, &empty));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 0), totalDecodes(&worker));
    try testing.expectEqual(@as(u8, 0), worker.newest_ready.load(.acquire));
}

test "art worker: single-ROM list loads exactly once" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{"A.gb"};
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
}

test "art worker: all slots load at SEL 240x360 (relocated T6)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    const front = worker.frontWindow();
    const dims_1 = front.getDimensions(1);
    const dims_2 = front.getDimensions(2);
    const dims_3 = front.getDimensions(3);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_W), dims_1.w);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_H), dims_1.h);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_W), dims_2.w);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_H), dims_2.h);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_W), dims_3.w);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_H), dims_3.h);
}

test "art worker: bilinear 180-degree rotation carries quadrant colors (relocated T7)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{"A.gb"};
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    const pix = worker.frontWindow().getPixels(0, fixture.paths[0]) orelse return error.TestUnexpectedResult;

    const white = [4]u8{ 255, 255, 255, 255 };
    const blue = [4]u8{ 255, 0, 0, 255 };
    const green = [4]u8{ 0, 255, 0, 255 };
    const red = [4]u8{ 0, 0, 255, 255 };

    try testing.expectEqualSlices(u8, &white, pix[0..4]);
    try testing.expectEqualSlices(u8, &blue, pix[(0 * art_mod.CARD_SEL_W + (art_mod.CARD_SEL_W - 1)) * 4 ..][0..4]);
    try testing.expectEqualSlices(u8, &green, pix[((art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W + 0) * 4 ..][0..4]);
    try testing.expectEqualSlices(u8, &red, pix[((art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W + (art_mod.CARD_SEL_W - 1)) * 4 ..][0..4]);
}

test "art worker: jump slide decodes exactly the new window" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(4, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
}

test "art worker: negative entry stays resident across slides (T5 semantics)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{1});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(3, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
}

test "art worker: path dedupe — cross-list requests never serve wrong pixels" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb", "I.gb", "J.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
    worker.post(makeWindowRequest(8, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 10), totalDecodes(&worker));

    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) == null);
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 15), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) != null);
}

test "art worker: publish-on-settle flips exactly once per changed request" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
}

test "art worker: decode_count counts every attempt including negative ones" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb", "I.gb", "J.gb" };
    try writeArtFixture(&tmp, &names, &.{1});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(9, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 8), totalDecodes(&worker));
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 12), totalDecodes(&worker));
}

test "art worker: real-thread post -> decode -> flip -> park -> resume -> stop" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    defer worker.stop();
    try testing.expect(worker.start(std.testing.allocator, std.testing.io));

    worker.post(makeWindowRequest(2, fixture.roms));
    try testing.expect(waitForFlip(&worker, 2 * std.time.ns_per_s));
    try testing.expect(waitForDecodes(&worker, 5, 2 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));

    worker.park();
    try testing.expect(worker.thread == null);
    worker.post(makeWindowRequest(3, fixture.roms));
    try testing.expect(!waitForFlip(&worker, 250 * std.time.ns_per_ms));

    try testing.expect(worker.@"resume"());
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
    var resumed = makeWindowRequest(3, fixture.roms);
    resumed.art.identity.selected = 3;
    worker.post(resumed);
    try testing.expect(waitForArtSelection(&worker, 3, 2 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
}

test "art worker: frame lease keeps prior cache readable during publication" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    defer worker.stop();
    initWorker(&worker);
    worker.request = makeWindowRequest(2, fixture.roms);
    worker.processRequest();

    const RequestThread = struct {
        worker: *ArtWorker,
        request: Request,

        fn run(ctx: *@This()) void {
            ctx.worker.request = ctx.request;
            ctx.worker.processRequest();
        }
    };
    var request_thread: ?std.Thread = null;
    defer {
        if (request_thread) |thread| thread.join();
    }

    const before = worker.newest_ready.load(.acquire);
    {
        const snapshot = worker.beginArtFrame();
        defer worker.endArtFrame();
        try testing.expect(snapshot.cache.getPixels(1, fixture.paths[1]) != null);

        var request_context = RequestThread{ .worker = &worker, .request = makeWindowRequest(4, fixture.roms) };
        request_thread = try std.Thread.spawn(.{}, RequestThread.run, .{&request_context});
        try testing.expect(waitForDecodes(&worker, 4, 2 * std.time.ns_per_s));
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(10), .awake) catch {};

        try testing.expectEqual(before, worker.newest_ready.load(.acquire));
        try testing.expect(snapshot.cache.getPixels(1, fixture.paths[1]) != null);
    }
    if (request_thread) |thread| {
        thread.join();
        request_thread = null;
    }
    try testing.expect(worker.frontWindow().getPixels(4, fixture.paths[4]) != null);
}

test "art worker: park twice and resume do not double-spawn" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    defer worker.stop();
    try testing.expect(worker.start(std.testing.allocator, std.testing.io));

    worker.park();
    worker.park();
    try testing.expect(worker.thread == null);

    try testing.expect(worker.@"resume"());
    try testing.expect(worker.@"resume"());
    worker.post(makeWindowRequest(2, fixture.roms));
    try testing.expect(waitForFlip(&worker, 2 * std.time.ns_per_s));
    worker.park();

    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
}

const red_bgra = [4]u8{ 0, 0, 255, 255 };
const blue_bgra = [4]u8{ 255, 0, 0, 255 };

test "art worker: cache-hit publication advances identity without replacing pixels" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    var first = makeWindowRequest(1, fixture.roms);
    first.art.identity = .{ .request_id = 10, .caller_id = 20, .selected = 1, .neighborhood_id = 30 };
    worker.post(first);
    processPosted(&worker);
    const old_identity = worker.frontArtIdentity();

    var repeat = makeWindowRequest(1, fixture.roms);
    repeat.art.identity = .{ .request_id = 11, .caller_id = 20, .selected = 1, .neighborhood_id = 30 };
    worker.post(repeat);
    processPosted(&worker);
    try testing.expect(!old_identity.eql(worker.frontArtIdentity()));
    try testing.expectEqual(@as(u64, 11), worker.frontArtIdentity().request_id);
    try testing.expect(worker.frontWindow().getPixels(1, fixture.paths[1]) != null);
}

test "art worker: resident final slide publishes its selection identity" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    var first = makeWindowRequest(1, fixture.roms);
    first.art.identity = .{ .request_id = 20, .caller_id = 30, .selected = 1, .neighborhood_id = 40 };
    worker.post(first);
    processPosted(&worker);
    const decode_count = totalDecodes(&worker);

    var final = makeWindowRequest(2, fixture.roms);
    final.art.identity = .{ .request_id = 21, .caller_id = 30, .selected = 2, .neighborhood_id = 41 };
    worker.post(final);
    processPosted(&worker);

    try testing.expectEqual(decode_count, totalDecodes(&worker));
    try testing.expectEqual(@as(usize, 2), worker.frontArtIdentity().selected);
    try testing.expectEqual(@as(u64, 41), worker.frontArtIdentity().neighborhood_id);
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) != null);
}

test "art worker: disabled loading defers cache misses until re-enabled" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    const decode_count = totalDecodes(&worker);

    worker.post(makeWindowRequest(2, fixture.roms));
    worker.setArtLoadingEnabled(false);
    processPosted(&worker);
    try testing.expectEqual(decode_count, totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(5, fixture.paths[5]) == null);

    worker.setArtLoadingEnabled(true);
    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(decode_count + 1, totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(5, fixture.paths[5]) != null);
}

test "art worker: rapid request decodes selected cover but defers neighbors" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.setArtLoadingEnabled(false);

    var request = makeWindowRequest(2, fixture.roms);
    request.art.selected_only = true;
    worker.post(request);
    processPosted(&worker);

    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) != null);
    try testing.expect(worker.frontWindow().getPixels(1, fixture.paths[1]) == null);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
}

test "art worker: disabled loading publishes cache-only identity updates" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    var first = makeWindowRequest(1, fixture.roms);
    first.art.identity = .{ .request_id = 1, .caller_id = 2, .selected = 1, .neighborhood_id = 3 };
    worker.post(first);
    processPosted(&worker);
    const decodes = totalDecodes(&worker);

    worker.setArtLoadingEnabled(false);
    var repeat = makeWindowRequest(1, fixture.roms);
    repeat.art.identity = .{ .request_id = 4, .caller_id = 2, .selected = 1, .neighborhood_id = 3 };
    worker.post(repeat);
    processPosted(&worker);

    try testing.expectEqual(decodes, totalDecodes(&worker));
    try testing.expectEqual(@as(u64, 4), worker.frontArtIdentity().request_id);
}

test "art worker records missing artwork without creating a cover source" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{"Missing.gb"};
    try writeArtFixture(&tmp, &names, &.{0});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);

    const entry = worker.frontWindow().entries[0];
    try testing.expectEqual(art_mod.ArtStatus.missing, entry.status);
    try testing.expect(entry.source == null);
}

test "art worker: preloads twelve covers either side and reuses a sliding window" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var names: [27][]const u8 = undefined;
    var name_buffers: [27][16]u8 = undefined;
    for (&names, &name_buffers, 0..) |*name, *buffer, index| {
        name.* = try std.fmt.bufPrint(buffer, "cover-{d}.gb", .{index});
    }
    try writeArtFixture(&tmp, &names, &.{0});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequestRadius(12, fixture.roms, 12));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 25), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().isResolved(0, fixture.paths[0]));
    for (1..25) |index| {
        try testing.expect(worker.frontWindow().getPixels(index, fixture.paths[index]) != null);
    }
    const retained = worker.frontWindow().getSource(20, fixture.paths[20]).?;
    worker.post(makeWindowRequestRadius(13, fixture.roms, 12));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 26), totalDecodes(&worker));
    try testing.expect(retained == worker.frontWindow().getSource(20, fixture.paths[20]).?);
}

test "art worker: visible neighbors publish before distant prefetch" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb", "I.gb", "J.gb", "K.gb", "L.gb", "M.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.request = makeWindowRequestRadius(6, fixture.roms, 12);
    try testing.expect(worker.processArtPhase(.selected));
    try testing.expect(worker.processArtPhase(.preceding));
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(3, fixture.paths[3]) != null);
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) == null);
    try testing.expect(worker.processArtPhase(.following));
    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(9, fixture.paths[9]) != null);
    try testing.expect(worker.frontWindow().getPixels(10, fixture.paths[10]) == null);
}

test "art worker: reordered lists reuse sources and missing artwork at their new indices" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{0});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    const source = worker.frontWindow().getSource(2, fixture.paths[2]).?;
    const reordered = [_]TestRom{ fixture.roms[2], fixture.roms[1], fixture.roms[0] };
    var request = makeWindowRequest(1, &reordered);
    request.art.identity.request_id = 2;
    worker.post(request);
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    const reused = worker.frontWindow().getSource(0, fixture.paths[2]) orelse return error.TestUnexpectedResult;
    try testing.expect(source == reused);
    try testing.expect(worker.frontWindow().isResolved(2, fixture.paths[0]));
}
