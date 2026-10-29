//! Exercises mi gfx presenter behavior and regression cases.

const subject = @import("flip_gfx_presenter");
const initPresenterState = subject.TestAccess.initPresenterState;
const acquireSlot = subject.TestAccess.acquireSlot;
const cancelSlot = subject.TestAccess.cancelSlot;
const failJob = subject.TestAccess.failJob;
const completeJob = subject.TestAccess.completeJob;
const replacePending = subject.TestAccess.replacePending;
const releaseDiscarded = subject.TestAccess.releaseDiscarded;
const Presenter = subject.Presenter;
const SCREEN_HEIGHT = subject.TestAccess.SCREEN_HEIGHT;
const SCREEN_WIDTH = subject.TestAccess.SCREEN_WIDTH;
const SlotState = subject.TestAccess.SlotState;
const fb_mod = subject.TestAccess.fb_mod;
const pageFromRebaseResult = subject.TestAccess.pageFromRebaseResult;
const pageFromVarInfo = subject.TestAccess.pageFromVarInfo;
const presentationGeometry = subject.TestAccess.presentationGeometry;
const std = @import("std");

fn nextDestinationPage(state: *const subject.TestAccess.PresenterState) ?u2 {
    var busy: u3 = @as(u3, 1) << @intCast(state.displayed_page);
    if (state.in_flight_page) |page| busy |= @as(u3, 1) << page;
    return fb_mod.BlitThread.chooseFreePage(state.pending_page, busy);
}
const validDestination = subject.TestAccess.validDestination;
const validDestinationForGeometry = subject.TestAccess.validDestinationForGeometry;

test "presenter acquires both slots and returns them to free state" {
    var state = initPresenterState();
    try std.testing.expectEqual(@as(?u1, 0), acquireSlot(&state));
    try std.testing.expectEqual(@as(?u1, 1), acquireSlot(&state));
    try std.testing.expectEqual(@as(?u1, null), acquireSlot(&state));
    cancelSlot(&state, 0);
    try std.testing.expectEqual(@as(?u1, 0), acquireSlot(&state));
}

test "presenter skips the displayed and in-flight pages" {
    var state = initPresenterState();
    try std.testing.expectEqual(@as(?u2, 1), nextDestinationPage(&state));
    state.in_flight_page = 1;
    try std.testing.expectEqual(@as(?u2, 2), nextDestinationPage(&state));
}

test "failed completion disables hardware without changing displayed page" {
    var state = initPresenterState();
    state.in_flight_page = 1;
    failJob(&state, 1);
    try std.testing.expect(!state.hardware_enabled);
    try std.testing.expectEqual(@as(u32, 0), state.displayed_page);
    try std.testing.expectEqual(@as(?u2, null), state.in_flight_page);
}

test "pending replacement reserves the old slot and increments coalesced count" {
    var state = initPresenterState();
    state.slots[0] = .in_flight;
    state.in_flight_page = 1;
    state.slots[1] = .pending;
    state.pending_page = 0;
    state.pending_slot = 1;

    completeJob(&state, 0, 1);
    try std.testing.expectEqual(@as(?u1, 0), acquireSlot(&state));
    try std.testing.expectEqual(@as(?u1, 1), replacePending(&state, 0, 0));
    try std.testing.expectEqual(@as(u32, 1), state.coalesced);
    try std.testing.expectEqual(SlotState.awaiting_discard, state.slots[1]);
    try std.testing.expectEqual(SlotState.pending, state.slots[0]);
    try std.testing.expectEqual(@as(?u2, 0), state.pending_page);
}

test "pending replacement keeps the old slot reserved until worker acknowledgement" {
    var state = initPresenterState();
    state.slots[0] = .in_flight;
    state.in_flight_page = 1;
    state.slots[1] = .pending;
    state.pending_page = 0;
    state.pending_slot = 1;

    completeJob(&state, 0, 1);
    const replacement_slot = acquireSlot(&state) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u1, 0), replacement_slot);
    try std.testing.expectEqual(@as(?u1, 1), replacePending(&state, replacement_slot, 0));
    try std.testing.expectEqual(SlotState.awaiting_discard, state.slots[1]);
    try std.testing.expectEqual(@as(?u1, null), acquireSlot(&state));

    releaseDiscarded(&state, 1);
    try std.testing.expectEqual(@as(?u1, 1), acquireSlot(&state));
}

test "successful completion publishes the displayed page after the worker pan" {
    var state = initPresenterState();
    state.slots[1] = .in_flight;
    state.in_flight_page = 1;

    completeJob(&state, 1, 1);

    try std.testing.expectEqual(@as(u32, 1), state.displayed_page);
    try std.testing.expectEqual(@as(?u2, null), state.in_flight_page);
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

test "presenter geometry supports 1024x768 layout and rejects invalid physical sizes" {
    const large = presentationGeometry(1024, 768, 4).?;
    try std.testing.expectEqual(@as(u32, 4096), large.stride_bytes);
    try std.testing.expectEqual(@as(u32, 3_145_728), large.pixel_bytes);
    try std.testing.expectEqual(@as(u32, 3_145_728), large.allocation_bytes);
    try std.testing.expect(presentationGeometry(0, 768, 4) == null);
    try std.testing.expect(presentationGeometry(1024, 0, 4) == null);
    try std.testing.expect(presentationGeometry(1024, 768, 0) == null);
    try std.testing.expect(presentationGeometry(std.math.maxInt(u32), 768, 4) == null);
}

test "1024x768 layout destination validates the second physical framebuffer page" {
    const large = presentationGeometry(1024, 768, 4).?;
    try std.testing.expect(validDestinationForGeometry(0x10000, 1, 768, 4096, 6_291_456, 6_291_456, 768, large));
    try std.testing.expect(!validDestinationForGeometry(0x10000, 1, 768, 4096, 6_000_000, 6_291_456, 768, large));
    try std.testing.expect(!validDestinationForGeometry(0x10000, 1, 768, 3008, 6_291_456, 6_291_456, 768, large));
}

test "framebuffer yoffset rebase selects the actual displayed page" {
    var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = SCREEN_HEIGHT;
    info.yres_virtual = SCREEN_HEIGHT * 3;
    info.yoffset = SCREEN_HEIGHT;
    try std.testing.expectEqual(@as(?u32, 1), pageFromVarInfo(info));
}

test "framebuffer rebase ioctl failure is reported as setup failure" {
    var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = SCREEN_HEIGHT;
    info.yres_virtual = SCREEN_HEIGHT * 3;
    info.yoffset = SCREEN_HEIGHT;

    try std.testing.expectEqual(@as(?u32, null), pageFromRebaseResult(-1, info));
    info.yoffset = 1;
    try std.testing.expectEqual(@as(?u32, null), pageFromRebaseResult(0, info));
}

test "runtime failure prevents presenter startup after return" {
    var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    var page: u1 = 0;
    var presenter = Presenter.init(std.testing.allocator, std.testing.io, -1, false, &info, &page);
    presenter.state.runtime_failed = true;
    presenter.@"resume"();
    try std.testing.expect(!presenter.enabled());
    try std.testing.expect(!presenter.gfx_opened);
}

test "third runner page rebases into launcher buffers without overwriting the displayed frame" {
    var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = SCREEN_HEIGHT;
    info.yres_virtual = SCREEN_HEIGHT * 3;
    info.yoffset = SCREEN_HEIGHT * 2;
    const page = pageFromRebaseResult(0, info) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 2), page);
    var state = initPresenterState();
    state.displayed_page = page;
    try std.testing.expectEqual(@as(?u2, 0), nextDestinationPage(&state));
    state.in_flight_page = 0;
    try std.testing.expectEqual(@as(?u2, 1), nextDestinationPage(&state));
    state.pending_page = 1;
    try std.testing.expectEqual(@as(?u2, 1), nextDestinationPage(&state));
    state.slots[0] = .in_flight;
    completeJob(&state, 0, 0);
    try std.testing.expectEqual(@as(u32, 0), state.displayed_page);
    state.pending_page = null;
    try std.testing.expectEqual(@as(?u2, 1), nextDestinationPage(&state));
}

test "rebase rejects offsets outside valid framebuffer pages" {
    var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    info.yres = SCREEN_HEIGHT;
    info.yres_virtual = SCREEN_HEIGHT * 3;
    for ([_]u32{ 1, SCREEN_HEIGHT * 3, SCREEN_HEIGHT * 4 }) |offset| {
        info.yoffset = offset;
        try std.testing.expectEqual(@as(?u32, null), pageFromRebaseResult(0, info));
    }
    info.yoffset = SCREEN_HEIGHT * 2;
    info.yres_virtual = SCREEN_HEIGHT * 2;
    try std.testing.expectEqual(@as(?u32, null), pageFromRebaseResult(0, info));
    info.yres = 0;
    try std.testing.expectEqual(@as(?u32, null), pageFromRebaseResult(0, info));
}

test "layer and panel rotations follow panel orientation" {
    const Rotation = subject.TestAccess.flip_gfx_backend.Rotation;
    try std.testing.expectEqual(Rotation.rotate_180, subject.TestAccess.panelRotation(.rotated_180));
    try std.testing.expectEqual(Rotation.none, subject.TestAccess.panelRotation(.upright));
    try std.testing.expectEqual(Rotation.none, subject.TestAccess.layerRotation(.rotated_180, .native_order));
    try std.testing.expectEqual(Rotation.rotate_180, subject.TestAccess.layerRotation(.rotated_180, .card_local));
    try std.testing.expectEqual(Rotation.none, subject.TestAccess.layerRotation(.upright, .native_order));
    try std.testing.expectEqual(Rotation.none, subject.TestAccess.layerRotation(.upright, .card_local));
}

test "layer positions mirror only for a reversed panel" {
    const rect = subject.TestAccess.art_frame_plan.Rect{ .x = 10, .y = 20, .width = 30, .height = 40 };
    const rotated = subject.TestAccess.physicalLayerPositionFor(.rotated_180, rect).?;
    try std.testing.expectEqual(@as(i32, SCREEN_WIDTH - 40), rotated.x);
    try std.testing.expectEqual(@as(i32, SCREEN_HEIGHT - 60), rotated.y);
    const upright = subject.TestAccess.physicalLayerPositionFor(.upright, rect).?;
    try std.testing.expectEqual(@as(i32, 10), upright.x);
    try std.testing.expectEqual(@as(i32, 20), upright.y);
    try std.testing.expect(subject.TestAccess.physicalLayerPositionFor(.upright, .{ .x = 0, .y = 0, .width = 0, .height = 4 }) == null);
}
