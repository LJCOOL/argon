//! Composes Brick launcher frames on the GPU (PowerVR GE8300, GLES) straight into display-engine
//! buffers. One worker thread owns the EGL context and makes every GL call. A frame is the
//! CPU-drawn surface, or a layer plan (background, art ops, foreground); the worker draws it
//! into a free output buffer, waits on a fence, shows it on channel 0 beneath fbdev's
//! transparent reserved page and waits a vblank. Any GPU or layer failure turns hardware off
//! for the session, and the launcher's software path takes over.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const z2d = @import("z2d");
const art_frame_plan = @import("art_frame_plan");
const fb = @import("fb");
const disp = @import("brick_disp");
const log = @import("log");
const gles = @import("gles.zig");
const gles_draw = @import("gles_draw.zig");
const gles_outputs = @import("gles_outputs.zig");
const display_memory = @import("display_memory.zig");

const SCREEN_WIDTH: u32 = 1024;
const SCREEN_HEIGHT: u32 = 768;
const SCREEN_STRIDE_BYTES: u32 = SCREEN_WIDTH * 4;
const SCREEN_BYTES: u32 = SCREEN_STRIDE_BYTES * SCREEN_HEIGHT;
const SLOT_COUNT = 2;
const OUTPUT_COUNT = 3;
const COMPLETION_CAPACITY = 4;
const FENCE_TIMEOUT_NS: u64 = 100 * std.time.ns_per_ms;

/// One textured rectangle of a frame.
pub const Quad = gles_draw.Quad;

/// What the GPU backend needs from the launcher's framebuffer setup.
pub const GpuParams = struct {
    fd: i32,
    var_info: *fb.FbVarScreenInfo,
    db_page: *u1,
    db_enabled: bool,
};

/// Carries the frame timestamps and screen identity associated with a lease.
pub const SubmitInfo = struct {
    /// Gives the start time of the rendered frame.
    frame_start_ns: i64,
    /// Gives the time spent waiting for a writable presenter slot.
    acquire_wait_ns: u64,
    /// Gives the time at which CPU rendering finished.
    render_done_ns: i64,
    /// Identifies the screen that produced the frame, when known.
    screen_kind: ?[]const u8,
};

/// Gives the writable z2d surfaces and display-memory ids for one frame.
pub const Lease = struct {
    /// Identifies the owned slot.
    slot: u1,
    /// Points to the full-screen z2d surface for the slot.
    surface: *z2d.Surface,
    /// Points to the surface pixels as 32-bit words.
    pixels: []u32,
    /// Gives the display-memory id of the surface.
    source_padd: u64,
    /// Points to the transparent foreground surface for the slot.
    foreground_surface: *z2d.Surface,
    /// Points to the foreground pixels as 32-bit words.
    foreground_pixels: []u32,
    /// Gives the display-memory id of the foreground.
    foreground_padd: u64,
};

/// Records worker and hardware completion timestamps for one submitted frame.
pub const Completion = struct {
    /// Gives the start time of the rendered frame.
    frame_start_ns: i64,
    /// Identifies the screen that produced the frame, when known.
    screen_kind: ?[]const u8,
    /// Gives the time spent waiting for a writable presenter slot.
    acquire_wait_ns: u64,
    /// Gives CPU render duration.
    render_ns: u64,
    /// Gives the time spent issuing GL calls.
    hardware_submit_ns: u64,
    /// Gives the GPU fence wait.
    fence_ns: u64,
    /// Gives the layer set and vblank wait.
    pan_ns: u64,
    /// Gives the timestamp after the frame reached the screen.
    frame_end_ns: i64,
};

/// Reports bounded presenter jobs that were coalesced or failed.
pub const Counters = struct {
    /// Counts pending jobs replaced by newer frames.
    coalesced: u32 = 0,
    /// Counts runtime hardware failures.
    failed: u32 = 0,
};

const PresenterCounters = Counters;

fn nowNs() i64 {
    if (comptime builtin.os.tag == .linux) {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        return @as(i64, ts.sec) * std.time.ns_per_s + @as(i64, ts.nsec);
    }
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * std.time.ns_per_s + @as(i64, ts.nsec);
}

fn duration(end_ns: i64, start_ns: i64) u64 {
    return if (end_ns <= start_ns) 0 else @intCast(end_ns - start_ns);
}

/// Returns the launcher presenter over a GPU backend and a display-memory provider. `Gpu` is
/// called only from the worker thread, except `create` and `allowed`.
pub fn PresenterFor(comptime Gpu: type, comptime Mem: type) type {
    return struct {
        const Self = @This();

        /// Reports bounded presenter jobs that were coalesced or failed.
        pub const Counters = PresenterCounters;

        /// Is the signal that makes the presenter put its frame back into fb0, when it has one.
        pub const hand_back_signal: ?linux.SIG = if (@hasDecl(Gpu, "hand_back_signal")) Gpu.hand_back_signal else null;

        const SlotState = enum { free, rendering, pending, in_flight };
        const Job = struct { slot: u1, plan: ?art_frame_plan.Plan, info: SubmitInfo };
        const OpenResult = enum { waiting, ok, failed };

        allocator: std.mem.Allocator,
        io: std.Io,
        gpu: Gpu,

        surface_mem: [SLOT_COUNT]Mem.Buffer = undefined,
        foreground_mem: [SLOT_COUNT]Mem.Buffer = undefined,
        allocated: usize = 0,
        surfaces: [SLOT_COUNT]z2d.Surface = undefined,
        foreground_surfaces: [SLOT_COUNT]z2d.Surface = undefined,
        thread: ?std.Thread = null,

        lifecycle_mutex: std.Io.Mutex = .init,
        mutex: std.Io.Mutex = .init,
        cond: std.Io.Condition = .init,
        slots: [SLOT_COUNT]SlotState = @splat(.free),
        pending: ?Job = null,
        busy: bool = false,
        quit: bool = false,
        open_result: OpenResult = .waiting,
        started: bool = false,
        hardware_enabled: bool = false,
        runtime_failed: bool = false,
        coalesced: u32 = 0,
        failed: u32 = 0,
        completions: [COMPLETION_CAPACITY]Completion = undefined,
        completion_head: usize = 0,
        completion_len: usize = 0,

        /// Creates an inactive presenter that borrows the launcher's framebuffer configuration.
        pub fn init(allocator: std.mem.Allocator, io: std.Io, fd: i32, db_enabled: bool, var_info: *fb.FbVarScreenInfo, db_page: *u1) Self {
            return .{
                .allocator = allocator,
                .io = io,
                .gpu = Gpu.create(.{ .fd = fd, .var_info = var_info, .db_page = db_page, .db_enabled = db_enabled }),
            };
        }

        fn lock(self: *Self) void {
            self.mutex.lockUncancelable(self.io);
        }

        fn unlock(self: *Self) void {
            self.mutex.unlock(self.io);
        }

        fn allocSurfaces(self: *Self) bool {
            if (!Mem.isOpen()) return false;
            while (self.allocated < 2 * SLOT_COUNT) : (self.allocated += 1) {
                const slot = self.allocated / 2;
                const buffer = Mem.alloc(SCREEN_BYTES) orelse {
                    self.freeSurfaces();
                    return false;
                };
                const aligned: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(buffer.vadd[0..SCREEN_BYTES]);
                const pixels = std.mem.bytesAsSlice(z2d.pixel.ARGB, aligned);
                const surface = z2d.Surface.initBuffer(.image_surface_argb, null, pixels, SCREEN_WIDTH, SCREEN_HEIGHT);
                if (self.allocated % 2 == 0) {
                    self.surface_mem[slot] = buffer;
                    self.surfaces[slot] = surface;
                } else {
                    self.foreground_mem[slot] = buffer;
                    self.foreground_surfaces[slot] = surface;
                }
            }
            return true;
        }

        fn freeSurfaces(self: *Self) void {
            for (0..self.allocated) |i| {
                if (i % 2 == 0) Mem.free(&self.surface_mem[i / 2]) else Mem.free(&self.foreground_mem[i / 2]);
            }
            self.allocated = 0;
        }

        /// Opens the GPU on its worker thread and warms it up; leaves the presenter off when
        /// `ARGON_GLES=0`, after a runtime failure, or when any step fails.
        pub fn start(self: *Self) void {
            self.lifecycle_mutex.lockUncancelable(self.io);
            defer self.lifecycle_mutex.unlock(self.io);
            if (self.started or self.runtime_failed) return;
            if (!Gpu.allowed()) {
                log.info("launcher gles: disabled by ARGON_GLES=0");
                return;
            }
            if (!self.allocSurfaces()) {
                log.info("launcher gles: lease surfaces unavailable");
                return;
            }
            self.lock();
            self.slots = @splat(.free);
            self.pending = null;
            self.busy = false;
            self.quit = false;
            self.open_result = .waiting;
            self.unlock();
            self.thread = std.Thread.spawn(.{}, workerMain, .{self}) catch {
                self.freeSurfaces();
                log.info("launcher gles: worker thread unavailable");
                return;
            };
            self.lock();
            while (self.open_result == .waiting) self.cond.waitUncancelable(self.io, &self.mutex);
            const ok = self.open_result == .ok;
            if (ok) {
                self.started = true;
                self.hardware_enabled = true;
            }
            self.unlock();
            if (!ok) {
                self.thread.?.join();
                self.thread = null;
                self.freeSurfaces();
                log.info("launcher gles: GPU unavailable, drawing on the CPU");
                return;
            }
            log.info("launcher gles: GPU presenter active");
        }

        /// Reports whether the presenter can accept a hardware frame.
        pub fn enabled(self: *const Self) bool {
            const s = @constCast(self);
            s.lock();
            defer s.unlock();
            return s.started and s.hardware_enabled;
        }

        /// Acquires a writable surface pair, waiting for a free slot as needed.
        pub fn acquire(self: *Self) ?Lease {
            self.lock();
            defer self.unlock();
            while (self.started and self.hardware_enabled) {
                for (&self.slots, 0..) |*state, i| if (state.* == .free) {
                    state.* = .rendering;
                    const slot: u1 = @intCast(i);
                    return .{
                        .slot = slot,
                        .surface = &self.surfaces[slot],
                        .pixels = @ptrCast(self.surfaces[slot].image_surface_argb.buf),
                        .source_padd = self.surface_mem[slot].padd,
                        .foreground_surface = &self.foreground_surfaces[slot],
                        .foreground_pixels = @ptrCast(self.foreground_surfaces[slot].image_surface_argb.buf),
                        .foreground_padd = self.foreground_mem[slot].padd,
                    };
                };
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
            return null;
        }

        /// Returns an unsubmitted lease to the free-slot pool.
        pub fn cancel(self: *Self, lease: Lease) void {
            self.lock();
            if (self.slots[lease.slot] == .rendering) self.slots[lease.slot] = .free;
            self.cond.broadcast(self.io);
            self.unlock();
        }

        /// Queues the lease's surface as a flat frame.
        pub fn submit(self: *Self, lease: Lease, info: SubmitInfo) bool {
            return self.queue(lease, null, info);
        }

        /// Queues a layered frame and takes the plan's references on success. A plan the GPU
        /// cannot draw is declined, leaving the lease and references with the caller.
        pub fn submitLayered(self: *Self, lease: Lease, plan: *art_frame_plan.Plan, info: SubmitInfo) bool {
            if (!drawable(plan)) return false;
            var taken = plan.take();
            if (self.queue(lease, taken, info)) return true;
            // The caller releases its (now empty) plan; these references are ours to drop.
            taken.release();
            return false;
        }

        fn drawable(plan: *const art_frame_plan.Plan) bool {
            if (!plan.valid or plan.len > art_frame_plan.MAX_LAYER_OPS) return false;
            if (plan.background) |bg| {
                if (bg.physicalAddress() == null or bg.width != SCREEN_WIDTH or bg.height != SCREEN_HEIGHT) return false;
            }
            for (plan.ops[0..plan.len]) |op| if (op.source.physicalAddress() == null) return false;
            return true;
        }

        fn queue(self: *Self, lease: Lease, plan: ?art_frame_plan.Plan, info: SubmitInfo) bool {
            Mem.flush(&self.surface_mem[lease.slot], SCREEN_BYTES);
            if (plan != null) Mem.flush(&self.foreground_mem[lease.slot], SCREEN_BYTES);
            var replaced: ?art_frame_plan.Plan = null;
            self.lock();
            if (!self.hardware_enabled or self.slots[lease.slot] != .rendering) {
                if (self.slots[lease.slot] == .rendering) self.slots[lease.slot] = .free;
                self.cond.broadcast(self.io);
                self.unlock();
                return false;
            }
            if (self.pending) |old| {
                self.slots[old.slot] = .free;
                self.coalesced += 1;
                replaced = old.plan;
            }
            self.slots[lease.slot] = .pending;
            self.pending = .{ .slot = lease.slot, .plan = plan, .info = info };
            self.cond.broadcast(self.io);
            self.unlock();
            if (replaced) |*p| p.release();
            return true;
        }

        /// Copies completed frame samples into a caller-owned buffer.
        pub fn drainCompletions(self: *Self, out: []Completion) usize {
            self.lock();
            defer self.unlock();
            const count = @min(out.len, self.completion_len);
            for (out[0..count], 0..) |*c, i| c.* = self.completions[(self.completion_head + i) % COMPLETION_CAPACITY];
            self.completion_head = (self.completion_head + count) % COMPLETION_CAPACITY;
            self.completion_len -= count;
            return count;
        }

        /// Returns and clears coalescing and failure counters.
        pub fn takeCounters(self: *Self) PresenterCounters {
            self.lock();
            defer self.unlock();
            const counters: PresenterCounters = .{ .coalesced = self.coalesced, .failed = self.failed };
            self.coalesced = 0;
            self.failed = 0;
            return counters;
        }

        /// Waits until no frame is queued or on the GPU, and any failure has handed the screen back.
        pub fn waitForIdle(self: *Self) void {
            self.lock();
            while (self.pending != null or self.busy) self.cond.waitUncancelable(self.io, &self.mutex);
            self.unlock();
        }

        /// Hands the screen back to fb0, destroys the GPU objects and frees the surfaces.
        pub fn stop(self: *Self) void {
            self.lifecycle_mutex.lockUncancelable(self.io);
            defer self.lifecycle_mutex.unlock(self.io);
            const thread = self.thread orelse return;
            self.waitForIdle();
            self.lock();
            self.quit = true;
            self.hardware_enabled = false;
            self.started = false;
            self.cond.broadcast(self.io);
            self.unlock();
            thread.join();
            self.thread = null;
            self.freeSurfaces();
        }

        /// Reports whether a sleep left the GPU failed (fence timed out while stopped) or handed
        /// back to the daemon's animation; either keeps the launcher on the CPU until recovered.
        pub fn needsWakeRecovery(self: *Self) bool {
            self.lock();
            defer self.unlock();
            const handed_back = if (@hasField(Gpu, "handed_back")) self.gpu.handed_back else false;
            return self.runtime_failed or handed_back;
        }

        /// Clears sleep-caused failure state after `stop`, so `resume` can open the GPU again.
        pub fn clearForWake(self: *Self) void {
            self.lock();
            defer self.unlock();
            self.runtime_failed = false;
            if (@hasField(Gpu, "handed_back")) self.gpu.handed_back = false;
        }

        /// Starts again after a stop; a runtime failure keeps the presenter off.
        pub fn @"resume"(self: *Self) void {
            self.start();
        }

        /// Stops the presenter and releases everything it owns.
        pub fn deinit(self: *Self) void {
            self.stop();
        }

        fn publish(self: *Self, completion: Completion) void {
            if (self.completion_len == COMPLETION_CAPACITY) {
                self.completion_head = (self.completion_head + 1) % COMPLETION_CAPACITY;
                self.completion_len -= 1;
            }
            self.completions[(self.completion_head + self.completion_len) % COMPLETION_CAPACITY] = completion;
            self.completion_len += 1;
        }

        fn sourceOf(buffer: Mem.Buffer) gles_draw.Src {
            return .{
                .key = buffer.padd,
                .fd = if (@hasField(Mem.Buffer, "fd")) buffer.fd else -1,
                .width = SCREEN_WIDTH,
                .height = SCREEN_HEIGHT,
                .stride_bytes = SCREEN_STRIDE_BYTES,
            };
        }

        /// Turns hardware off for the session after the GPU or a layer set failed.
        fn fail(self: *Self, job: *Job) void {
            self.gpu.hide();
            var dropped: ?art_frame_plan.Plan = null;
            self.lock();
            self.hardware_enabled = false;
            self.runtime_failed = true;
            self.failed += 1;
            if (self.slots[job.slot] == .in_flight) self.slots[job.slot] = .free;
            if (self.pending) |p| {
                self.slots[p.slot] = .free;
                dropped = p.plan;
                self.pending = null;
            }
            self.busy = false;
            self.cond.broadcast(self.io);
            self.unlock();
            if (job.plan) |*p| p.release();
            if (dropped) |*p| p.release();
            log.err("launcher gles: GPU frame failed; drawing on the CPU");
        }

        fn workerMain(self: *Self) void {
            const opened = self.gpu.open(OUTPUT_COUNT);
            self.lock();
            self.open_result = if (opened) .ok else .failed;
            self.cond.broadcast(self.io);
            self.unlock();
            if (!opened) {
                self.gpu.destroy();
                return;
            }

            var rotation: gles_outputs.Rotation = .{};
            while (true) {
                self.lock();
                while (self.pending == null and !self.quit) self.cond.waitUncancelable(self.io, &self.mutex);
                if (self.pending == null) {
                    self.unlock();
                    break;
                }
                var job = self.pending.?;
                self.pending = null;
                self.slots[job.slot] = .in_flight;
                self.busy = true;
                self.unlock();
                self.runJob(&job, &rotation);
            }
            self.gpu.hide();
            self.gpu.destroy();
        }

        fn runJob(self: *Self, job: *Job, rotation: *gles_outputs.Rotation) void {
            const issue_start = nowNs();
            var quads_buf: [gles_draw.MAX_QUADS]Quad = undefined;
            const quads = gles_draw.build(
                if (job.plan) |*p| p else null,
                sourceOf(self.surface_mem[job.slot]),
                if (job.plan != null) sourceOf(self.foreground_mem[job.slot]) else null,
                &quads_buf,
            );
            const out = rotation.next() orelse return self.fail(job);
            if (!self.gpu.render(quads, out)) {
                rotation.cancel(out);
                return self.fail(job);
            }
            const issued = nowNs();
            if (!self.gpu.fenceWait(FENCE_TIMEOUT_NS)) {
                rotation.cancel(out);
                // The GPU may still read the art; leaking it beats freeing it under the GPU or
                // blocking the launcher on a hung GPU.
                job.plan = null;
                return self.fail(job);
            }
            const fenced = nowNs();

            // The GPU no longer reads the lease or the art, so both go back before the vblank wait.
            self.lock();
            self.slots[job.slot] = .free;
            self.cond.broadcast(self.io);
            self.unlock();
            if (job.plan) |*p| p.release();
            job.plan = null;

            // A failed set may still have reached the engine, so the buffer counts as shown.
            const shown = self.gpu.show(out);
            rotation.committed(out);
            if (!shown) return self.fail(job);
            self.gpu.waitVblank();
            rotation.vblank();
            const end = nowNs();

            self.lock();
            self.publish(.{
                .frame_start_ns = job.info.frame_start_ns,
                .screen_kind = job.info.screen_kind,
                .acquire_wait_ns = job.info.acquire_wait_ns,
                .render_ns = duration(job.info.render_done_ns, job.info.frame_start_ns),
                .hardware_submit_ns = duration(issued, issue_start),
                .fence_ns = duration(fenced, issued),
                .pan_ns = duration(end, fenced),
                .frame_end_ns = end,
            });
            self.busy = false;
            self.cond.broadcast(self.io);
            self.unlock();
        }
    };
}

/// The launcher presenter on the Brick: the real GPU over ION display memory.
pub const Presenter = PresenterFor(RealGpu, display_memory.DisplayMemory);

// ---- Texture removals queued by display memory, applied on the GL thread ----

var removal_lock: std.atomic.Mutex = .unlocked;
var removals: [64]u64 = undefined;
var removal_len: usize = 0;
var removal_overflow = false;

fn queueRemoval(padd: u64) void {
    while (!removal_lock.tryLock()) std.atomic.spinLoopHint();
    defer removal_lock.unlock();
    if (removal_len == removals.len) {
        removal_overflow = true;
        return;
    }
    removals[removal_len] = padd;
    removal_len += 1;
}

const vs_src: [*:0]const u8 =
    \\attribute vec2 a_pos; attribute vec2 a_uv; uniform vec4 u_rect; uniform float u_flip; varying vec2 v_uv;
    \\void main() { vec2 p = u_rect.xy + a_pos * u_rect.zw; gl_Position = vec4(p.x / 512.0 - 1.0, u_flip * (1.0 - p.y / 384.0), 0.0, 1.0); v_uv = a_uv; }
;
const fs_src: [*:0]const u8 =
    \\precision mediump float; uniform sampler2D u_tex; uniform vec2 u_shade; varying vec2 v_uv;
    \\void main() { vec4 c = texture2D(u_tex, v_uv); gl_FragColor = vec4(c.rgb * u_shade.x, c.a * u_shade.y); }
;
const quad_vertices = [_]f32{ 0, 0, 0, 0, 1, 0, 1, 0, 0, 1, 0, 1, 1, 1, 1, 1 };

var active_gpu: std.atomic.Value(?*RealGpu) = .init(null);
var hand_back_installed = false;

/// Draws with the vendor GLES driver and shows frames on display-engine channel 0, layer 0.
pub const RealGpu = struct {
    const Output = struct { ion: disp.IonBuffer, image: gles.Handle = null, tex: u32 = 0, fbo: u32 = 0 };
    const out_channel: u32 = 0;
    const out_layer: u32 = 0;
    const out_zorder: u8 = 4;
    const dma_buf_ioctl_sync: u32 = 0x40086200;
    const dma_buf_sync_read: u64 = 1;
    const dma_buf_sync_end: u64 = 4;
    const fbioblank: u32 = 0x4611;

    params: GpuParams,
    api: gles.Api = undefined,
    dpy: gles.Handle = null,
    ctx: gles.Handle = null,
    pbuffer: gles.Handle = null,
    program: u32 = 0,
    u_rect: i32 = 0,
    u_shade: i32 = 0,
    u_flip: i32 = 0,
    outputs: [OUTPUT_COUNT]Output = undefined,
    output_len: usize = 0,
    cache: gles_draw.TextureCache = .{},
    /// Textures used once because every cache entry was pinned; destroyed after the fence.
    spare: [gles_draw.MAX_QUADS]gles_draw.Evicted = undefined,
    spare_len: usize = 0,
    disp_fd: i32 = -1,
    ion_fd: i32 = -1,
    fb_var: fb.FbVarScreenInfo = undefined,
    line_length: u32 = 0,
    reserved_yoffset: u32 = 0,
    original_virtual_rows: u32 = 0,
    grew: bool = false,
    shown: ?u2 = null,
    layer_on: bool = false,
    frames: u64 = 0,
    fail_after: ?u64 = null,
    /// Serialises layer and fb0 pan changes between the worker and the hand-back handler.
    display_lock: std.atomic.Mutex = .unlocked,
    /// Set once the shutdown daemon has taken the screen; every later `show` fails.
    handed_back: bool = false,

    /// Is the signal the shutdown daemon sends to take the screen back.
    pub const hand_back_signal: ?linux.SIG = linux.SIG.USR2;

    /// Captures the framebuffer the launcher set up; nothing is opened yet.
    pub fn create(params: GpuParams) RealGpu {
        return .{ .params = params };
    }

    /// Reports whether `ARGON_GLES` leaves the GPU presenter on (anything but `0`).
    pub fn allowed() bool {
        if (comptime builtin.os.tag != .linux) return false;
        const value = std.c.getenv("ARGON_GLES") orelse return true;
        return !std.mem.eql(u8, std.mem.span(value), "0");
    }

    fn say(comptime fmt: []const u8, args: anytype) void {
        var buf: [192]u8 = undefined;
        log.info(std.fmt.bufPrint(&buf, "launcher gles: " ++ fmt, args) catch "launcher gles: (log line too long)");
    }

    fn ok(rc: usize) bool {
        return @as(isize, @bitCast(rc)) >= 0;
    }

    /// Loads the libraries, creates the context, imports the output buffers, reserves fb0's
    /// transparent page, maps each output through the layer guard and draws two warm-up frames.
    pub fn open(self: *RealGpu, outputs: u32) bool {
        std.debug.assert(outputs == OUTPUT_COUNT);
        if (!self.params.db_enabled) return self.refuse("fb0 not paged", .{});
        self.api = gles.loadSystem() orelse return self.refuse("libEGL/libGLESv2 missing", .{});
        if (!self.setupContext()) return false;
        if (!self.setupProgram()) return false;
        if (!self.setupDisplay()) return false;
        if (!self.setupOutputs()) return false;
        if (std.c.getenv("ARGON_GLES_FAIL_AFTER")) |v| self.fail_after = std.fmt.parseInt(u64, std.mem.span(v), 10) catch null;
        display_memory.on_free = queueRemoval;
        // Warm-up: compile and run the pipeline off screen before the first real frame.
        for (0..2) |_| {
            const a = &self.api;
            a.glBindFramebuffer(gles.GL_FRAMEBUFFER, self.outputs[0].fbo);
            a.glClearColor(0, 0, 0, 1);
            a.glClear(gles.GL_COLOR_BUFFER_BIT);
            a.glBindTexture(gles.GL_TEXTURE_2D, self.outputs[1].tex);
            a.glUniform4f(self.u_rect, 0, 0, 64, 64);
            a.glUniform2f(self.u_shade, 1, 1);
            a.glDrawArrays(gles.GL_TRIANGLE_STRIP, 0, 4);
            a.glFinish();
        }
        if (self.api.glGetError() != gles.GL_NO_ERROR) return self.refuse("warm-up gl error", .{});
        installHandBack();
        active_gpu.store(self, .release);
        return true;
    }

    fn refuse(self: *RealGpu, comptime what: []const u8, args: anytype) bool {
        _ = self;
        say("unavailable: " ++ what ++ " (egl/errno {d})", args ++ .{disp.last_errno});
        return false;
    }

    fn setupContext(self: *RealGpu) bool {
        const a = &self.api;
        self.dpy = a.eglGetDisplay(gles.EGL_DEFAULT_DISPLAY);
        if (self.dpy == null or a.eglInitialize(self.dpy, null, null) == 0) return self.refuse("eglInitialize", .{});
        const cfg_attrs = [_]gles.EGLint{
            gles.EGL_RED_SIZE,     8,                       gles.EGL_GREEN_SIZE,      8,                        gles.EGL_BLUE_SIZE, 8,
            gles.EGL_ALPHA_SIZE,   8,                       gles.EGL_SURFACE_TYPE,    gles.EGL_PBUFFER_BIT,     gles.EGL_RENDERABLE_TYPE, gles.EGL_OPENGL_ES2_BIT,
            gles.EGL_NONE,
        };
        var cfg: gles.Handle = null;
        var n: gles.EGLint = 0;
        if (a.eglChooseConfig(self.dpy, &cfg_attrs, &cfg, 1, &n) == 0 or n < 1) return self.refuse("eglChooseConfig", .{});
        _ = a.eglBindAPI(gles.EGL_OPENGL_ES_API);
        const ctx_attrs = [_]gles.EGLint{ gles.EGL_CONTEXT_CLIENT_VERSION, 2, gles.EGL_NONE };
        self.ctx = a.eglCreateContext(self.dpy, cfg, null, &ctx_attrs);
        if (self.ctx == null) return self.refuse("eglCreateContext", .{});
        const exts = if (a.eglQueryString(self.dpy, gles.EGL_EXTENSIONS)) |e| std.mem.span(e) else "";
        if (std.mem.indexOf(u8, exts, "EGL_KHR_surfaceless_context") == null) {
            const pb_attrs = [_]gles.EGLint{ gles.EGL_WIDTH, 1, gles.EGL_HEIGHT, 1, gles.EGL_NONE };
            self.pbuffer = a.eglCreatePbufferSurface(self.dpy, cfg, &pb_attrs);
            if (self.pbuffer == null) return self.refuse("eglCreatePbufferSurface", .{});
        }
        if (a.eglMakeCurrent(self.dpy, self.pbuffer, self.pbuffer, self.ctx) == 0) return self.refuse("eglMakeCurrent", .{});
        return true;
    }

    fn compile(self: *RealGpu, kind: u32, src: [*:0]const u8) ?u32 {
        const a = &self.api;
        const s = a.glCreateShader(kind);
        a.glShaderSource(s, 1, &src, null);
        a.glCompileShader(s);
        var status: i32 = 0;
        a.glGetShaderiv(s, gles.GL_COMPILE_STATUS, &status);
        return if (status != 0) s else null;
    }

    fn setupProgram(self: *RealGpu) bool {
        const a = &self.api;
        const vs = self.compile(gles.GL_VERTEX_SHADER, vs_src) orelse return self.refuse("vertex shader", .{});
        const fs = self.compile(gles.GL_FRAGMENT_SHADER, fs_src) orelse return self.refuse("fragment shader", .{});
        self.program = a.glCreateProgram();
        a.glAttachShader(self.program, vs);
        a.glAttachShader(self.program, fs);
        a.glBindAttribLocation(self.program, 0, "a_pos");
        a.glBindAttribLocation(self.program, 1, "a_uv");
        a.glLinkProgram(self.program);
        var status: i32 = 0;
        a.glGetProgramiv(self.program, gles.GL_LINK_STATUS, &status);
        if (status == 0) return self.refuse("program link", .{});
        a.glUseProgram(self.program);
        self.u_rect = a.glGetUniformLocation(self.program, "u_rect");
        self.u_shade = a.glGetUniformLocation(self.program, "u_shade");
        self.u_flip = a.glGetUniformLocation(self.program, "u_flip");
        // Row 0 in memory is the top of the screen for the engine but the bottom for GL.
        a.glUniform1f(self.u_flip, -1.0);
        a.glVertexAttribPointer(0, 2, gles.GL_FLOAT, 0, 16, &quad_vertices);
        a.glVertexAttribPointer(1, 2, gles.GL_FLOAT, 0, 16, @ptrCast(&quad_vertices[2]));
        a.glEnableVertexAttribArray(0);
        a.glEnableVertexAttribArray(1);
        a.glViewport(0, 0, SCREEN_WIDTH, SCREEN_HEIGHT);
        return true;
    }

    fn openRw(path: [*:0]const u8) i32 {
        const rc = linux.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        return if (ok(rc)) @intCast(rc) else -1;
    }

    /// Reserves a transparent page after the launcher's two and checks that fbdev's layer sits
    /// above ours with per-pixel alpha, so frames show through that page.
    fn setupDisplay(self: *RealGpu) bool {
        self.disp_fd = openRw("/dev/disp");
        if (self.disp_fd < 0) return self.refuse("open /dev/disp", .{});
        const fb0 = disp.getLayer(self.disp_fd, disp.fb0_channel, disp.fb0_layer) catch return self.refuse("fb0 layer read", .{});
        if (!fb0.enable or fb0.info.alpha_mode != 0 or fb0.info.zorder <= out_zorder) return self.refuse("fb0 layer z={d} alpha_mode={d}", .{ fb0.info.zorder, fb0.info.alpha_mode });

        const fd = self.params.fd;
        if (!ok(linux.ioctl(fd, fb.FBIOGET_VSCREENINFO, @intFromPtr(&self.fb_var)))) return self.refuse("fb0 get var", .{});
        var fix: fb.FbFixScreenInfo = undefined;
        if (!ok(linux.ioctl(fd, fb.FBIOGET_FSCREENINFO, @intFromPtr(&fix)))) return self.refuse("fb0 get fix", .{});
        self.line_length = fix.line_length;
        if (self.line_length < SCREEN_STRIDE_BYTES or self.fb_var.yres != SCREEN_HEIGHT) return self.refuse("fb0 geometry", .{});
        self.original_virtual_rows = self.fb_var.yres_virtual;
        const rows = self.fb_var.yres;
        if (self.fb_var.yres_virtual < rows * 3) {
            var grown = self.fb_var;
            grown.yres_virtual = rows * 3;
            grown.activate = fb.FB_ACTIVATE_NOW;
            if (!ok(linux.ioctl(fd, fb.FBIOPUT_VSCREENINFO, @intFromPtr(&grown)))) return self.refuse("fb0 grow virtual", .{});
            self.grew = true;
            _ = linux.ioctl(fd, fb.FBIOGET_VSCREENINFO, @intFromPtr(&self.fb_var));
        }
        if (@as(u64, self.line_length) * rows * 3 > fix.smem_len) return self.refuse("fb0 memory", .{});
        self.reserved_yoffset = 2 * rows;
        const page = self.mapPage(2) orelse return self.refuse("fb0 map reserved page", .{});
        @memset(page, 0);
        _ = linux.munmap(page.ptr, page.len);
        return true;
    }

    fn mapPage(self: *RealGpu, index: u32) ?[]u8 {
        const len = @as(usize, self.line_length) * self.fb_var.yres;
        const m = linux.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, self.params.fd, @intCast(@as(usize, index) * len));
        if (!ok(m)) return null;
        const ptr: [*]u8 = @ptrFromInt(m);
        return ptr[0..len];
    }

    fn layerConfig(self: *const RealGpu, idx: u2, enable: bool) ?disp.LayerConfig2 {
        var cfg = disp.bufferLayer(.{
            .channel = out_channel,
            .layer_id = out_layer,
            .zorder = out_zorder,
            .alpha_mode = 1,
            .alpha_value = 255,
            .fd = self.outputs[idx].ion.fd,
            .format = .argb8888,
            .width = SCREEN_WIDTH,
            .height = SCREEN_HEIGHT,
            .screen = .{ .x = 0, .y = 0, .width = SCREEN_WIDTH, .height = SCREEN_HEIGHT },
        }) catch return null;
        cfg.enable = enable;
        return cfg;
    }

    fn setLayer(self: *RealGpu, cfg: disp.LayerConfig2) bool {
        _ = disp.shadowProtect(self.disp_fd, true) catch {};
        const set = if (disp.setLayers(self.disp_fd, &.{cfg})) true else |_| false;
        _ = disp.shadowProtect(self.disp_fd, false) catch {};
        return set;
    }

    fn readSys(buf: []u8) []const u8 {
        const rc = linux.open("/sys/class/disp/disp/attr/sys", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (!ok(rc)) return buf[0..0];
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        var len: usize = 0;
        while (len < buf.len) {
            const n = linux.read(fd, buf[len..].ptr, buf.len - len);
            if (!ok(n) or n == 0) break;
            len += n;
        }
        return buf[0..len];
    }

    /// Maps `idx` into the engine once while fb0 still covers it, as Plan 4's guard does: the
    /// layer is set, the kernel's table must show a buffer address, then the layer goes off.
    fn guard(self: *RealGpu, idx: u2) bool {
        const cfg = self.layerConfig(idx, true) orelse return false;
        if (!self.setLayer(cfg)) return false;
        self.layer_on = true;
        var buf: [8192]u8 = undefined;
        var addr = disp.sysLayerAddr(readSys(&buf), out_channel, out_layer);
        if (addr == null) {
            const req: linux.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
            _ = linux.nanosleep(&req, null);
            addr = disp.sysLayerAddr(readSys(&buf), out_channel, out_layer);
        }
        self.disableLayer();
        return addr != null and addr.? != 0;
    }

    fn setupOutputs(self: *RealGpu) bool {
        const a = &self.api;
        self.ion_fd = openRw("/dev/ion");
        if (self.ion_fd < 0) return self.refuse("open /dev/ion", .{});
        while (self.output_len < OUTPUT_COUNT) {
            const ion = disp.ionAlloc(self.ion_fd, SCREEN_BYTES, disp.heap_dma) catch return self.refuse("ion alloc", .{});
            const o = &self.outputs[self.output_len];
            o.* = .{ .ion = ion };
            self.output_len += 1;
            o.image = self.importImage(ion.fd, SCREEN_WIDTH, SCREEN_HEIGHT, SCREEN_STRIDE_BYTES) orelse return self.refuse("output import", .{});
            a.glGenTextures(1, &o.tex);
            a.glBindTexture(gles.GL_TEXTURE_2D, o.tex);
            a.glEGLImageTargetTexture2DOES(gles.GL_TEXTURE_2D, o.image);
            a.glGenFramebuffers(1, &o.fbo);
            a.glBindFramebuffer(gles.GL_FRAMEBUFFER, o.fbo);
            a.glFramebufferTexture2D(gles.GL_FRAMEBUFFER, gles.GL_COLOR_ATTACHMENT0, gles.GL_TEXTURE_2D, o.tex, 0);
            if (a.glCheckFramebufferStatus(gles.GL_FRAMEBUFFER) != gles.GL_FRAMEBUFFER_COMPLETE) return self.refuse("output fbo incomplete", .{});
            a.glClearColor(0, 0, 0, 1);
            a.glClear(gles.GL_COLOR_BUFFER_BIT);
        }
        a.glFinish();
        for (0..OUTPUT_COUNT) |i| if (!self.guard(@intCast(i))) return self.refuse("output guard {d}", .{i});
        return true;
    }

    fn importImage(self: *RealGpu, fd: i32, width: u32, height: u32, stride: u32) ?gles.Handle {
        if (fd < 0) return null;
        const attrs = [_]gles.EGLint{
            gles.EGL_WIDTH,                    @intCast(width),
            gles.EGL_HEIGHT,                   @intCast(height),
            gles.EGL_LINUX_DRM_FOURCC_EXT,     gles.DRM_FORMAT_ARGB8888,
            gles.EGL_DMA_BUF_PLANE0_FD_EXT,    fd,
            gles.EGL_DMA_BUF_PLANE0_OFFSET_EXT, 0,
            gles.EGL_DMA_BUF_PLANE0_PITCH_EXT, @intCast(stride),
            gles.EGL_NONE,
        };
        const image = self.api.eglCreateImageKHR(self.dpy, null, gles.EGL_LINUX_DMA_BUF_EXT, null, &attrs);
        return if (image == null) null else image;
    }

    fn destroyTexture(self: *RealGpu, e: gles_draw.Evicted) void {
        self.api.glDeleteTextures(1, &e.tex);
        if (e.image != 0) _ = self.api.eglDestroyImageKHR(self.dpy, @ptrFromInt(e.image));
    }

    fn applyRemovals(self: *RealGpu) void {
        var keys: [64]u64 = undefined;
        var len: usize = 0;
        var overflow = false;
        while (!removal_lock.tryLock()) std.atomic.spinLoopHint();
        len = removal_len;
        @memcpy(keys[0..len], removals[0..len]);
        overflow = removal_overflow;
        removal_len = 0;
        removal_overflow = false;
        removal_lock.unlock();
        for (keys[0..len]) |key| if (self.cache.remove(key)) |e| self.destroyTexture(e);
        if (overflow) {
            for (&self.cache.entries) |*e| if (e.used) {
                self.destroyTexture(.{ .tex = e.tex, .image = e.image });
                e.* = .{};
            };
        }
    }

    fn texture(self: *RealGpu, src: gles_draw.Src) ?u32 {
        if (self.cache.lookup(src.key)) |tex| {
            self.cache.pin(src.key);
            return tex;
        }
        const a = &self.api;
        const image = self.importImage(src.fd, src.width, src.height, src.stride_bytes) orelse return null;
        var tex: u32 = 0;
        a.glGenTextures(1, &tex);
        a.glBindTexture(gles.GL_TEXTURE_2D, tex);
        a.glTexParameteri(gles.GL_TEXTURE_2D, gles.GL_TEXTURE_MIN_FILTER, gles.GL_LINEAR);
        a.glTexParameteri(gles.GL_TEXTURE_2D, gles.GL_TEXTURE_MAG_FILTER, gles.GL_LINEAR);
        a.glTexParameteri(gles.GL_TEXTURE_2D, gles.GL_TEXTURE_WRAP_S, gles.GL_CLAMP_TO_EDGE);
        a.glTexParameteri(gles.GL_TEXTURE_2D, gles.GL_TEXTURE_WRAP_T, gles.GL_CLAMP_TO_EDGE);
        a.glEGLImageTargetTexture2DOES(gles.GL_TEXTURE_2D, image);
        const evicted = self.cache.insert(src.key, tex, @intFromPtr(image)) catch {
            self.spare[self.spare_len] = .{ .tex = tex, .image = @intFromPtr(image) };
            self.spare_len += 1;
            return tex;
        };
        if (evicted) |e| self.destroyTexture(e);
        self.cache.pin(src.key);
        return tex;
    }

    /// Draws `quads` into output `out_idx`; false on any GL error.
    pub fn render(self: *RealGpu, quads: []const Quad, out_idx: u2) bool {
        self.applyRemovals();
        const a = &self.api;
        a.glBindFramebuffer(gles.GL_FRAMEBUFFER, self.outputs[out_idx].fbo);
        a.glViewport(0, 0, SCREEN_WIDTH, SCREEN_HEIGHT);
        for (quads) |q| {
            const tex = self.texture(q.src) orelse {
                say("import failed key={d} fd={d} {d}x{d}", .{ q.src.key, q.src.fd, q.src.width, q.src.height });
                return false;
            };
            switch (q.blend) {
                .opaque_copy => a.glDisable(gles.GL_BLEND),
                .straight => {
                    a.glEnable(gles.GL_BLEND);
                    a.glBlendFunc(gles.GL_SRC_ALPHA, gles.GL_ONE_MINUS_SRC_ALPHA);
                },
                .premultiplied => {
                    a.glEnable(gles.GL_BLEND);
                    a.glBlendFunc(1, gles.GL_ONE_MINUS_SRC_ALPHA);
                },
            }
            a.glBindTexture(gles.GL_TEXTURE_2D, tex);
            a.glUniform4f(self.u_rect, q.x, q.y, q.w, q.h);
            a.glUniform2f(self.u_shade, @as(f32, @floatFromInt(q.brightness)) / 255.0, @as(f32, @floatFromInt(q.opacity)) / 255.0);
            a.glDrawArrays(gles.GL_TRIANGLE_STRIP, 0, 4);
        }
        const err = a.glGetError();
        if (err != gles.GL_NO_ERROR) {
            say("gl error 0x{x}", .{err});
            return false;
        }
        return true;
    }

    /// Waits for the frame's GPU work; false on a timeout, leaving the GPU undrained so a hung
    /// GPU cannot block the launcher.
    pub fn fenceWait(self: *RealGpu, timeout_ns: u64) bool {
        const a = &self.api;
        self.frames += 1;
        const sync = a.eglCreateSyncKHR(self.dpy, gles.EGL_SYNC_FENCE_KHR, null);
        a.glFlush();
        var done = false;
        if (sync != null) {
            // A sleep stops the launcher and suspends the GPU with a frame in flight, so the first
            // wait can time out on a healthy GPU; re-wait before declaring it hung.
            var waits: u8 = 0;
            while (!done and waits < 3) : (waits += 1) {
                done = a.eglClientWaitSyncKHR(self.dpy, sync, gles.EGL_SYNC_FLUSH_COMMANDS_BIT_KHR, timeout_ns) == gles.EGL_CONDITION_SATISFIED_KHR;
            }
            if (done and waits > 1) say("fence completed after {d} waits", .{waits});
            _ = a.eglDestroySyncKHR(self.dpy, sync);
        }
        if (self.fail_after) |n| if (self.frames > n) {
            say("ARGON_GLES_FAIL_AFTER={d} reached", .{n});
            done = false;
        };
        if (!done) {
            if (sync == null) say("fence unavailable", .{}) else say("fence timeout", .{});
            return false;
        }
        self.cache.unpinAll();
        for (self.spare[0..self.spare_len]) |e| self.destroyTexture(e);
        self.spare_len = 0;
        return true;
    }

    /// Puts output `out_idx` on screen and points fb0 at its transparent page.
    pub fn show(self: *RealGpu, out_idx: u2) bool {
        const cfg = self.layerConfig(out_idx, true) orelse return false;
        self.lockDisplay();
        defer self.display_lock.unlock();
        if (self.handed_back) {
            say("display handed back for shutdown; drawing on the CPU", .{});
            return false;
        }
        if (!self.setLayer(cfg)) {
            say("layer set failed errno={d}", .{disp.last_errno});
            return false;
        }
        self.layer_on = true;
        self.shown = out_idx;
        if (self.fb_var.yoffset != self.reserved_yoffset) {
            self.fb_var.yoffset = self.reserved_yoffset;
            self.fb_var.activate = fb.FB_ACTIVATE_VBL;
            if (!ok(linux.ioctl(self.params.fd, fb.FBIOPAN_DISPLAY, @intFromPtr(&self.fb_var)))) return false;
        }
        return true;
    }

    /// Blocks until the next vblank by panning fb0 to the page it already shows.
    pub fn waitVblank(self: *RealGpu) void {
        self.lockDisplay();
        var info = self.fb_var;
        self.display_lock.unlock();
        info.activate = fb.FB_ACTIVATE_VBL;
        _ = linux.ioctl(self.params.fd, fb.FBIOPAN_DISPLAY, @intFromPtr(&info));
    }

    fn disableLayer(self: *RealGpu) void {
        if (!self.layer_on) return;
        const cfg = self.layerConfig(0, false) orelse return;
        _ = self.setLayer(cfg);
        self.layer_on = false;
        // Disabling a layer can switch fbdev's layer off too (gate rule 4).
        const fb0 = disp.getLayer(self.disp_fd, disp.fb0_channel, disp.fb0_layer) catch return;
        if (!fb0.enable) _ = linux.ioctl(self.params.fd, fbioblank, 0);
    }

    /// Copies the shown frame into the launcher's front fb0 page, pans there, then switches the
    /// layer off, so the screen does not change and no output is on screen when its fd closes.
    pub fn hide(self: *RealGpu) void {
        if (self.disp_fd < 0) return;
        self.lockDisplay();
        defer self.display_lock.unlock();
        self.handBackLocked();
    }

    fn lockDisplay(self: *RealGpu) void {
        while (!self.display_lock.tryLock()) std.atomic.spinLoopHint();
    }

    /// Runs when the shutdown daemon asks for the screen (SIGUSR2): the shown frame goes into fb0
    /// so the animation starts from it, and the layer goes off. Only syscalls and copies run here;
    /// the worker thread blocks the signal, so the display lock cannot be held by this thread.
    fn handBackHandler(sig: linux.SIG) callconv(.c) void {
        _ = sig;
        const gpu = active_gpu.load(.acquire) orelse return;
        gpu.lockDisplay();
        defer gpu.display_lock.unlock();
        gpu.handBackLocked();
        // The launcher keeps running until the daemon stops it; no later frame may take the
        // screen back.
        gpu.handed_back = true;
    }

    fn installHandBack() void {
        // The worker thread never takes the signal; another thread runs the handler.
        var blocked = linux.sigemptyset();
        linux.sigaddset(&blocked, linux.SIG.USR2);
        _ = linux.sigprocmask(linux.SIG.BLOCK, &blocked, null);
        if (hand_back_installed) return;
        const sa: linux.Sigaction = .{ .handler = .{ .handler = handBackHandler }, .mask = linux.sigemptyset(), .flags = linux.SA.RESTART };
        if (@as(isize, @bitCast(linux.sigaction(linux.SIG.USR2, &sa, null))) >= 0) hand_back_installed = true;
    }

    fn handBackLocked(self: *RealGpu) void {
        if (self.shown) |idx| {
            if (self.mapPage(self.params.db_page.*)) |page| {
                const ion = self.outputs[idx].ion;
                var sync_flags: u64 = dma_buf_sync_read;
                _ = linux.ioctl(ion.fd, dma_buf_ioctl_sync, @intFromPtr(&sync_flags));
                for (0..SCREEN_HEIGHT) |row| {
                    const src = std.mem.bytesAsSlice(u32, ion.bytes[row * SCREEN_STRIDE_BYTES ..][0..SCREEN_STRIDE_BYTES]);
                    const dst = std.mem.bytesAsSlice(u32, page[row * self.line_length ..][0..SCREEN_STRIDE_BYTES]);
                    for (dst, src) |*d, s| d.* = s | 0xff000000;
                }
                sync_flags = dma_buf_sync_read | dma_buf_sync_end;
                _ = linux.ioctl(ion.fd, dma_buf_ioctl_sync, @intFromPtr(&sync_flags));
                _ = linux.munmap(page.ptr, page.len);
            }
            self.shown = null;
        }
        // Leave the transparent page even when the copy failed: a stale frame beats black.
        if (self.reserved_yoffset != 0 and self.fb_var.yoffset == self.reserved_yoffset) {
            self.fb_var.yoffset = @as(u32, self.params.db_page.*) * self.fb_var.yres;
            self.fb_var.activate = fb.FB_ACTIVATE_VBL;
            _ = linux.ioctl(self.params.fd, fb.FBIOPAN_DISPLAY, @intFromPtr(&self.fb_var));
        }
        self.disableLayer();
    }

    /// Destroys every GL and EGL object, then frees the outputs and closes the devices.
    pub fn destroy(self: *RealGpu) void {
        display_memory.on_free = null;
        // Wait out a running handler before the outputs it copies from go away.
        self.lockDisplay();
        active_gpu.store(null, .release);
        self.display_lock.unlock();
        if (self.dpy != null and self.ctx != null) {
            self.disableLayer();
            for (&self.cache.entries) |*e| if (e.used) self.destroyTexture(.{ .tex = e.tex, .image = e.image });
            self.cache = .{};
            for (self.outputs[0..self.output_len]) |o| {
                if (o.fbo != 0) self.api.glDeleteFramebuffers(1, &o.fbo);
                if (o.tex != 0) self.destroyTexture(.{ .tex = o.tex, .image = @intFromPtr(o.image) });
            }
            self.api.glFinish();
            _ = self.api.eglMakeCurrent(self.dpy, null, null, null);
            if (self.pbuffer != null) _ = self.api.eglDestroySurface(self.dpy, self.pbuffer);
            _ = self.api.eglDestroyContext(self.dpy, self.ctx);
            _ = self.api.eglTerminate(self.dpy);
        }
        for (self.outputs[0..self.output_len]) |o| disp.ionFree(self.ion_fd, o.ion);
        self.output_len = 0;
        if (self.grew) {
            var info: fb.FbVarScreenInfo = undefined;
            if (ok(linux.ioctl(self.params.fd, fb.FBIOGET_VSCREENINFO, @intFromPtr(&info)))) {
                info.yres_virtual = self.original_virtual_rows;
                info.activate = fb.FB_ACTIVATE_NOW;
                _ = linux.ioctl(self.params.fd, fb.FBIOPUT_VSCREENINFO, @intFromPtr(&info));
            }
            self.grew = false;
        }
        if (self.ion_fd >= 0) _ = linux.close(self.ion_fd);
        if (self.disp_fd >= 0) _ = linux.close(self.disp_fd);
        self.* = .{ .params = self.params };
    }
};
