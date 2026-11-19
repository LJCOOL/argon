//! Drives the Brick GPU launcher presenter's state machine with a fake GPU and fake memory.

const std = @import("std");
const plan_mod = @import("art_frame_plan");
const art = plan_mod.TestAccess.art;
const presenter_mod = @import("brick/brick_gles_presenter.zig");
const fb = @import("fb");

const Event = enum { open, render, fence, show, vblank, hide, destroy };

/// Records what the presenter asked of the GPU, shared between the test and worker threads.
const Recorder = struct {
    var mutex: std.Io.Mutex = .init;
    var events: [256]Event = undefined;
    var len: usize = 0;
    var allowed = true;
    var fence_ok = true;
    var hold_vblank = false;
    var in_vblank: std.Io.Event = .unset;
    var release_vblank: std.Io.Event = .unset;

    fn reset() void {
        len = 0;
        allowed = true;
        fence_ok = true;
        hold_vblank = false;
        in_vblank = .unset;
        release_vblank = .unset;
    }

    fn add(e: Event) void {
        mutex.lockUncancelable(std.testing.io);
        defer mutex.unlock(std.testing.io);
        events[len] = e;
        len += 1;
    }

    fn snapshot(out: []Event) []Event {
        mutex.lockUncancelable(std.testing.io);
        defer mutex.unlock(std.testing.io);
        @memcpy(out[0..len], events[0..len]);
        return out[0..len];
    }

    fn indexOf(list: []const Event, e: Event) ?usize {
        return std.mem.indexOfScalar(Event, list, e);
    }
};

const FakeGpu = struct {
    pub fn create(params: presenter_mod.GpuParams) FakeGpu {
        _ = params;
        return .{};
    }
    pub fn allowed() bool {
        return Recorder.allowed;
    }
    pub fn open(_: *FakeGpu, outputs: u32) bool {
        _ = outputs;
        Recorder.add(.open);
        return true;
    }
    pub fn render(_: *FakeGpu, quads: []const presenter_mod.Quad, out_idx: u2) bool {
        _ = .{ quads, out_idx };
        Recorder.add(.render);
        return true;
    }
    pub fn fenceWait(_: *FakeGpu, timeout_ns: u64) bool {
        _ = timeout_ns;
        Recorder.add(.fence);
        return Recorder.fence_ok;
    }
    pub fn show(_: *FakeGpu, out_idx: u2) bool {
        _ = out_idx;
        Recorder.add(.show);
        return true;
    }
    pub fn waitVblank(_: *FakeGpu) void {
        Recorder.add(.vblank);
        if (Recorder.hold_vblank) {
            Recorder.in_vblank.set(std.testing.io);
            Recorder.release_vblank.waitUncancelable(std.testing.io);
        }
    }
    pub fn hide(_: *FakeGpu) void {
        Recorder.add(.hide);
    }
    pub fn destroy(_: *FakeGpu) void {
        Recorder.add(.destroy);
    }
};

const FakeMem = struct {
    pub const Buffer = struct { padd: u64, vadd: [*]u8, alloc_bytes: u32, fd: i32 };
    var next_id: u64 = 1000;
    pub fn isOpen() bool {
        return true;
    }
    pub fn alloc(size: u32) ?Buffer {
        const bytes = std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(4096), size) catch return null;
        next_id += 1;
        return .{ .padd = next_id, .vadd = bytes.ptr, .alloc_bytes = size, .fd = 3 };
    }
    pub fn free(buffer: *Buffer) void {
        const bytes: []align(4096) u8 = @alignCast(buffer.vadd[0..buffer.alloc_bytes]);
        std.heap.page_allocator.free(bytes);
    }
    pub fn flush(buffer: *const Buffer, used: u32) void {
        _ = .{ buffer, used };
    }
};

const Presenter = presenter_mod.PresenterFor(FakeGpu, FakeMem);

var var_info: fb.FbVarScreenInfo = std.mem.zeroes(fb.FbVarScreenInfo);
var db_page: u1 = 0;

fn makePresenter() Presenter {
    Recorder.reset();
    return Presenter.init(std.testing.allocator, std.testing.io, -1, true, &var_info, &db_page);
}

const info: presenter_mod.SubmitInfo = .{ .frame_start_ns = 1, .acquire_wait_ns = 0, .render_done_ns = 2, .screen_kind = "rom_list" };

test "start with ARGON_GLES=0 stays disabled" {
    var p = makePresenter();
    defer p.deinit();
    Recorder.allowed = false;
    p.start();
    try std.testing.expect(!p.enabled());
    try std.testing.expect(p.acquire() == null);
}

test "submit renders, shows and completes one frame" {
    var p = makePresenter();
    defer p.deinit();
    p.start();
    try std.testing.expect(p.enabled());
    const lease = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(lease, info));
    p.waitForIdle();
    var out: [4]presenter_mod.Completion = undefined;
    try std.testing.expectEqual(@as(usize, 1), p.drainCompletions(&out));
    try std.testing.expectEqualStrings("rom_list", out[0].screen_kind.?);
    var buf: [256]Event = undefined;
    const ev = Recorder.snapshot(&buf);
    try std.testing.expectEqualSlices(Event, &.{ .open, .render, .fence, .show, .vblank }, ev[0..5]);
}

test "pending submit is coalesced by a newer one" {
    var p = makePresenter();
    defer p.deinit();
    p.start();
    Recorder.hold_vblank = true;
    const first = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(first, info));
    Recorder.in_vblank.waitUncancelable(std.testing.io);
    // The first frame is past its fence, so both slots are writable while it waits for vblank.
    const second = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(second, info));
    const third = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(third, info));
    Recorder.hold_vblank = false;
    Recorder.release_vblank.set(std.testing.io);
    p.waitForIdle();
    try std.testing.expectEqual(@as(u32, 1), p.takeCounters().coalesced);
}

test "a failed job disables hardware and frees the slot" {
    var p = makePresenter();
    defer p.deinit();
    p.start();
    Recorder.fence_ok = false;
    const lease = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(lease, info));
    p.waitForIdle();
    try std.testing.expect(!p.enabled());
    try std.testing.expectEqual(@as(u32, 1), p.takeCounters().failed);
    try std.testing.expect(p.acquire() == null);
    var buf: [256]Event = undefined;
    const ev = Recorder.snapshot(&buf);
    try std.testing.expect(Recorder.indexOf(ev, .show) == null);
    try std.testing.expect(Recorder.indexOf(ev, .hide) != null);
}

test "stop disables the layer before releasing outputs" {
    var p = makePresenter();
    p.start();
    const lease = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(lease, info));
    p.stop();
    p.deinit();
    var buf: [256]Event = undefined;
    const ev = Recorder.snapshot(&buf);
    const hide = Recorder.indexOf(ev, .hide) orelse return error.NoHide;
    const destroy = Recorder.indexOf(ev, .destroy) orelse return error.NoDestroy;
    try std.testing.expect(hide < destroy);
    try std.testing.expect(std.mem.indexOfScalarPos(Event, ev, hide, .show) == null);
    try std.testing.expect(!p.enabled());
}

test "resume after stop presents again" {
    var p = makePresenter();
    defer p.deinit();
    p.start();
    p.stop();
    p.@"resume"();
    try std.testing.expect(p.enabled());
    const lease = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(lease, info));
    p.waitForIdle();
}

test "a GPU failed or handed back during a sleep presents again after wake recovery" {
    var p = makePresenter();
    defer p.deinit();
    p.start();
    Recorder.fence_ok = false;
    const lease = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submit(lease, info));
    p.waitForIdle();
    try std.testing.expect(!p.enabled());
    try std.testing.expect(p.needsWakeRecovery());
    Recorder.fence_ok = true;
    p.stop();
    p.clearForWake();
    p.@"resume"();
    try std.testing.expect(p.enabled());
    try std.testing.expect(!p.needsWakeRecovery());
}

test "submitLayered declines a plan with a heap-only source and keeps the references" {
    var p = makePresenter();
    defer p.deinit();
    p.start();
    const a = std.testing.allocator;
    const pixels = try a.alloc(u8, 4);
    const source = try a.create(art.ArtSource);
    source.* = .{ .allocator = a, .pixels = pixels, .byte_len = 4, .width = 1, .height = 1, .stride_bytes = 4, .mma = .{ .padd = 7, .vadd = pixels.ptr, .alloc_bytes = 4 } };
    var plan = plan_mod.Plan{};
    try std.testing.expect(plan.append(.{ .source = source, .logical_rect = .{ .x = 0, .y = 0, .width = 1, .height = 1 }, .source_orientation = .card_local }));
    // The source loses its display memory after staging, as a heap-only source would have it.
    source.mma = null;
    const lease = p.acquire() orelse return error.NoLease;
    try std.testing.expect(!p.submitLayered(lease, &plan, info));
    try std.testing.expectEqual(@as(u32, 2), source.references.load(.acquire));
    p.cancel(lease);
    plan.release();
    source.release();
}

test "a fence timeout keeps the frame's art references rather than freeing art the GPU may still read" {
    var p = makePresenter();
    defer p.deinit();
    p.start();
    Recorder.fence_ok = false;
    const a = std.testing.allocator;
    const pixels = try a.alloc(u8, 4);
    const source = try a.create(art.ArtSource);
    source.* = .{ .allocator = a, .pixels = pixels, .byte_len = 4, .width = 1, .height = 1, .stride_bytes = 4, .mma = .{ .padd = 7, .vadd = pixels.ptr, .alloc_bytes = 4 } };
    var plan = plan_mod.Plan{};
    try std.testing.expect(plan.append(.{ .source = source, .logical_rect = .{ .x = 0, .y = 0, .width = 1, .height = 1 }, .source_orientation = .card_local }));
    const lease = p.acquire() orelse return error.NoLease;
    try std.testing.expect(p.submitLayered(lease, &plan, info));
    p.waitForIdle();
    try std.testing.expect(!p.enabled());
    try std.testing.expectEqual(@as(u32, 2), source.references.load(.acquire));
    // Test cleanup only: drop the reference the presenter deliberately leaked.
    source.release();
    source.mma = null;
    source.release();
}
