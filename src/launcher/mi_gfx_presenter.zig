//! Owns the launcher's optional MI GFX presentation buffers and worker jobs.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");
const fb_mod = @import("fb");
const mi_gfx_backend = @import("mi_gfx_backend");
const art_frame_plan = @import("art_frame_plan");
const z2d = @import("z2d");

const SCREEN_WIDTH: u32 = device.config.screen_width;
const SCREEN_HEIGHT: u32 = device.config.screen_height;
const Geometry = struct { stride_bytes: u32, pixel_bytes: u32, allocation_bytes: u32 };

fn presentationGeometry(width: u32, height: u32, bytes_per_pixel: u32) ?Geometry {
    if (height == 0) return null;
    const stride_bytes = mi_gfx_backend.strideBytes(bytes_per_pixel, width) orelse return null;
    const pixel_bytes = std.math.mul(u32, stride_bytes, height) catch return null;
    const allocation_bytes = mi_gfx_backend.allocationBytes(pixel_bytes) orelse return null;
    return .{ .stride_bytes = stride_bytes, .pixel_bytes = pixel_bytes, .allocation_bytes = allocation_bytes };
}

const SCREEN_GEOMETRY = presentationGeometry(SCREEN_WIDTH, SCREEN_HEIGHT, device.config.bytes_per_pixel) orelse
    @compileError("invalid physical display geometry");
const SCREEN_STRIDE_BYTES = SCREEN_GEOMETRY.stride_bytes;
const SCREEN_PIXEL_BYTES = SCREEN_GEOMETRY.pixel_bytes;
const MMA_BYTES = SCREEN_GEOMETRY.allocation_bytes;
const SLOT_COUNT: usize = 2;
const COMPLETION_CAPACITY: usize = 4;
const PHYSICAL_ADDRESS_ALIGNMENT: u64 = 16;

fn pageFromVarInfo(info: fb_mod.FbVarScreenInfo) ?u1 {
    if (info.yres == 0 or info.yoffset % info.yres != 0) return null;
    const page = info.yoffset / info.yres;
    if (page > 1) return null;
    return @intCast(page);
}

fn pageFromRebaseResult(ioctl_result: isize, info: fb_mod.FbVarScreenInfo) ?u1 {
    if (ioctl_result < 0) return null;
    return pageFromVarInfo(info);
}

fn validDestination(
    base: u64,
    page: u1,
    yres: u32,
    line_length: u32,
    mapped_size: usize,
    framebuffer_size: u32,
) bool {
    return validDestinationForGeometry(base, page, yres, line_length, mapped_size, framebuffer_size, SCREEN_HEIGHT, SCREEN_GEOMETRY);
}

fn validDestinationForGeometry(
    base: u64,
    page: u1,
    yres: u32,
    line_length: u32,
    mapped_size: usize,
    framebuffer_size: u32,
    screen_height: u32,
    geometry: Geometry,
) bool {
    if (base == 0 or yres != screen_height or line_length != geometry.stride_bytes) return false;
    const page_bytes = std.math.mul(u64, @as(u64, yres), @as(u64, line_length)) catch return false;
    if (page_bytes < geometry.pixel_bytes) return false;
    const page_offset = std.math.mul(u64, page, page_bytes) catch return false;
    const end_offset = std.math.add(u64, page_offset, @as(u64, geometry.pixel_bytes)) catch return false;
    if (end_offset > @as(u64, framebuffer_size) or end_offset > @as(u64, mapped_size)) return false;
    const destination = std.math.add(u64, base, page_offset) catch return false;
    return destination != 0 and destination % PHYSICAL_ADDRESS_ALIGNMENT == 0;
}

const SlotState = enum {
    free,
    rendering,
    pending,
    in_flight,
    awaiting_discard,
};

const PresenterState = struct {
    slots: [SLOT_COUNT]SlotState,
    displayed_page: u1 = 0,
    pending_page: ?u1 = null,
    pending_slot: ?u1 = null,
    in_flight_page: ?u1 = null,
    hardware_enabled: bool = true,
    runtime_failed: bool = false,
    coalesced: u32 = 0,
    failed: u32 = 0,

    fn init() PresenterState {
        return .{ .slots = .{ .free, .free } };
    }

    fn acquireSlot(self: *PresenterState) ?u1 {
        for (&self.slots, 0..) |*slot_state, index| {
            if (slot_state.* == .free) {
                slot_state.* = .rendering;
                return @intCast(index);
            }
        }
        return null;
    }

    fn cancelSlot(self: *PresenterState, slot: u1) void {
        if (self.slots[slot] == .rendering) self.slots[slot] = .free;
    }

    fn nextDestinationPage(self: *const PresenterState) u1 {
        if (self.in_flight_page == null and self.pending_page == null) {
            return self.displayed_page ^ 1;
        }
        return self.displayed_page;
    }

    fn replacePending(self: *PresenterState, slot: u1, page: u1) ?u1 {
        var replaced = self.pending_slot;
        if (replaced == null) {
            for (&self.slots, 0..) |*slot_state, index| {
                if (slot_state.* == .pending) {
                    replaced = @intCast(index);
                    break;
                }
            }
        }
        if (replaced) |old_slot| {
            self.slots[old_slot] = .awaiting_discard;
            self.coalesced += 1;
        }
        self.slots[slot] = .pending;
        self.pending_page = page;
        self.pending_slot = slot;
        return replaced;
    }

    fn releaseDiscarded(self: *PresenterState, slot: u1) void {
        if (self.slots[slot] == .awaiting_discard) self.slots[slot] = .free;
    }

    fn completeJob(self: *PresenterState, slot: u1, page: u1) void {
        if (self.slots[slot] != .in_flight) return;
        self.slots[slot] = .free;
        if (self.in_flight_page == page) self.in_flight_page = null;
        self.displayed_page = page;
    }

    fn failJob(self: *PresenterState, slot: u1) void {
        self.runtime_failed = true;
        self.hardware_enabled = false;
        self.failed += 1;
        self.slots[slot] = .free;
        self.in_flight_page = null;
    }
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

/// Gives the writable z2d surface and physical source address for one frame.
pub const Lease = struct {
    /// Identifies the owned MMA slot.
    slot: u1,
    /// Points to the external-buffer z2d surface for the slot.
    surface: *z2d.Surface,
    /// Points to the surface pixels as 32-bit words.
    pixels: []u32,
    /// Gives the physical address of the slot's MMA allocation.
    source_padd: u64,
    /// Points to the transparent foreground surface for the slot.
    foreground_surface: *z2d.Surface,
    /// Points to the foreground pixels as 32-bit words.
    foreground_pixels: []u32,
    /// Gives the physical address of the foreground MMA allocation.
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
    /// Gives MI GFX submission duration.
    hardware_submit_ns: u64,
    /// Gives MI GFX fence wait duration.
    fence_ns: u64,
    /// Gives framebuffer page-pan duration.
    pan_ns: u64,
    /// Gives the timestamp after the page pan completed.
    frame_end_ns: i64,
};

/// Reports bounded presenter jobs that were coalesced or failed.
pub const Counters = struct {
    /// Counts pending jobs replaced by newer frames.
    coalesced: u32 = 0,
    /// Counts runtime hardware failures.
    failed: u32 = 0,
};

const JobContext = struct {
    presenter: *Presenter,
    slot: u1,
    destination_page: u1,
    buffer: *mi_gfx_backend.MmaBuffer,
    foreground_buffer: *mi_gfx_backend.MmaBuffer,
    info: SubmitInfo,
    plan: art_frame_plan.Plan = .{},
    layered: bool = false,
    accepted_command: bool = false,
    undrained_command: bool = false,
    timing: fb_mod.BlitTiming = .{},
    failed: bool = false,
};

/// Owns two external z2d surfaces and their asynchronous MI GFX jobs.
pub const Presenter = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    fd: i32,
    db_enabled: bool,
    var_info: *fb_mod.FbVarScreenInfo,
    db_page: *u1,

    worker: fb_mod.BlitThread,
    fixed: fb_mod.FbFixScreenInfo = undefined,
    mapped_ptr: ?[*]u8 = null,
    mapped_size: usize = 0,
    mma: [SLOT_COUNT]mi_gfx_backend.MmaBuffer = undefined,
    mma_owned: [SLOT_COUNT]bool = .{ false, false },
    foreground_mma: [SLOT_COUNT]mi_gfx_backend.MmaBuffer = undefined,
    foreground_mma_owned: [SLOT_COUNT]bool = .{ false, false },
    surfaces: [SLOT_COUNT]z2d.Surface = undefined,
    foreground_surfaces: [SLOT_COUNT]z2d.Surface = undefined,
    jobs: [SLOT_COUNT]JobContext = undefined,
    quarantine: [SLOT_COUNT]art_frame_plan.Plan = .{ .{}, .{} },
    quarantine_len: usize = 0,
    gfx_opened: bool = false,
    started: bool = false,

    lifecycle_mutex: std.Io.Mutex = .init,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    state: PresenterState,
    completions: [COMPLETION_CAPACITY]Completion = undefined,
    completion_head: usize = 0,
    completion_len: usize = 0,

    /// Creates an inactive presenter that borrows framebuffer configuration pointers.
    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        fd: i32,
        db_enabled: bool,
        var_info: *fb_mod.FbVarScreenInfo,
        db_page: *u1,
    ) Presenter {
        _ = device;
        var state = PresenterState.init();
        state.hardware_enabled = false;
        return .{
            .allocator = allocator,
            .io = io,
            .fd = fd,
            .db_enabled = db_enabled,
            .var_info = var_info,
            .db_page = db_page,
            .worker = .{ .io = io },
            .state = state,
        };
    }

    fn envEnabled() bool {
        const value = std.c.getenv("ARGON_LAUNCHER_MI_GFX") orelse return true;
        return std.mem.eql(u8, std.mem.span(value), "1");
    }

    fn setupGeometry(self: *Presenter) bool {
        if (!self.db_enabled or self.var_info.xres != SCREEN_WIDTH or
            self.var_info.yres != SCREEN_HEIGHT or self.var_info.bits_per_pixel != 32)
        {
            return false;
        }
        if (comptime builtin.os.tag != .linux) return false;

        var fixed: fb_mod.FbFixScreenInfo = undefined;
        const result = linux.ioctl(self.fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&fixed));
        if (@as(isize, @bitCast(result)) < 0 or fixed.smem_start == 0 or
            fixed.line_length != SCREEN_STRIDE_BYTES or self.var_info.yres_virtual < SCREEN_HEIGHT * 2)
        {
            return false;
        }

        const mapped_size = fb_mod.mappedFramebufferBytes(self.var_info.*, fixed) orelse return false;
        const page_size = std.math.mul(
            usize,
            @as(usize, self.var_info.yres),
            @as(usize, fixed.line_length),
        ) catch return false;
        const required_size = std.math.mul(usize, page_size, SLOT_COUNT) catch return false;
        if (mapped_size < required_size) return false;

        self.fixed = fixed;
        self.mapped_size = mapped_size;
        return true;
    }

    fn mapFramebuffer(self: *Presenter) bool {
        if (comptime builtin.os.tag != .linux) return false;
        const raw = linux.mmap(
            null,
            self.mapped_size,
            linux.PROT{ .READ = true, .WRITE = true },
            .{ .TYPE = .SHARED },
            self.fd,
            0,
        );
        if (raw >= std.math.maxInt(usize) - 4095) return false;
        const pointer: [*]u8 = @ptrFromInt(raw);
        if (@intFromPtr(pointer) % @alignOf(z2d.pixel.ARGB) != 0) {
            _ = linux.munmap(pointer, self.mapped_size);
            return false;
        }
        self.mapped_ptr = @ptrCast(pointer);
        return true;
    }

    fn freeResources(self: *Presenter) void {
        for (&self.mma, 0..) |*buffer, slot| {
            if (self.mma_owned[slot]) {
                mi_gfx_backend.freeMma(buffer);
                buffer.* = undefined;
                self.mma_owned[slot] = false;
                self.surfaces[slot] = undefined;
            }
            if (self.foreground_mma_owned[slot]) {
                mi_gfx_backend.freeMma(&self.foreground_mma[slot]);
                self.foreground_mma[slot] = undefined;
                self.foreground_mma_owned[slot] = false;
                self.foreground_surfaces[slot] = undefined;
            }
        }
        if (self.mapped_ptr) |pointer| {
            if (comptime builtin.os.tag == .linux) _ = linux.munmap(pointer, self.mapped_size);
            self.mapped_ptr = null;
            self.mapped_size = 0;
        }
        if (self.gfx_opened) {
            mi_gfx_backend.close();
            self.gfx_opened = false;
        }
        self.releaseQuarantine();
    }

    /// Releases sources retained after an MI GFX fence could not be confirmed.
    fn releaseQuarantine(self: *Presenter) void {
        for (self.quarantine[0..self.quarantine_len]) |*plan| plan.release();
        self.quarantine_len = 0;
    }

    fn setupMma(self: *Presenter) bool {
        if (!mi_gfx_backend.loadLibs()) return false;
        if (!mi_gfx_backend.open()) return false;
        self.gfx_opened = true;

        for (&self.mma, 0..) |*buffer, slot| {
            buffer.* = mi_gfx_backend.allocMma(MMA_BYTES) orelse return false;
            self.mma_owned[slot] = true;

            const bytes = mi_gfx_backend.mappedSlice(buffer);
            if (bytes.len < SCREEN_PIXEL_BYTES or @intFromPtr(bytes.ptr) % @alignOf(z2d.pixel.ARGB) != 0) return false;
            const aligned_bytes: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(bytes);
            const pixels = std.mem.bytesAsSlice(
                z2d.pixel.ARGB,
                aligned_bytes[0..@intCast(SCREEN_PIXEL_BYTES)],
            );
            self.surfaces[slot] = z2d.Surface.initBuffer(
                .image_surface_argb,
                null,
                pixels,
                @intCast(SCREEN_WIDTH),
                @intCast(SCREEN_HEIGHT),
            );

            self.foreground_mma[slot] = mi_gfx_backend.allocMma(MMA_BYTES) orelse return false;
            self.foreground_mma_owned[slot] = true;
            const foreground_bytes = mi_gfx_backend.mappedSlice(&self.foreground_mma[slot]);
            if (foreground_bytes.len < SCREEN_PIXEL_BYTES or
                @intFromPtr(foreground_bytes.ptr) % @alignOf(z2d.pixel.ARGB) != 0) return false;
            const aligned_foreground: []align(@alignOf(z2d.pixel.ARGB)) u8 = @alignCast(foreground_bytes);
            const foreground_pixels = std.mem.bytesAsSlice(
                z2d.pixel.ARGB,
                aligned_foreground[0..@intCast(SCREEN_PIXEL_BYTES)],
            );
            self.foreground_surfaces[slot] = z2d.Surface.initBuffer(
                .image_surface_argb,
                null,
                foreground_pixels,
                @intCast(SCREEN_WIDTH),
                @intCast(SCREEN_HEIGHT),
            );
        }
        return true;
    }

    fn setupFailed(self: *Presenter) void {
        self.mutex.lockUncancelable(self.io);
        self.state.hardware_enabled = false;
        self.mutex.unlock(self.io);
        self.freeResources();
    }

    fn rebaseDisplayedPage(self: *Presenter) bool {
        if (!self.db_enabled or comptime builtin.os.tag != .linux) return true;

        var info = self.var_info.*;
        const result = linux.ioctl(self.fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(&info));
        const page = pageFromRebaseResult(@as(isize, @bitCast(result)), info) orelse return false;

        self.var_info.* = info;
        self.mutex.lockUncancelable(self.io);
        self.state.displayed_page = page;
        self.db_page.* = page;
        self.mutex.unlock(self.io);
        return true;
    }

    /// Attempts framebuffer mapping, MI GFX setup, and worker startup when enabled.
    pub fn start(self: *Presenter) void {
        self.lifecycle_mutex.lockUncancelable(self.io);
        defer self.lifecycle_mutex.unlock(self.io);

        self.mutex.lockUncancelable(self.io);
        const already_started = self.started;
        const runtime_failed = self.state.runtime_failed;
        if (!already_started and !runtime_failed and envEnabled()) {
            self.state.hardware_enabled = false;
        }
        self.mutex.unlock(self.io);
        if (already_started or runtime_failed or !envEnabled()) return;
        if (!self.rebaseDisplayedPage()) {
            self.setupFailed();
            return;
        }
        if (!self.setupGeometry()) return;
        if (!self.mapFramebuffer()) {
            self.setupFailed();
            return;
        }
        if (!self.setupMma()) {
            self.setupFailed();
            return;
        }
        if (!self.worker.start(self.fd, self.var_info.*, self.io)) {
            self.setupFailed();
            return;
        }
        self.mutex.lockUncancelable(self.io);
        self.state.hardware_enabled = true;
        self.started = true;
        self.mutex.unlock(self.io);
    }

    /// Reports whether the presenter can accept a hardware frame.
    pub fn enabled(self: *const Presenter) bool {
        const mutable = @constCast(self);
        mutable.lifecycle_mutex.lockUncancelable(mutable.io);
        mutable.mutex.lockUncancelable(mutable.io);
        const result = mutable.started and mutable.state.hardware_enabled;
        mutable.mutex.unlock(mutable.io);
        mutable.lifecycle_mutex.unlock(mutable.io);
        return result;
    }

    /// Acquires a writable external surface, waiting for a free slot as needed.
    pub fn acquire(self: *Presenter) ?Lease {
        self.lifecycle_mutex.lockUncancelable(self.io);
        self.mutex.lockUncancelable(self.io);
        var slot: ?u1 = null;
        while (self.state.hardware_enabled) {
            self.promoteWorkerJob();
            slot = self.state.acquireSlot();
            if (slot != null) break;
            self.cond.waitUncancelable(self.io, &self.mutex);
        }
        if (!self.state.hardware_enabled or slot == null) {
            self.mutex.unlock(self.io);
            self.lifecycle_mutex.unlock(self.io);
            return null;
        }
        const acquired_slot = slot.?;
        self.mutex.unlock(self.io);

        const surface_pixels = self.surfaces[acquired_slot].image_surface_argb.buf;
        const lease = Lease{
            .slot = acquired_slot,
            .surface = &self.surfaces[acquired_slot],
            .pixels = @ptrCast(surface_pixels),
            .source_padd = self.mma[acquired_slot].padd,
            .foreground_surface = &self.foreground_surfaces[acquired_slot],
            .foreground_pixels = @ptrCast(self.foreground_surfaces[acquired_slot].image_surface_argb.buf),
            .foreground_padd = self.foreground_mma[acquired_slot].padd,
        };
        self.lifecycle_mutex.unlock(self.io);
        return lease;
    }

    /// Returns an unsubmitted rendering lease to the free-slot pool.
    pub fn cancel(self: *Presenter, lease: Lease) void {
        self.lifecycle_mutex.lockUncancelable(self.io);
        self.mutex.lockUncancelable(self.io);
        self.state.cancelSlot(lease.slot);
        self.cond.signal(self.io);
        self.mutex.unlock(self.io);
        self.lifecycle_mutex.unlock(self.io);
    }

    fn duration(end_ns: i64, start_ns: i64) u64 {
        if (end_ns <= start_ns) return 0;
        return @intCast(end_ns - start_ns);
    }

    fn publishCompletion(self: *Presenter, completion: Completion) void {
        if (self.completion_len == COMPLETION_CAPACITY) {
            self.completion_head = (self.completion_head + 1) % COMPLETION_CAPACITY;
            self.completion_len -= 1;
        }
        const tail = (self.completion_head + self.completion_len) % COMPLETION_CAPACITY;
        self.completions[tail] = completion;
        self.completion_len += 1;
    }

    fn failSubmission(self: *Presenter, slot: u1) void {
        self.state.runtime_failed = true;
        self.state.hardware_enabled = false;
        self.state.failed += 1;
        self.state.cancelSlot(slot);
        self.cond.signal(self.io);
    }

    fn promoteWorkerJob(self: *Presenter) void {
        const active_context = self.worker.in_flight_context.load(.acquire);
        if (active_context == 0 or self.state.in_flight_page != null) return;
        const pending_slot = self.state.pending_slot orelse return;
        const pending_job = &self.jobs[pending_slot];
        if (active_context != @intFromPtr(pending_job)) return;
        if (self.state.slots[pending_slot] != .pending) return;

        const page = self.worker.in_flight_page.load(.acquire);
        if (page < 0) return;
        const active_page: u1 = @intCast(page);
        if (pending_job.destination_page != active_page or self.state.pending_page != @as(?u1, active_page)) return;

        self.state.slots[pending_slot] = .in_flight;
        self.state.pending_page = null;
        self.state.pending_slot = null;
        self.state.in_flight_page = active_page;
    }

    /// Flushes the used portion of one launcher MMA source buffer.
    fn flushJobSource(context: *anyopaque, used_bytes: u32) callconv(.c) void {
        const job: *JobContext = @ptrCast(@alignCast(context));
        mi_gfx_backend.flushMma(job.buffer, used_bytes);
    }

    fn physicalLayerPosition(rect: art_frame_plan.Rect) ?struct { x: i32, y: i32 } {
        if (rect.width == 0 or rect.height == 0) return null;
        const x = @as(i64, SCREEN_WIDTH) - @as(i64, rect.x) - @as(i64, @intCast(rect.width));
        const y = @as(i64, SCREEN_HEIGHT) - @as(i64, rect.y) - @as(i64, @intCast(rect.height));
        if (x < std.math.minInt(i32) or x > std.math.maxInt(i32) or
            y < std.math.minInt(i32) or y > std.math.maxInt(i32)) return null;
        return .{ .x = @intCast(x), .y = @intCast(y) };
    }

    fn validLayerPlan(plan: *const art_frame_plan.Plan) bool {
        if (!plan.valid or plan.len > art_frame_plan.MAX_LAYER_OPS) return false;
        if (plan.background) |background| {
            const buffer = background.mma orelse return false;
            if (background.physicalAddress() != buffer.padd or background.width != SCREEN_WIDTH or
                background.height != SCREEN_HEIGHT or background.stride_bytes != SCREEN_STRIDE_BYTES) return false;
            if (!mi_gfx_backend.isValidSurface(.{
                .padd = buffer.padd,
                .width = background.width,
                .height = background.height,
                .stride_bytes = background.stride_bytes,
                .format = .argb8888,
            }, buffer.alloc_bytes)) return false;
        }
        for (plan.ops[0..@intCast(plan.len)]) |op| {
            const buffer = op.source.mma orelse return false;
            const physical_address = op.source.physicalAddress() orelse return false;
            if (physical_address != buffer.padd or
                physicalLayerPosition(op.logical_rect) == null) return false;
            const source = mi_gfx_backend.Surface{
                .padd = buffer.padd,
                .width = op.source.width,
                .height = op.source.height,
                .stride_bytes = op.source.stride_bytes,
                .format = .argb8888,
            };
            if (!mi_gfx_backend.isValidSurface(source, buffer.alloc_bytes)) return false;
        }
        return true;
    }

    fn submitLayerOp(job: *JobContext, op: art_frame_plan.LayerOp, dst_padd: u64, last_fence: *?u16) i32 {
        const source_buffer = op.source.mma orelse return -1;
        const position = physicalLayerPosition(op.logical_rect) orelse return -1;
        const rotation: mi_gfx_backend.Rotation = switch (op.source_orientation) {
            .software_rotated => .none,
            .card_local => .rotate_180,
        };
        var fence: u16 = 0;
        const result = mi_gfx_backend.submitArgb8888BlendAtFromAddr(
            source_buffer.padd,
            dst_padd,
            op.source.width,
            op.source.height,
            op.source.stride_bytes,
            position.x,
            position.y,
            op.logical_rect.width,
            op.logical_rect.height,
            rotation,
            &fence,
        );
        if (result != 0) {
            if (last_fence.*) |accepted_fence| {
                if (mi_gfx_backend.waitFence(accepted_fence) == 0) job.undrained_command = false;
            }
            return result;
        }
        job.accepted_command = true;
        job.undrained_command = true;
        last_fence.* = fence;
        return 0;
    }

    /// Submits the base, content layers, foreground, then any explicitly topmost layers.
    fn submitLayeredJob(context: *anyopaque, dst_padd: u64) callconv(.c) i32 {
        const job: *JobContext = @ptrCast(@alignCast(context));
        if (!job.layered or !validLayerPlan(&job.plan)) return -1;

        for (job.plan.ops[0..@intCast(job.plan.len)]) |op| {
            if (!op.source.flushForGfx()) return -1;
        }
        const base_padd = if (job.plan.background) |background| blk: {
            if (!background.flushForGfx()) return -1;
            break :blk background.mma.?.padd;
        } else blk: {
            mi_gfx_backend.flushMma(job.buffer, SCREEN_PIXEL_BYTES);
            break :blk job.buffer.padd;
        };
        mi_gfx_backend.flushMma(job.foreground_buffer, SCREEN_PIXEL_BYTES);

        var last_fence: ?u16 = null;
        var fence: u16 = 0;
        const base_rc = mi_gfx_backend.submitArgb8888PrimaryFromAddr(
            base_padd,
            dst_padd,
            SCREEN_WIDTH,
            SCREEN_HEIGHT,
            SCREEN_STRIDE_BYTES,
            0,
            0,
            SCREEN_WIDTH,
            SCREEN_HEIGHT,
            .rotate_180,
            &fence,
        );
        if (base_rc != 0) return base_rc;
        job.accepted_command = true;
        job.undrained_command = true;
        last_fence = fence;

        for (job.plan.ops[0..@intCast(job.plan.len)]) |op| {
            if (op.phase != .before_foreground) continue;
            const layer_rc = submitLayerOp(job, op, dst_padd, &last_fence);
            if (layer_rc != 0) return layer_rc;
        }

        fence = 0;
        const foreground_rc = mi_gfx_backend.submitArgb8888BlendFromAddr(
            job.foreground_buffer.padd,
            dst_padd,
            SCREEN_WIDTH,
            SCREEN_HEIGHT,
            SCREEN_STRIDE_BYTES,
            0,
            0,
            SCREEN_WIDTH,
            SCREEN_HEIGHT,
            .rotate_180,
            &fence,
        );
        if (foreground_rc != 0) {
            if (last_fence) |accepted_fence| {
                if (mi_gfx_backend.waitFence(accepted_fence) == 0) job.undrained_command = false;
            }
            return foreground_rc;
        }
        job.accepted_command = true;
        job.undrained_command = true;
        last_fence = fence;

        for (job.plan.ops[0..@intCast(job.plan.len)]) |op| {
            if (op.phase != .after_foreground) continue;
            const layer_rc = submitLayerOp(job, op, dst_padd, &last_fence);
            if (layer_rc != 0) return layer_rc;
        }

        const final_fence = last_fence orelse return -1;
        const wait_rc = mi_gfx_backend.waitFence(final_fence);
        if (wait_rc == 0) job.undrained_command = false;
        return wait_rc;
    }

    /// Disables the presenter after a worker or MI GFX failure.
    fn onJobError(context: *anyopaque) callconv(.c) void {
        const job: *JobContext = @ptrCast(@alignCast(context));
        const presenter = job.presenter;
        job.failed = true;

        presenter.mutex.lockUncancelable(presenter.io);
        if (job.undrained_command and (job.plan.len > 0 or job.plan.background != null)) {
            std.debug.assert(presenter.quarantine_len < presenter.quarantine.len);
            presenter.quarantine[presenter.quarantine_len] = job.plan.take();
            presenter.quarantine_len += 1;
        }
        const active = presenter.worker.in_flight_context.load(.acquire) == @intFromPtr(job);
        if (active) {
            if (presenter.state.slots[job.slot] == .awaiting_discard) {
                presenter.state.slots[job.slot] = .in_flight;
                presenter.state.in_flight_page = job.destination_page;
            } else if (presenter.state.pending_slot == job.slot) {
                presenter.state.pending_slot = null;
                presenter.state.pending_page = null;
            }
            presenter.state.failJob(job.slot);
        } else {
            presenter.state.runtime_failed = true;
            presenter.state.hardware_enabled = false;
            presenter.state.failed += 1;
            if (presenter.state.pending_slot == job.slot) {
                presenter.state.pending_slot = null;
                presenter.state.pending_page = null;
                presenter.state.slots[job.slot] = .free;
            } else {
                presenter.state.releaseDiscarded(job.slot);
            }
        }
        presenter.cond.signal(presenter.io);
        presenter.mutex.unlock(presenter.io);
        presenter.worker.discardPending();
    }

    /// Releases a completed or discarded slot and publishes successful frames.
    fn onJobComplete(context: *anyopaque) callconv(.c) void {
        const job: *JobContext = @ptrCast(@alignCast(context));
        const presenter = job.presenter;

        job.plan.release();

        presenter.mutex.lockUncancelable(presenter.io);
        const active = !job.failed and presenter.worker.in_flight_context.load(.acquire) == @intFromPtr(job);
        if (active) {
            if (presenter.state.slots[job.slot] == .pending) {
                presenter.state.pending_page = null;
                presenter.state.pending_slot = null;
                presenter.state.slots[job.slot] = .in_flight;
                presenter.state.in_flight_page = job.destination_page;
            } else if (presenter.state.slots[job.slot] == .awaiting_discard) {
                presenter.state.slots[job.slot] = .in_flight;
                presenter.state.in_flight_page = job.destination_page;
            }
            presenter.state.completeJob(job.slot, job.destination_page);
            presenter.db_page.* = job.destination_page;
            presenter.publishCompletion(.{
                .frame_start_ns = job.info.frame_start_ns,
                .screen_kind = job.info.screen_kind,
                .acquire_wait_ns = job.info.acquire_wait_ns,
                .render_ns = duration(job.info.render_done_ns, job.info.frame_start_ns),
                .hardware_submit_ns = duration(
                    @intCast(job.timing.gfx_submit_done_ns),
                    @intCast(job.timing.worker_start_ns),
                ),
                .fence_ns = duration(
                    @intCast(job.timing.fence_done_ns),
                    @intCast(job.timing.gfx_submit_done_ns),
                ),
                .pan_ns = duration(
                    @intCast(job.timing.pan_done_ns),
                    @intCast(job.timing.fence_done_ns),
                ),
                .frame_end_ns = @intCast(job.timing.pan_done_ns),
            });
        } else if (presenter.state.pending_slot == job.slot) {
            presenter.state.pending_slot = null;
            presenter.state.pending_page = null;
            presenter.state.slots[job.slot] = .free;
        } else {
            presenter.state.releaseDiscarded(job.slot);
        }
        presenter.cond.signal(presenter.io);
        presenter.mutex.unlock(presenter.io);
    }

    /// Queues a full-screen source-to-framebuffer MI GFX job for a lease.
    pub fn submit(self: *Presenter, lease: Lease, info: SubmitInfo) bool {
        self.lifecycle_mutex.lockUncancelable(self.io);
        defer self.lifecycle_mutex.unlock(self.io);
        self.mutex.lockUncancelable(self.io);
        self.promoteWorkerJob();
        if (!self.state.hardware_enabled or self.state.slots[lease.slot] != .rendering) {
            self.failSubmission(lease.slot);
            self.mutex.unlock(self.io);
            return false;
        }

        const expected_pixels = @as(usize, SCREEN_PIXEL_BYTES) / @sizeOf(u32);
        const source = mi_gfx_backend.Surface{
            .padd = lease.source_padd,
            .width = SCREEN_WIDTH,
            .height = SCREEN_HEIGHT,
            .stride_bytes = SCREEN_STRIDE_BYTES,
            .format = .argb8888,
        };
        const destination_page = self.state.nextDestinationPage();
        const valid = lease.surface == &self.surfaces[lease.slot] and
            lease.source_padd == self.mma[lease.slot].padd and
            lease.pixels.len == expected_pixels and
            mi_gfx_backend.isValidSurface(source, MMA_BYTES) and
            validDestination(
                @intCast(self.fixed.smem_start),
                destination_page,
                self.var_info.yres,
                self.fixed.line_length,
                self.mapped_size,
                self.fixed.smem_len,
            );
        if (!valid) {
            self.failSubmission(lease.slot);
            self.mutex.unlock(self.io);
            return false;
        }
        const destination = mi_gfx_backend.pagePhysicalAddress(
            @intCast(self.fixed.smem_start),
            @intCast(destination_page),
            self.var_info.yres,
            self.fixed.line_length,
        );

        self.jobs[lease.slot] = .{
            .presenter = self,
            .slot = lease.slot,
            .destination_page = destination_page,
            .buffer = &self.mma[lease.slot],
            .foreground_buffer = &self.foreground_mma[lease.slot],
            .info = info,
        };
        if (self.state.in_flight_page == null and self.state.pending_page == null) {
            self.state.slots[lease.slot] = .in_flight;
            self.state.in_flight_page = destination_page;
        } else {
            _ = self.state.replacePending(lease.slot, destination_page);
        }

        self.mutex.unlock(self.io);
        self.worker.submit(@intCast(destination_page), .{
            .ptr = @ptrCast(lease.pixels.ptr),
            .len = lease.pixels.len * @sizeOf(u32),
            .gfx_src_padd = lease.source_padd,
            .gfx_submit_from_addr = mi_gfx_backend.submitArgb8888FromAddr,
            .gfx_wait = mi_gfx_backend.waitFence,
            .gfx_flush = flushJobSource,
            .gfx_flush_bytes = SCREEN_PIXEL_BYTES,
            .gfx_dst_padd = destination,
            .gfx_src_w = SCREEN_WIDTH,
            .gfx_src_h = SCREEN_HEIGHT,
            .gfx_src_stride = SCREEN_STRIDE_BYTES,
            .gfx_dst_x = 0,
            .gfx_dst_y = 0,
            .gfx_dst_w = SCREEN_WIDTH,
            .gfx_dst_h = SCREEN_HEIGHT,
            .gfx_context = &self.jobs[lease.slot],
            .gfx_on_error_ctx = onJobError,
            .gfx_on_complete_ctx = onJobComplete,
            .timing = &self.jobs[lease.slot].timing,
        });
        return true;
    }

    /// Queues a layered frame and transfers all layer-source references on success.
    pub fn submitLayered(
        self: *Presenter,
        lease: Lease,
        plan: *art_frame_plan.Plan,
        info: SubmitInfo,
    ) bool {
        self.lifecycle_mutex.lockUncancelable(self.io);
        defer self.lifecycle_mutex.unlock(self.io);
        self.mutex.lockUncancelable(self.io);
        self.promoteWorkerJob();
        if (!self.state.hardware_enabled or self.state.slots[lease.slot] != .rendering) {
            self.failSubmission(lease.slot);
            self.mutex.unlock(self.io);
            return false;
        }

        // A plan that cannot be composed is a software-fallback condition. Leave
        // the lease rendering and the references with the caller in that case.
        if (!validLayerPlan(plan)) {
            self.mutex.unlock(self.io);
            return false;
        }

        const expected_pixels = @as(usize, SCREEN_PIXEL_BYTES) / @sizeOf(u32);
        const base_source = mi_gfx_backend.Surface{
            .padd = lease.source_padd,
            .width = SCREEN_WIDTH,
            .height = SCREEN_HEIGHT,
            .stride_bytes = SCREEN_STRIDE_BYTES,
            .format = .argb8888,
        };
        const foreground_source = mi_gfx_backend.Surface{
            .padd = lease.foreground_padd,
            .width = SCREEN_WIDTH,
            .height = SCREEN_HEIGHT,
            .stride_bytes = SCREEN_STRIDE_BYTES,
            .format = .argb8888,
        };
        const destination_page = self.state.nextDestinationPage();
        const valid = lease.surface == &self.surfaces[lease.slot] and
            lease.source_padd == self.mma[lease.slot].padd and
            lease.pixels.len == expected_pixels and
            mi_gfx_backend.isValidSurface(base_source, MMA_BYTES) and
            lease.foreground_surface == &self.foreground_surfaces[lease.slot] and
            lease.foreground_padd == self.foreground_mma[lease.slot].padd and
            lease.foreground_pixels.len == expected_pixels and
            mi_gfx_backend.isValidSurface(foreground_source, MMA_BYTES) and
            validDestination(
                @intCast(self.fixed.smem_start),
                destination_page,
                self.var_info.yres,
                self.fixed.line_length,
                self.mapped_size,
                self.fixed.smem_len,
            );
        if (!valid) {
            self.failSubmission(lease.slot);
            self.mutex.unlock(self.io);
            return false;
        }
        const destination = mi_gfx_backend.pagePhysicalAddress(
            @intCast(self.fixed.smem_start),
            @intCast(destination_page),
            self.var_info.yres,
            self.fixed.line_length,
        );

        self.jobs[lease.slot] = .{
            .presenter = self,
            .slot = lease.slot,
            .destination_page = destination_page,
            .buffer = &self.mma[lease.slot],
            .foreground_buffer = &self.foreground_mma[lease.slot],
            .info = info,
            .plan = plan.take(),
            .layered = true,
        };
        if (self.state.in_flight_page == null and self.state.pending_page == null) {
            self.state.slots[lease.slot] = .in_flight;
            self.state.in_flight_page = destination_page;
        } else {
            _ = self.state.replacePending(lease.slot, destination_page);
        }

        self.mutex.unlock(self.io);
        self.worker.submit(@intCast(destination_page), .{
            .ptr = @ptrCast(lease.pixels.ptr),
            .len = lease.pixels.len * @sizeOf(u32),
            .gfx_src_padd = lease.source_padd,
            .gfx_submit_plan = submitLayeredJob,
            .gfx_dst_padd = destination,
            .gfx_context = &self.jobs[lease.slot],
            .gfx_on_error_ctx = onJobError,
            .gfx_on_complete_ctx = onJobComplete,
            .timing = &self.jobs[lease.slot].timing,
        });
        return true;
    }

    /// Copies completed frame samples into a caller-owned buffer.
    pub fn drainCompletions(self: *Presenter, out: []Completion) usize {
        self.mutex.lockUncancelable(self.io);
        const count = @min(out.len, self.completion_len);
        for (out[0..count], 0..) |*completion, index| {
            completion.* = self.completions[(self.completion_head + index) % COMPLETION_CAPACITY];
        }
        self.completion_head = (self.completion_head + count) % COMPLETION_CAPACITY;
        self.completion_len -= count;
        self.mutex.unlock(self.io);
        return count;
    }

    /// Returns and clears coalescing and failure counters.
    pub fn takeCounters(self: *Presenter) Counters {
        self.mutex.lockUncancelable(self.io);
        const counters = Counters{
            .coalesced = self.state.coalesced,
            .failed = self.state.failed,
        };
        self.state.coalesced = 0;
        self.state.failed = 0;
        self.mutex.unlock(self.io);
        return counters;
    }

    /// Waits for both queued and in-flight framebuffer jobs to finish.
    pub fn waitForIdle(self: *Presenter) void {
        self.lifecycle_mutex.lockUncancelable(self.io);
        self.worker.waitUntilIdle();
        self.lifecycle_mutex.unlock(self.io);
    }

    /// Stops the worker before unmapping the framebuffer or freeing MMA buffers.
    pub fn stop(self: *Presenter) void {
        self.lifecycle_mutex.lockUncancelable(self.io);
        self.worker.stop();
        self.mutex.lockUncancelable(self.io);
        self.state.hardware_enabled = false;
        self.state.pending_page = null;
        self.state.pending_slot = null;
        self.state.in_flight_page = null;
        self.started = false;
        self.mutex.unlock(self.io);
        self.freeResources();
        self.lifecycle_mutex.unlock(self.io);
    }

    /// Retries setup after a stop while enabled and no runtime failure occurred.
    pub fn @"resume"(self: *Presenter) void {
        self.lifecycle_mutex.lockUncancelable(self.io);
        self.mutex.lockUncancelable(self.io);
        const can_resume = !self.state.runtime_failed and envEnabled();
        self.mutex.unlock(self.io);
        self.lifecycle_mutex.unlock(self.io);
        if (can_resume) self.start();
    }

    /// Stops the worker and releases all presenter-owned resources.
    pub fn deinit(self: *Presenter) void {
        self.stop();
    }
};

test "presenter acquires both slots and returns them to free state" {
    var state = PresenterState.init();
    try std.testing.expectEqual(@as(?u1, 0), state.acquireSlot());
    try std.testing.expectEqual(@as(?u1, 1), state.acquireSlot());
    try std.testing.expectEqual(@as(?u1, null), state.acquireSlot());
    state.cancelSlot(0);
    try std.testing.expectEqual(@as(?u1, 0), state.acquireSlot());
}

test "presenter chooses the opposite page for an idle submission" {
    var state = PresenterState.init();
    try std.testing.expectEqual(@as(u1, 1), state.nextDestinationPage());
    state.in_flight_page = 1;
    try std.testing.expectEqual(@as(u1, 0), state.nextDestinationPage());
}

test "failed completion disables hardware without changing displayed page" {
    var state = PresenterState.init();
    state.in_flight_page = 1;
    state.failJob(1);
    try std.testing.expect(!state.hardware_enabled);
    try std.testing.expectEqual(@as(u1, 0), state.displayed_page);
    try std.testing.expectEqual(@as(?u1, null), state.in_flight_page);
}

test "pending replacement reserves the old slot and increments coalesced count" {
    var state = PresenterState.init();
    state.slots[0] = .in_flight;
    state.in_flight_page = 1;
    state.slots[1] = .pending;
    state.pending_page = 0;
    state.pending_slot = 1;

    state.completeJob(0, 1);
    try std.testing.expectEqual(@as(?u1, 0), state.acquireSlot());
    try std.testing.expectEqual(@as(?u1, 1), state.replacePending(0, 0));
    try std.testing.expectEqual(@as(u32, 1), state.coalesced);
    try std.testing.expectEqual(SlotState.awaiting_discard, state.slots[1]);
    try std.testing.expectEqual(SlotState.pending, state.slots[0]);
    try std.testing.expectEqual(@as(?u1, 0), state.pending_page);
}

test "pending replacement keeps the old slot reserved until worker acknowledgement" {
    var state = PresenterState.init();
    state.slots[0] = .in_flight;
    state.in_flight_page = 1;
    state.slots[1] = .pending;
    state.pending_page = 0;
    state.pending_slot = 1;

    state.completeJob(0, 1);
    const replacement_slot = state.acquireSlot() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u1, 0), replacement_slot);
    try std.testing.expectEqual(@as(?u1, 1), state.replacePending(replacement_slot, 0));
    try std.testing.expectEqual(SlotState.awaiting_discard, state.slots[1]);
    try std.testing.expectEqual(@as(?u1, null), state.acquireSlot());

    state.releaseDiscarded(1);
    try std.testing.expectEqual(@as(?u1, 1), state.acquireSlot());
}

test "successful completion publishes the displayed page after the worker pan" {
    var state = PresenterState.init();
    state.slots[1] = .in_flight;
    state.in_flight_page = 1;

    state.completeJob(1, 1);

    try std.testing.expectEqual(@as(u1, 1), state.displayed_page);
    try std.testing.expectEqual(@as(?u1, null), state.in_flight_page);
    try std.testing.expectEqual(SlotState.free, state.slots[1]);
}

const LifecycleAction = enum { enabled, start, @"resume" };

const LifecycleTestContext = struct {
    presenter: *Presenter,
    action: LifecycleAction,
    started: *std.atomic.Value(bool),
    done: *std.atomic.Value(bool),
};

fn callLifecycleForTest(context: *LifecycleTestContext) void {
    context.started.store(true, .release);
    switch (context.action) {
        .enabled => _ = context.presenter.enabled(),
        .start => context.presenter.start(),
        .@"resume" => context.presenter.@"resume"(),
    }
    context.done.store(true, .release);
}

fn expectLifecycleCallWaits(
    presenter: *Presenter,
    action: LifecycleAction,
) !void {
    presenter.lifecycle_mutex.lockUncancelable(std.testing.io);
    var started = std.atomic.Value(bool).init(false);
    var done = std.atomic.Value(bool).init(false);
    var context = LifecycleTestContext{
        .presenter = presenter,
        .action = action,
        .started = &started,
        .done = &done,
    };
    const thread = try std.Thread.spawn(.{}, callLifecycleForTest, .{&context});
    while (!started.load(.acquire)) std.Thread.yield() catch {};
    std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(10), .awake) catch {};
    const blocked = !done.load(.acquire);
    presenter.lifecycle_mutex.unlock(std.testing.io);
    thread.join();
    try std.testing.expect(blocked);
}

test "presenter lifecycle and status access wait for lifecycle synchronization" {
    var var_info: fb_mod.FbVarScreenInfo = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    var db_page: u1 = 0;
    var presenter = Presenter.init(std.testing.allocator, std.testing.io, -1, false, &var_info, &db_page);
    presenter.started = true;
    try expectLifecycleCallWaits(&presenter, .enabled);
    try expectLifecycleCallWaits(&presenter, .start);
    presenter.state.runtime_failed = true;
    try expectLifecycleCallWaits(&presenter, .@"resume");
}

test "destination validation rejects unaligned and overflowing physical pages" {
    try std.testing.expect(!validDestination(0x1_0001, 0, 560, 3008, 3_368_960, 3_368_960));
    try std.testing.expect(!validDestination(std.math.maxInt(u64) - 8, 1, 560, 3008, 3_368_960, 3_368_960));
    try std.testing.expect(!validDestination(0x1_0000, 1, 560, 3008, 3_000_000, 3_368_960));
    try std.testing.expect(validDestination(0x1_0000, 1, 560, 3008, 3_368_960, 3_368_960));
}

test "presenter geometry supports Brick and rejects invalid physical sizes" {
    const brick = presentationGeometry(1024, 768, 4).?;
    try std.testing.expectEqual(@as(u32, 4096), brick.stride_bytes);
    try std.testing.expectEqual(@as(u32, 3_145_728), brick.pixel_bytes);
    try std.testing.expectEqual(@as(u32, 3_145_728), brick.allocation_bytes);
    try std.testing.expect(presentationGeometry(0, 768, 4) == null);
    try std.testing.expect(presentationGeometry(1024, 0, 4) == null);
    try std.testing.expect(presentationGeometry(1024, 768, 0) == null);
    try std.testing.expect(presentationGeometry(std.math.maxInt(u32), 768, 4) == null);
}

test "Brick destination validates the second physical framebuffer page" {
    const brick = presentationGeometry(1024, 768, 4).?;
    try std.testing.expect(validDestinationForGeometry(0x10000, 1, 768, 4096, 6_291_456, 6_291_456, 768, brick));
    try std.testing.expect(!validDestinationForGeometry(0x10000, 1, 768, 4096, 6_000_000, 6_291_456, 768, brick));
    try std.testing.expect(!validDestinationForGeometry(0x10000, 1, 768, 3008, 6_291_456, 6_291_456, 768, brick));
}

test "framebuffer yoffset rebase selects the actual displayed page" {
    var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = SCREEN_HEIGHT;
    info.yoffset = SCREEN_HEIGHT;
    try std.testing.expectEqual(@as(?u1, 1), pageFromVarInfo(info));
}

test "framebuffer rebase ioctl failure is reported as setup failure" {
    var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = SCREEN_HEIGHT;
    info.yoffset = SCREEN_HEIGHT;

    try std.testing.expectEqual(@as(?u1, null), pageFromRebaseResult(-1, info));
    info.yoffset = 1;
    try std.testing.expectEqual(@as(?u1, null), pageFromRebaseResult(0, info));
}

test "presenter rebases framebuffer page before setup" {
    const source = @embedFile("mi_gfx_presenter.zig");
    const rebase = std.mem.indexOf(u8, source, "if (!self.rebaseDisplayedPage())") orelse return error.TestUnexpectedResult;
    const setup = std.mem.indexOfPos(u8, source, rebase, "if (!self.setupGeometry())") orelse return error.TestUnexpectedResult;
    try std.testing.expect(rebase < setup);
}
