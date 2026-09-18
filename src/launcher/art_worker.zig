//! Coordinates asynchronous artwork and foreground screenshot-card loading.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const art_mod = @import("art");
const screenshot_cache_mod = @import("screenshot_cache");
const log = @import("log");

const CPU_PIN: usize = 1;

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

/// Describes one screenshot slot request.
pub const SsSlotReq = struct {
    slot_index: usize,
    slot_number: u8,
    is_occupied: bool,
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

/// Reuses the screenshot cache identity contract.
pub const ScreenshotIdentity = screenshot_cache_mod.ScreenshotIdentity;

/// Selects artwork or screenshot work.
pub const Request = union(enum) {
    art: struct {
        selected: usize,
        entries: [art_mod.CACHE_SIZE]ArtSlotReq,
        identity: ArtIdentity = .{},
    },
    screenshot: struct {
        caller_tag: [128]u8,
        tag_len: u8,
        caller_stem: [256]u8,
        stem_len: u16,
        selected_slot: usize,
        slots: [3]SsSlotReq,

        save_generation: u32,
        identity: ScreenshotIdentity = .{},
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

    ss_win0: screenshot_cache_mod.ScreenshotCache = undefined,
    ss_win1: screenshot_cache_mod.ScreenshotCache = undefined,

    ss_newest_ready: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),
    published_ss_request_id: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    ss_caller_valid: bool = false,
    ss_caller_tag: [128]u8 = undefined,
    ss_caller_tag_len: u8 = 0,
    ss_caller_stem: [256]u8 = undefined,
    ss_caller_stem_len: u16 = 0,

    ss_last_generation: u32 = 0,

    ss_decodes: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    win_paths: [2][art_mod.CACHE_SIZE][512:0]u8 = undefined,
    win_path_valid: [2][art_mod.CACHE_SIZE]bool = std.mem.zeroes([2][art_mod.CACHE_SIZE]bool),

    retired_art: [2][art_mod.CACHE_SIZE]?[]u8 = std.mem.zeroes([2][art_mod.CACHE_SIZE]?[]u8),

    retired_ss: [2][screenshot_cache_mod.CACHE_SIZE]?[]u8 = .{ .{ null, null, null }, .{ null, null, null } },

    ss_win_valid: [2][3]bool = .{ .{ false, false, false }, .{ false, false, false } },

    request: Request = undefined,

    post_index: u8 = 0,

    allocator: std.mem.Allocator = undefined,

    started: bool = false,

    /// Starts worker; false means spawning failed.
    pub fn start(self: *ArtWorker, allocator: std.mem.Allocator, io: std.Io) bool {
        self.io = io;
        self.pending.store(-1, .release);
        if (!self.started) {
            self.allocator = allocator;
            self.win0 = art_mod.ArtCache.init(allocator);
            self.win1 = art_mod.ArtCache.init(allocator);
            self.ss_win0 = screenshot_cache_mod.ScreenshotCache.init(allocator);
            self.ss_win1 = screenshot_cache_mod.ScreenshotCache.init(allocator);
            self.win_paths = std.mem.zeroes([2][art_mod.CACHE_SIZE][512:0]u8);
            self.win_path_valid = std.mem.zeroes([2][art_mod.CACHE_SIZE]bool);
            self.started = true;
        }
        self.newest_ready.store(0, .release);
        self.ss_newest_ready.store(0, .release);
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
        const art_front = self.newest_ready.load(.acquire);
        const ss_front = self.ss_newest_ready.load(.acquire);
        var attempt: usize = 0;
        while (attempt < RESUME_ATTEMPTS) : (attempt += 1) {
            if (self.start(self.allocator, self.io)) {
                self.newest_ready.store(art_front, .release);
                self.ss_newest_ready.store(ss_front, .release);
                return true;
            }
            if (attempt + 1 < RESUME_ATTEMPTS) {
                std.Io.sleep(self.io, RESUME_RETRY_DURATION, .awake) catch {};
            }
        }
        self.newest_ready.store(art_front, .release);
        self.ss_newest_ready.store(ss_front, .release);
        return false;
    }

    /// Stops worker and releases cache ownership.
    pub fn stop(self: *ArtWorker) void {
        self.park();
        self.win0.freeOwned(&self.win_path_valid[0]);
        self.win1.freeOwned(&self.win_path_valid[1]);
        self.ss_win0.freeOwned(&self.ss_win_valid[0]);
        self.ss_win1.freeOwned(&self.ss_win_valid[1]);
        self.freeRetired();
        self.started = false;
    }

    fn freeRetired(self: *ArtWorker) void {
        for (0..2) |win| {
            const alloc = if (win == 0) self.win0.allocator else self.win1.allocator;
            for (&self.retired_art[win]) |*sl| {
                if (sl.*) |pix| alloc.free(pix);
                sl.* = null;
            }
            const ss_alloc = if (win == 0) self.ss_win0.allocator else self.ss_win1.allocator;
            for (&self.retired_ss[win]) |*sl| {
                if (sl.*) |pix| ss_alloc.free(pix);
                sl.* = null;
            }
        }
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

    /// Returns the published screenshot cache.
    pub fn screenshotFrontWindow(self: *const ArtWorker) *const screenshot_cache_mod.ScreenshotCache {
        const idx = self.ss_newest_ready.load(.acquire);
        return if (idx == 0) &self.ss_win0 else &self.ss_win1;
    }

    /// Returns the identity published with the current artwork window.
    pub fn frontArtIdentity(self: *const ArtWorker) ArtIdentity {
        const idx = self.newest_ready.load(.acquire);
        return self.win_identity[idx];
    }

    /// Returns the identity published with the current screenshot window.
    pub fn frontScreenshotIdentity(self: *const ArtWorker) ScreenshotIdentity {
        const idx = self.ss_newest_ready.load(.acquire);
        var identity = self.ssWindow(idx).identity;
        identity.request_id = self.published_ss_request_id.load(.acquire);
        return identity;
    }

    /// Returns pixels for a published slot.
    pub fn getScreenshotPixels(slot_idx: usize) ?[]const u8 {
        return art_worker.screenshotFrontWindow().getPixels(slot_idx);
    }

    fn pinThreadToCpu(cpu: usize) void {
        var set: linux.cpu_set_t = [_]usize{0} ** (linux.CPU_SETSIZE / @sizeOf(usize));
        set[cpu / @bitSizeOf(usize)] = @as(usize, 1) << @intCast(cpu % @bitSizeOf(usize));
        linux.sched_setaffinity(0, &set) catch {};
    }

    fn loop(self: *ArtWorker) void {
        if (comptime builtin.os.tag == .linux) {
            pinThreadToCpu(CPU_PIN);
        }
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
        switch (self.request) {
            .art => self.processArtRequest(),
            .screenshot => self.processScreenshotRequest(),
        }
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
            if (self.findSlotByPath(front_idx, reqPath(req)) == null) misses += 1;
        }

        const front_idx = self.newest_ready.load(.acquire);
        const identity_changed = !self.win_identity[front_idx].eql(self.request.art.identity);
        if (any_valid and misses > 0 and !self.art_loading_enabled.load(.acquire)) return;

        if (any_valid and (misses > 0 or identity_changed)) {
            inline for (.{ ArtPhase.selected, ArtPhase.preceding, ArtPhase.following }) |phase| {
                if (self.pending.load(.acquire) >= 0) return;
                if (!self.processArtPhase(phase)) return;
            }
        }

        const decodes = (self.win0.decode_count.load(.monotonic) +% self.win1.decode_count.load(.monotonic)) -% before;
        const ms = @divTrunc(art_mod.monotonicNs() - t0, 1_000_000);
        var lb: [128]u8 = undefined;
        const lm = std.fmt.bufPrint(&lb, "art cache: selected={d} decodes={d} ms={d}", .{ self.request.art.selected, decodes, ms }) catch "art cache: stats";
        log.info(lm);
    }

    fn processArtPhase(self: *ArtWorker, phase: ArtPhase) bool {
        if (self.pending.load(.acquire) >= 0) return false;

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
        var decoded_miss = false;

        for (&self.request.art.entries) |*req| {
            if (!req.valid) continue;
            const phase_include = switch (phase) {
                .selected => req.rom_index == self.request.art.selected,
                .preceding => req.rom_index <= self.request.art.selected,
                .following => true,
            };
            const include = phase_include or self.findSlotByPath(front_idx, reqPath(req)) != null;
            if (!include) continue;
            phase_valid = true;
            if (self.findSlotByPath(front_idx, reqPath(req))) |hit_slot| {
                back.entries[next_free] = front.entries[hit_slot];
                self.win_paths[back_idx][next_free] = self.win_paths[front_idx][hit_slot];
                hit_slots[next_free] = hit_slot;
            } else {
                decoded_miss = true;
                if (!self.art_loading_enabled.load(.acquire)) {
                    self.resetWindow(back_idx);
                    return false;
                }
                back.loadArt(&back.entries[next_free], req.rom_index, reqPath(req));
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
        if (decoded_miss and !self.art_loading_enabled.load(.acquire)) {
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
            }
        }
        self.win_identity[back_idx] = self.request.art.identity;
        self.newest_ready.store(back_idx, .release);
        return true;
    }

    fn processScreenshotRequest(self: *ArtWorker) void {
        const req = self.request.screenshot;
        self.published_ss_request_id.store(@truncate(req.identity.request_id), .release);

        if (req.tag_len == 0 or req.stem_len == 0) return;

        const front_idx = self.ss_newest_ready.load(.acquire);
        const back_idx: u8 = if (front_idx == 0) 1 else 0;

        const caller_changed = !self.ss_caller_valid or
            self.ss_caller_tag_len != req.tag_len or
            self.ss_caller_stem_len != req.stem_len or
            !std.mem.eql(u8, self.ss_caller_tag[0..self.ss_caller_tag_len], req.caller_tag[0..req.tag_len]) or
            !std.mem.eql(u8, self.ss_caller_stem[0..self.ss_caller_stem_len], req.caller_stem[0..req.stem_len]);

        const gen_changed = req.save_generation != self.ss_last_generation;

        var misses: usize = 0;
        var any_valid = false;
        for (&req.slots) |*s| {
            if (!s.valid) continue;
            any_valid = true;
            if (caller_changed or gen_changed or !self.ssReuseHit(front_idx, s.*)) misses += 1;
        }

        if (any_valid and misses > 0) {
            self.resetSsWindow(back_idx);
            const front = self.ssWindowPtr(front_idx);
            const back = self.ssWindowPtr(back_idx);
            const caller = screenshot_cache_mod.CallerInfo{
                .system_tag = req.caller_tag[0..req.tag_len],
                .stem = req.caller_stem[0..req.stem_len],
            };
            var next_free: usize = 0;
            for (&req.slots) |*s| {
                if (!s.valid) continue;
                if (!caller_changed and !gen_changed and self.ssReuseHit(front_idx, s.*)) {
                    const hit = self.findSsSlotByIndex(front_idx, s.slot_index).?;
                    back.moveEntryFrom(front, hit, next_free);
                    self.ss_win_valid[back_idx][next_free] = true;
                    self.ss_win_valid[front_idx][hit] = false;
                } else if (s.is_occupied) {
                    _ = self.ss_decodes.fetchAdd(1, .monotonic);
                    back.loadScreenshot(self.io, &back.entries[next_free], s.slot_index, s.slot_number, caller);
                    self.ss_win_valid[back_idx][next_free] = true;
                } else {
                    back.entries[next_free] = .{
                        .slot_index = s.slot_index,
                        .pixels = null,
                        .width = 0,
                        .height = 0,
                        .loaded = true,
                    };
                    self.ss_win_valid[back_idx][next_free] = true;
                }
                next_free += 1;
            }

            back.setCaller(req.caller_tag[0..req.tag_len], req.caller_stem[0..req.stem_len]);
            back.identity = req.identity;

            self.ss_newest_ready.store(back_idx, .release);
        }

        if (caller_changed) {
            @memcpy(self.ss_caller_tag[0..req.tag_len], req.caller_tag[0..req.tag_len]);
            self.ss_caller_tag_len = req.tag_len;
            @memcpy(self.ss_caller_stem[0..req.stem_len], req.caller_stem[0..req.stem_len]);
            self.ss_caller_stem_len = req.stem_len;
            self.ss_caller_valid = true;
        }
        if (gen_changed) {
            self.ss_last_generation = req.save_generation;
        }
    }

    fn resetWindow(self: *ArtWorker, idx: u8) void {
        const win = if (idx == 0) &self.win0 else &self.win1;
        const alloc = win.allocator;

        for (&self.retired_art[idx]) |*sl| {
            if (sl.*) |pix| alloc.free(pix);
            sl.* = null;
        }

        var r: usize = 0;
        for (&win.entries, 0..) |*entry, slot| {
            if (self.win_path_valid[idx][slot]) {
                if (entry.loaded and entry.pixels != null) {
                    self.retired_art[idx][r] = entry.pixels;
                    r += 1;
                }
            }
            entry.* = std.mem.zeroes(art_mod.ArtEntry);
        }
        self.win_paths[idx] = std.mem.zeroes([art_mod.CACHE_SIZE][512:0]u8);
        self.win_path_valid[idx] = std.mem.zeroes([art_mod.CACHE_SIZE]bool);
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

    fn window(self: *const ArtWorker, idx: u8) *const art_mod.ArtCache {
        return if (idx == 0) &self.win0 else &self.win1;
    }

    fn windowPtr(self: *ArtWorker, idx: u8) *art_mod.ArtCache {
        return if (idx == 0) &self.win0 else &self.win1;
    }

    fn resetSsWindow(self: *ArtWorker, idx: u8) void {
        const win = if (idx == 0) &self.ss_win0 else &self.ss_win1;
        const alloc = win.allocator;
        for (&self.retired_ss[idx]) |*sl| {
            if (sl.*) |pix| alloc.free(pix);
            sl.* = null;
        }
        var r: usize = 0;
        for (&win.entries, 0..) |*entry, slot| {
            if (self.ss_win_valid[idx][slot]) {
                if (entry.loaded and entry.pixels != null) {
                    self.retired_ss[idx][r] = entry.pixels;
                    r += 1;
                }
            }
            entry.* = std.mem.zeroes(screenshot_cache_mod.ScreenshotEntry);
        }
        self.ss_win_valid[idx] = std.mem.zeroes([3]bool);
        win.caller_valid = false;
    }

    fn findSsSlotByIndex(self: *const ArtWorker, win_idx: u8, slot_index: usize) ?usize {
        const win = self.ssWindow(win_idx);
        for (0..screenshot_cache_mod.CACHE_SIZE) |slot| {
            if (!self.ss_win_valid[win_idx][slot]) continue;
            const e = win.entries[slot];
            if (e.loaded and e.slot_index == slot_index) return slot;
        }
        return null;
    }

    fn ssReuseHit(self: *const ArtWorker, win_idx: u8, s: SsSlotReq) bool {
        const hit = self.findSsSlotByIndex(win_idx, s.slot_index) orelse return false;
        const win = self.ssWindow(win_idx);
        const e = win.entries[hit];
        if (s.is_occupied) return e.pixels != null;
        return e.pixels == null;
    }

    fn ssWindow(self: *const ArtWorker, idx: u8) *const screenshot_cache_mod.ScreenshotCache {
        return if (idx == 0) &self.ss_win0 else &self.ss_win1;
    }

    fn ssWindowPtr(self: *ArtWorker, idx: u8) *screenshot_cache_mod.ScreenshotCache {
        return if (idx == 0) &self.ss_win0 else &self.ss_win1;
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
    var req = Request{
        .art = .{
            .selected = selected,
            .entries = std.mem.zeroes([art_mod.CACHE_SIZE]ArtSlotReq),
        },
    };
    const start: usize = if (selected >= art_mod.CACHE_RADIUS) selected - art_mod.CACHE_RADIUS else 0;
    const end: usize = @min(selected + art_mod.CACHE_RADIUS + 1, roms.len);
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

const SS_RAW_BYTES: usize = 752 * 560 * 2;

const TestSlot = struct {
    slot_index: usize,
    slot_number: u8,
    is_occupied: bool,
};

fn writeSsRawFixture(tmp: *std.testing.TmpDir, sub_dir: []const u8, slot_number: u8, rgb565: u16) !void {
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, sub_dir);
    const data = try std.testing.allocator.alloc(u8, SS_RAW_BYTES);
    defer std.testing.allocator.free(data);
    const lo: u8 = @truncate(rgb565);
    const hi: u8 = @truncate(rgb565 >> 8);
    var i: usize = 0;
    while (i < SS_RAW_BYTES) : (i += 2) {
        data[i] = lo;
        data[i + 1] = hi;
    }
    var name_buf: [128]u8 = undefined;
    const name = if (slot_number == 0)
        try std.fmt.bufPrint(&name_buf, "{s}/restore.screenshot.raw", .{sub_dir})
    else
        try std.fmt.bufPrint(&name_buf, "{s}/manual_{d:0>2}.screenshot.raw", .{ sub_dir, slot_number });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = name, .data = data });
}

fn tmpDirRoot(tmp: *std.testing.TmpDir) ![]const u8 {
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const root = try std.testing.allocator.dupe(u8, abs_buf[0..n]);
    return root;
}

fn makeSsRequest(caller_tag: []const u8, caller_stem: []const u8, selected_slot: usize, slots: []const TestSlot, generation: u32) Request {
    var req = Request{
        .screenshot = .{
            .caller_tag = std.mem.zeroes([128]u8),
            .tag_len = @intCast(@min(caller_tag.len, 128)),
            .caller_stem = std.mem.zeroes([256]u8),
            .stem_len = @intCast(@min(caller_stem.len, 256)),
            .selected_slot = selected_slot,
            .slots = std.mem.zeroes([3]SsSlotReq),
            .save_generation = generation,
        },
    };
    @memcpy(req.screenshot.caller_tag[0..caller_tag.len], caller_tag);
    @memcpy(req.screenshot.caller_stem[0..caller_stem.len], caller_stem);
    const start: usize = if (selected_slot >= 1) selected_slot - 1 else 0;
    const end: usize = @min(selected_slot + 2, slots.len);
    var n: usize = 0;
    var idx = start;
    while (idx < end and n < 3) : (idx += 1) {
        req.screenshot.slots[n] = .{
            .slot_index = slots[idx].slot_index,
            .slot_number = slots[idx].slot_number,
            .is_occupied = slots[idx].is_occupied,
            .valid = true,
        };
        n += 1;
    }
    return req;
}

fn initWorker(worker: *ArtWorker) void {
    worker.* = ArtWorker{};
    worker.io = std.testing.io;
    worker.win0 = art_mod.ArtCache.init(std.testing.allocator);
    worker.win1 = art_mod.ArtCache.init(std.testing.allocator);
    worker.ss_win0 = screenshot_cache_mod.ScreenshotCache.init(std.testing.allocator);
    worker.ss_win1 = screenshot_cache_mod.ScreenshotCache.init(std.testing.allocator);
    worker.win_paths = std.mem.zeroes([2][art_mod.CACHE_SIZE][512:0]u8);
    worker.win_path_valid = std.mem.zeroes([2][art_mod.CACHE_SIZE]bool);
    worker.started = true;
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

fn ssDecodes(worker: *const ArtWorker) u32 {
    return worker.ss_decodes.load(.monotonic);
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

fn waitForSsFlip(worker: *ArtWorker, timeout_ns: i64) bool {
    const front_before = worker.ss_newest_ready.load(.acquire);
    const deadline = art_mod.monotonicNs() + timeout_ns;
    while (art_mod.monotonicNs() < deadline) {
        if (worker.ss_newest_ready.load(.acquire) != front_before) return true;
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

test "screenshot arm: seed decodes the full window and flips" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameC", 1, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 2, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 3, 0xF800);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = true },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = true },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = true },
    };
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), ssDecodes(&worker));
    const front = worker.screenshotFrontWindow();
    try testing.expect(front.getPixels(0) != null);
    try testing.expect(front.getPixels(1) != null);
    try testing.expect(front.getPixels(2) != null);
    try testing.expectEqual(@as(u8, 1), worker.ss_newest_ready.load(.acquire));
}

test "screenshot arm: Restore uses the restore screenshot path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameC", 0, 0x001F);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{.{ .slot_index = 0, .slot_number = 0, .is_occupied = true }};
    worker.post(makeSsRequest("GBA", "GameC", 0, &slots, 0));
    processPosted(&worker);

    try testing.expectEqual(@as(u32, 1), ssDecodes(&worker));
    const pixels = worker.screenshotFrontWindow().getPixels(0) orelse return error.TestUnexpectedResult;
    try testing.expectEqualSlices(u8, &blue_bgra, pixels[0..4]);
}

test "screenshot arm: single-step slide decodes exactly one new slot" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameC", 1, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 2, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 3, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 4, 0xF800);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = true },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = true },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = true },
        .{ .slot_index = 3, .slot_number = 4, .is_occupied = true },
    };
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), ssDecodes(&worker));
    worker.post(makeSsRequest("GBA", "GameC", 2, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), ssDecodes(&worker));
}

test "screenshot arm: caller change full-redecodes — B's pixels differ from A's" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameA", 1, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameA", 2, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameA", 3, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameB", 1, 0x001F);
    try writeSsRawFixture(&tmp, "GBA/GameB", 2, 0x001F);
    try writeSsRawFixture(&tmp, "GBA/GameB", 3, 0x001F);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = true },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = true },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = true },
    };
    worker.post(makeSsRequest("GBA", "GameA", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), ssDecodes(&worker));
    const a_pix = worker.screenshotFrontWindow().getPixels(0) orelse return error.TestUnexpectedResult;
    try testing.expectEqualSlices(u8, &red_bgra, a_pix[0..4]);

    worker.post(makeSsRequest("GBA", "GameB", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 6), ssDecodes(&worker));
    const b_pix = worker.screenshotFrontWindow().getPixels(0) orelse return error.TestUnexpectedResult;
    try testing.expectEqualSlices(u8, &blue_bgra, b_pix[0..4]);
    try testing.expect(!std.mem.eql(u8, a_pix[0..4], b_pix[0..4]));
}

test "screenshot arm: repeat request decodes zero and does not flip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameC", 1, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 2, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 3, 0xF800);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = true },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = true },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = true },
    };
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), ssDecodes(&worker));
    const before = worker.ss_newest_ready.load(.acquire);
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), ssDecodes(&worker));
    try testing.expectEqual(before, worker.ss_newest_ready.load(.acquire));
}

test "screenshot arm: unoccupied slot is a resident negative (no re-attempt)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameC", 1, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 3, 0xF800);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = true },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = false },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = true },
    };
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 2), ssDecodes(&worker));
    try testing.expect(worker.screenshotFrontWindow().getPixels(1) == null);
    try testing.expect(worker.screenshotFrontWindow().getPixels(0) != null);
    const before = worker.ss_newest_ready.load(.acquire);
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 2), ssDecodes(&worker));
    try testing.expectEqual(before, worker.ss_newest_ready.load(.acquire));
}

test "screenshot arm: save generation change full-redecodes the window" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameC", 1, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 2, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 3, 0xF800);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = true },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = true },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = true },
    };
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), ssDecodes(&worker));

    try writeSsRawFixture(&tmp, "GBA/GameC", 1, 0x001F);
    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 1));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 6), ssDecodes(&worker));
    const pix = worker.screenshotFrontWindow().getPixels(0) orelse return error.TestUnexpectedResult;
    try testing.expectEqualSlices(u8, &blue_bgra, pix[0..4]);
}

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

test "screenshot worker: delayed identity rejects reused old selection" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);
    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = false },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = false },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = false },
    };

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    var first = makeSsRequest("GBA", "GameC", 1, &slots, 4);
    first.screenshot.identity = .{ .request_id = 20, .caller_id = 21, .selected_slot = 1, .neighborhood_id = 22, .save_generation = 4 };
    worker.post(first);
    processPosted(&worker);
    const old_identity = worker.frontScreenshotIdentity();

    var repeat = makeSsRequest("GBA", "GameC", 1, &slots, 4);
    repeat.screenshot.identity = .{ .request_id = 21, .caller_id = 21, .selected_slot = 1, .neighborhood_id = 22, .save_generation = 4 };
    worker.post(repeat);
    processPosted(&worker);
    try testing.expect(!old_identity.eql(worker.frontScreenshotIdentity()));
    try testing.expectEqual(@as(u64, 21), worker.frontScreenshotIdentity().request_id);
    try testing.expect(worker.screenshotFrontWindow().callerMatches("GBA", "GameC"));
}

test "screenshot arm: real-thread post -> flip -> park -> resume -> flip -> stop" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSsRawFixture(&tmp, "GBA/GameC", 1, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 2, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 3, 0xF800);
    try writeSsRawFixture(&tmp, "GBA/GameC", 4, 0xF800);
    const root = try tmpDirRoot(&tmp);
    defer std.testing.allocator.free(root);

    var worker = ArtWorker{};
    defer worker.stop();
    try testing.expect(worker.start(std.testing.allocator, std.testing.io));
    worker.ss_win0.root_path = root;
    worker.ss_win1.root_path = root;

    const slots = [_]TestSlot{
        .{ .slot_index = 0, .slot_number = 1, .is_occupied = true },
        .{ .slot_index = 1, .slot_number = 2, .is_occupied = true },
        .{ .slot_index = 2, .slot_number = 3, .is_occupied = true },
        .{ .slot_index = 3, .slot_number = 4, .is_occupied = true },
    };

    worker.post(makeSsRequest("GBA", "GameC", 1, &slots, 0));
    try testing.expect(waitForSsFlip(&worker, 2 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 3), ssDecodes(&worker));

    worker.park();
    try testing.expect(worker.thread == null);
    worker.post(makeSsRequest("GBA", "GameC", 2, &slots, 0));
    try testing.expect(!waitForSsFlip(&worker, 250 * std.time.ns_per_ms));

    try testing.expect(worker.@"resume"());
    try testing.expectEqual(@as(u8, 1), worker.ss_newest_ready.load(.acquire));
    worker.post(makeSsRequest("GBA", "GameC", 2, &slots, 0));
    try testing.expect(waitForSsFlip(&worker, 2 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 4), ssDecodes(&worker));
}
