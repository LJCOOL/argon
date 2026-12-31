//! Takes rewind states while a game runs: snapshots the core between frames, then writes in the background.

const std = @import("std");
const builtin = @import("builtin");
const core_frame = @import("core_frame");
const savestate = @import("savestate.zig");
const rewind_clock = @import("rewind_clock.zig");
const rewind_store = @import("rewind_store.zig");
const argonrun_log = if (builtin.is_test) @import("log") else @import("runner_log");

/// Takes rewind states and writes them to the card.
pub const Recorder = RecorderWith(rewind_store);

/// Takes rewind states and writes them through `Store`. Every method runs on the core's thread;
/// `Store.prune` and `Store.write` run on the writer thread, one state at a time.
pub fn RecorderWith(comptime Store: type) type {
    return struct {
        const Self = @This();

        /// One snapshot, owned by the writer until its thread is joined.
        const Job = struct {
            id: rewind_clock.RewindId,
            state: []const u8,
            frame: ?[]u8,
            sidecar: ?[]u8,

            fn deinit(self: Job, allocator: std.mem.Allocator) void {
                if (self.frame) |bytes| allocator.free(bytes);
                if (self.sidecar) |bytes| allocator.free(bytes);
            }
        };

        /// Allocates on both threads, so it must be thread-safe.
        allocator: std.mem.Allocator,
        /// Borrows the loaded core entry points.
        fns: *const savestate.CoreFns,
        /// Borrows the game's save-state folder.
        dir: [:0]const u8,
        /// Counts play time and the interval.
        clock: rewind_clock.PlayClock,
        /// Holds the latest snapshot; the writer reads it until joined.
        buffer: []u8 = &.{},
        /// Records that the first tick allocated the buffer.
        warmed_up: bool = false,
        /// Holds the write in progress or finished but not yet joined.
        job: ?Job = null,
        /// Runs `job`.
        thread: ?std.Thread = null,
        /// Set by the writer as its last step.
        writer_done: std.atomic.Value(bool) = .init(false),
        /// Written by the writer, read after it is joined.
        write_ok: bool = false,

        /// Continues the game's play time from the card. The result must not move once a state is captured.
        pub fn init(allocator: std.mem.Allocator, fns: *const savestate.CoreFns, dir: [:0]const u8) Self {
            const listing = Store.newest(dir);
            const ids = listing.slice();
            const newest = if (ids.len > 0) ids[ids.len - 1] else null;
            return .{
                .allocator = allocator,
                .fns = fns,
                .dir = dir,
                .clock = .init(Store.loadPlayMs(dir), newest),
            };
        }

        /// Counts one frame of play and reports whether to call `capture` now.
        pub fn tick(self: *Self, now_ns: u64) bool {
            if (!self.warmed_up) {
                self.warmed_up = true;
                // Touching the pages now keeps their page faults out of the first snapshot.
                if (self.reserve(self.fns.retro_serialize_size())) @memset(self.buffer, 0);
            }
            if (self.thread != null and self.writer_done.load(.acquire)) self.joinWriter();
            return self.clock.tick(now_ns);
        }

        /// Stops counting play until the next tick.
        pub fn pause(self: *Self) void {
            self.clock.pause();
        }

        /// Makes the next state due a full interval from now.
        pub fn restartInterval(self: *Self) void {
            self.clock.restartInterval();
        }

        /// Reports the game's total play time.
        pub fn playMs(self: *const Self) u64 {
            return self.clock.playMs();
        }

        /// Snapshots the core and starts writing it, or skips this state if the last write still runs.
        /// Copies `frame` and takes ownership of `sidecar`.
        pub fn capture(self: *Self, frame: ?core_frame.FrameView, sidecar: ?[]u8) void {
            var job: Job = .{ .id = self.clock.playMs(), .state = &.{}, .frame = null, .sidecar = sidecar };
            if (self.thread != null) {
                if (!self.writer_done.load(.acquire)) {
                    argonrun_log.warn("rewind: last write still running, state skipped");
                    return job.deinit(self.allocator);
                }
                self.joinWriter();
            }

            const size = self.fns.retro_serialize_size();
            if (!self.reserve(size) or !self.fns.retro_serialize(self.buffer.ptr, size)) {
                argonrun_log.warn("rewind: core gave no state");
                return job.deinit(self.allocator);
            }
            job.state = self.buffer[0..size];
            if (frame) |view| job.frame = core_frame.encode(self.allocator, view) catch null;

            self.job = job;
            self.writer_done.store(false, .release);
            self.thread = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, runWriter, .{self}) catch {
                argonrun_log.err("rewind: writer thread failed to start");
                self.job = null;
                return job.deinit(self.allocator);
            };
        }

        /// Waits for the write in progress, then saves the play time.
        pub fn finish(self: *Self) void {
            self.joinWriter();
            if (!Store.savePlayMs(self.dir, self.clock.playMs())) argonrun_log.warn("rewind: play time not saved");
        }

        /// Waits for the write in progress and frees the snapshot buffer.
        pub fn deinit(self: *Self) void {
            self.joinWriter();
            self.allocator.free(self.buffer);
            self.buffer = &.{};
        }

        /// Grows the buffer to hold `size` bytes; false for an empty state or failed allocation.
        fn reserve(self: *Self, size: usize) bool {
            if (size == 0) return false;
            if (self.buffer.len >= size) return true;
            self.allocator.free(self.buffer);
            self.buffer = &.{};
            self.buffer = self.allocator.alloc(u8, size) catch return false;
            return true;
        }

        fn runWriter(self: *Self) void {
            const job = self.job.?;
            // Pruning first, so a write that fails still leaves the newest three.
            Store.prune(self.allocator, self.dir);
            self.write_ok = Store.write(self.allocator, self.dir, job.id, job.state, job.frame, job.sidecar);
            self.writer_done.store(true, .release);
        }

        fn joinWriter(self: *Self) void {
            const thread = self.thread orelse return;
            thread.join();
            self.thread = null;
            if (self.job) |job| job.deinit(self.allocator);
            self.job = null;
            if (!self.write_ok) argonrun_log.err("rewind: state write failed");
        }
    };
}
