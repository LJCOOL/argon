//! Tests runner MI_GFX validation, mask generation, and submission guards.

const std = @import("std");
const flip_gfx = @import("flip_gfx");

test "OSD layer allocation fits native 1024x768 layout cheats card" {
    const dimensions = flip_gfx.osdLayerDimensions(1024, 3);
    try std.testing.expectEqual(@as(u32, 4096), dimensions.stride_bytes);
    try std.testing.expectEqual(@as(u32, 666), dimensions.height);
    try std.testing.expectEqual(@as(u32, 4096 * 666), dimensions.bytes);
}

test "OSD layer on the Flip is tall enough for the cheats card" {
    try std.testing.expectEqual(@as(u32, 444), flip_gfx.osdLayerDimensions(752, 2).height);
}

const DeinitMmaTestState = struct {
    started: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    finished: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

fn deinitMmaFromThread(state: *DeinitMmaTestState) void {
    state.started.store(true, .release);
    flip_gfx.deinitMma();
    state.finished.store(true, .release);
}

test "MI_GFX staging stride is aligned and padded" {
    try std.testing.expectEqual(@as(?u32, 1248), flip_gfx.stagingStrideBytes(622));
    try std.testing.expectEqual(@as(?u32, 1504), flip_gfx.stagingStrideBytes(746));
    try std.testing.expectEqual(@as(?u32, 1504), flip_gfx.stagingStrideBytes(752));
    try std.testing.expectEqual(@as(?u32, null), flip_gfx.stagingStrideBytes(0));
}

test "MI_GFX source pool has full-frame ARGB staging and layer capacity" {
    try std.testing.expectEqual(@as(?u32, 3008), flip_gfx.stagingArgb8888StrideBytes(752));
    try std.testing.expectEqual(@as(u32, 1_687_552), flip_gfx.stagingAllocationBytes());
    try std.testing.expectEqual(@as(u32, 3008 * 444), flip_gfx.osdLayerStorageBytes());
    try std.testing.expectEqual(@as(u32, 752 * 560 * 4), flip_gfx.overlayLayerUsedBytes());
}

test "MI_GFX source descriptors reject invalid extents" {
    try std.testing.expect(flip_gfx.isValidPlanSource(.{
        .kind = .clear,
        .padd = 0x1000,
        .width = 1,
        .height = 1,
        .stride_bytes = 16,
        .used_bytes = 16,
    }));
    try std.testing.expect(!flip_gfx.isValidPlanSource(.{
        .kind = .osd,
        .padd = 0x1000,
        .width = 753,
        .height = 1,
        .stride_bytes = 3024,
        .used_bytes = 3024,
    }));
    try std.testing.expect(!flip_gfx.isValidPlanSource(.{
        .kind = .osd,
        .padd = 0x1000,
        .width = 1,
        .height = 560,
        .stride_bytes = 3008,
        .used_bytes = 16,
    }));
}

test "MI_GFX frame plan requires a full-page clear first" {
    const clear = flip_gfx.PlanSource{
        .kind = .clear,
        .padd = 0,
        .width = 1,
        .height = 1,
        .stride_bytes = 16,
        .used_bytes = 16,
    };
    var plan = flip_gfx.FramePlan{};
    try std.testing.expect(plan.append(.{ .primary = .{
        .source = clear,
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = 752,
        .dst_h = 560,
        .rotation = .none,
    } }));
    try std.testing.expect(plan.validate());
}

test "MI_GFX frame plan rejects a non-clear first operation" {
    var plan = flip_gfx.FramePlan{};
    plan.clear_required = true;
    try std.testing.expect(!plan.validate());
}

test "MI_GFX frame plan append is bounded at thirteen operations" {
    const operation: flip_gfx.PlanOperation = .{ .primary = .{
        .source = .{
            .kind = .clear,
            .padd = 0,
            .width = 1,
            .height = 1,
            .stride_bytes = 16,
            .used_bytes = 16,
        },
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = 752,
        .dst_h = 560,
        .rotation = .none,
    } };
    var plan = flip_gfx.FramePlan{};
    for (0..13) |_| try std.testing.expect(plan.append(operation));
    try std.testing.expect(!plan.append(operation));
    try std.testing.expectEqual(@as(u8, 13), plan.op_count);
}

test "MI_GFX frame plan allows a complete CPU full-page source without clear" {
    var plan = flip_gfx.FramePlan{ .clear_required = false };
    try std.testing.expect(plan.append(.{ .primary = .{
        .source = .{
            .kind = .staging,
            .padd = 0,
            .width = 752,
            .height = 560,
            .stride_bytes = 3008,
            .used_bytes = 1_684_480,
        },
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = 752,
        .dst_h = 560,
        .rotation = .none,
    } }));
    try std.testing.expect(plan.validate());
}

test "MI_GFX shutdown plan accepts a full-page ARGB staging primary without clear" {
    const full_page_bytes: u32 = 752 * 560 * 4;
    const operation: flip_gfx.PlanOperation = .{ .primary = .{
        .source = .{
            .kind = .staging,
            .padd = 0,
            .width = 752,
            .height = 560,
            .stride_bytes = 3008,
            .used_bytes = full_page_bytes,
        },
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = 752,
        .dst_h = 560,
        .rotation = .none,
    } };

    var transition_plan = flip_gfx.FramePlan{ .clear_required = false };
    try std.testing.expect(transition_plan.append(operation));
    try std.testing.expect(transition_plan.validate());

    var normal_plan = flip_gfx.FramePlan{};
    try std.testing.expect(normal_plan.append(operation));
    try std.testing.expect(!normal_plan.validate());
}

test "MI_GFX full-frame staging boundary is exact" {
    const full_page_bytes: usize = 752 * 560 * 4;
    try std.testing.expect(!flip_gfx.isFullArgb8888FrameSize(full_page_bytes - 1));
    try std.testing.expect(flip_gfx.isFullArgb8888FrameSize(full_page_bytes));
}

test "MI_GFX deinit waits for a held source-pool lease" {
    flip_gfx.acquireStaging();
    var state = DeinitMmaTestState{};
    const thread = std.Thread.spawn(.{}, deinitMmaFromThread, .{&state}) catch |err| {
        flip_gfx.releaseStaging();
        return err;
    };
    var released = false;
    var joined = false;
    defer {
        if (!released) flip_gfx.releaseStaging();
        if (!joined) thread.join();
    }

    while (!state.started.load(.acquire)) std.Thread.yield() catch {};
    std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(10), .awake) catch {};

    try std.testing.expect(!state.finished.load(.acquire));
    var completion_context: u8 = 0;
    flip_gfx.releaseFrameLease(@ptrCast(&completion_context));
    released = true;
    thread.join();
    joined = true;

    try std.testing.expect(state.finished.load(.acquire));
}

test "MI_GFX frame plan preserves append order" {
    var plan = flip_gfx.FramePlan{};
    try std.testing.expect(plan.append(.{ .primary = .{
        .source = .{
            .kind = .clear,
            .padd = 0,
            .width = 1,
            .height = 1,
            .stride_bytes = 16,
            .used_bytes = 16,
        },
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = 752,
        .dst_h = 560,
        .rotation = .none,
    } }));
    try std.testing.expect(plan.append(.{ .blend = .{
        .source = .{
            .kind = .overlay,
            .padd = 0,
            .width = 752,
            .height = 560,
            .stride_bytes = 3008,
            .used_bytes = 1_684_480,
        },
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = 752,
        .dst_h = 560,
        .rotation = .none,
    } }));

    try std.testing.expectEqual(flip_gfx.SourceKind.clear, plan.ops[0].primary.source.kind);
    try std.testing.expectEqual(flip_gfx.SourceKind.overlay, plan.ops[1].blend.source.kind);
    try std.testing.expect(plan.validate());
}

test "MI_GFX validates source and destination geometry" {
    try std.testing.expect(flip_gfx.isValidBlit(752, 560, 1504, 0, 0, 752, 560));
    try std.testing.expect(flip_gfx.isValidBlit(622, 560, 1248, 0, 0, 622, 560));
    try std.testing.expect(!flip_gfx.isValidBlit(622, 560, 1244, 0, 0, 622, 560));
    try std.testing.expect(!flip_gfx.isValidBlit(752, 560, 1500, 0, 0, 752, 560));
    try std.testing.expect(!flip_gfx.isValidBlit(753, 560, 1504, 0, 0, 752, 560));
    try std.testing.expect(!flip_gfx.isValidBlit(752, 560, 1504, 1, 0, 752, 560));
    try std.testing.expect(!flip_gfx.isValidBlit(752, 560, std.math.maxInt(u32), 0, 0, 752, 560));
}

test "MI_GFX page addresses use the physical page stride" {
    const base: u64 = 0x1_0000_0000;
    const page_stride: u32 = 560 * 3008;
    try std.testing.expectEqual(
        base + @as(u64, page_stride) * 2,
        flip_gfx.pagePhysicalAddress(base, 2, 560, 3008),
    );
}

test "ARGB8888 staging uses four bytes per pixel" {
    try std.testing.expectEqual(@as(?u32, 2048), flip_gfx.stagingArgb8888StrideBytes(512));
    try std.testing.expect(flip_gfx.isValidArgb8888Blit(512, 384, 2048, 3, 0, 746, 560));
}

test "ARGB8888 validation rejects undersized or over-capacity sources" {
    try std.testing.expect(!flip_gfx.isValidArgb8888Blit(512, 384, 2044, 3, 0, 746, 560));
    try std.testing.expect(!flip_gfx.isValidArgb8888Blit(753, 1, 3040, 0, 0, 1, 1));
    try std.testing.expect(!flip_gfx.isValidArgb8888Blit(752, 560, 3024, 0, 0, 1, 1));
}

test "MI_GFX LCD mask uses a full ARGB panel stride" {
    try std.testing.expectEqual(@as(?u32, 3008), flip_gfx.lcdMaskStrideBytes());
}

test "MI_GFX LCD submission requires initialized hardware" {
    try std.testing.expect(!flip_gfx.lcdMaskAvailable());
    try std.testing.expectEqual(
        @as(i32, -1),
        flip_gfx.submitLcdBlitToAddr(0, 752, 560, 1504, 0, 0, 752, 560),
    );
    try std.testing.expectEqual(
        @as(i32, -1),
        flip_gfx.submitArgb8888LcdBlitToAddr(0, 512, 384, 2048, 3, 0, 746, 560),
    );
}

test "MI_GFX LCD mask preparation requires initialized hardware" {
    const columns = [_]u32{ 0, 0, 1, 1 };
    const rows = [_]u32{ 0, 1 };
    try std.testing.expect(!flip_gfx.prepareLcdMask(
        3,
        4,
        4,
        2,
        columns[0..],
        rows[0..],
        2,
        2,
        4,
        2,
        .rotate_180,
    ));
}

test {
    _ = @import("testing/flip_gfx/implementation_test.zig");
    _ = @import("flip_frame_presenter_test.zig");
}

test "staging screen offsets stay within their allocation" {
    var source = flip_gfx.PlanSource{ .kind = .staging, .padd = 0x100000, .width = 256, .height = 192, .stride_bytes = 1024, .used_bytes = 196608 };
    try std.testing.expectEqual(@as(?u32, 196608), flip_gfx.stagingFlushBytes(0x100000, 393216, source));
    source.padd += 196608;
    try std.testing.expectEqual(@as(?u32, 393216), flip_gfx.stagingFlushBytes(0x100000, 393216, source));
    try std.testing.expectEqual(@as(?u32, null), flip_gfx.stagingFlushBytes(0x100000, 393215, source));
    source.padd = 0xffff0;
    try std.testing.expectEqual(@as(?u32, null), flip_gfx.stagingFlushBytes(0x100000, 393216, source));
    source.padd = 0x100001;
    try std.testing.expectEqual(@as(?u32, null), flip_gfx.stagingFlushBytes(0x100000, 393216, source));
    source.padd = 0x100000;
    source.kind = .overlay;
    try std.testing.expectEqual(@as(?u32, null), flip_gfx.stagingFlushBytes(0x100000, 393216, source));
}

test "native scaled full-page primary permits overlays without clear" {
    var plan = flip_gfx.FramePlan{ .clear_required = false };
    const source = flip_gfx.PlanSource{ .kind = .staging, .padd = 0x100000, .width = 256, .height = 192, .stride_bytes = 1024, .used_bytes = 196608 };
    var main = flip_gfx.PrimaryOperation{ .source = source, .format = .argb8888, .dst_x = 0, .dst_y = 0, .dst_w = 752, .dst_h = 560, .rotation = .rotate_180 };
    try std.testing.expect(plan.append(.{ .primary = main }));
    main.dst_x = 376;
    main.dst_y = 280;
    main.dst_w = 376;
    main.dst_h = 280;
    main.source.padd += 196608;
    try std.testing.expect(plan.append(.{ .primary = main }));
    try std.testing.expect(plan.validate());
    try std.testing.expectEqual(@as(?u32, 393216), flip_gfx.planStagingFlushBytes(&plan, 0x100000, 393216));
    try std.testing.expectEqual(@as(?u32, null), flip_gfx.planStagingFlushBytes(&plan, 0x100000, 393215));
    plan.ops[0].primary.dst_w -= 1;
    try std.testing.expect(!plan.validate());
}

test "lcd mask is not current before initialisation" {
    try std.testing.expect(!flip_gfx.lcdMaskCurrent(.{ .source_w = 320, .source_h = 240, .draw_w = 640, .draw_h = 480, .dst_x = 0, .dst_y = 0, .dst_w = 640, .dst_h = 480, .rotation = .none }));
}

test "MI_GFX frame plan accepts border clears that complete the screen" {
    const clear = flip_gfx.PlanSource{ .kind = .clear, .padd = 16, .width = 1, .height = 1, .stride_bytes = 16, .used_bytes = 16 };
    const frame = flip_gfx.PlanSource{ .kind = .staging, .padd = 16, .width = 640, .height = 560, .stride_bytes = 2560, .used_bytes = 2560 * 560 };
    var plan = flip_gfx.FramePlan{ .clear_required = false };
    try std.testing.expect(plan.append(.{ .primary = .{ .source = clear, .format = .argb8888, .dst_x = 0, .dst_y = 0, .dst_w = 56, .dst_h = 560, .rotation = .none } }));
    try std.testing.expect(plan.append(.{ .primary = .{ .source = clear, .format = .argb8888, .dst_x = 696, .dst_y = 0, .dst_w = 56, .dst_h = 560, .rotation = .none } }));
    try std.testing.expect(plan.append(.{ .primary = .{ .source = frame, .format = .argb8888, .dst_x = 56, .dst_y = 0, .dst_w = 640, .dst_h = 560, .rotation = .rotate_180 } }));
    try std.testing.expect(plan.validate());
    plan.ops[1].primary.dst_w = 55;
    try std.testing.expect(!plan.validate());
}

test "overlay sub-rect sources flush only their own cache-page range" {
    const base: u64 = 0x200000;
    const alloc: u32 = 1687552;
    const stride: u32 = 3008;
    var source = flip_gfx.PlanSource{ .kind = .overlay, .padd = base, .width = 752, .height = 560, .stride_bytes = stride, .used_bytes = 560 * stride };
    const full = flip_gfx.layerFlushRange(base, alloc, source).?;
    try std.testing.expectEqual(@as(u32, 0), full.offset);
    try std.testing.expect(full.bytes >= 560 * stride and full.bytes < 560 * stride + 4096);
    source.padd = base + 10 * stride + 56 * 4;
    source.width = 640;
    source.height = 100;
    source.used_bytes = 99 * stride + 640 * 4;
    const part = flip_gfx.layerFlushRange(base, alloc, source).?;
    try std.testing.expect(part.offset % 4096 == 0 and part.offset <= 10 * stride + 56 * 4);
    try std.testing.expect(part.offset + part.bytes >= 10 * stride + 56 * 4 + source.used_bytes);
    try std.testing.expect(part.bytes < 100 * stride + 2 * 4096);
    source.padd = base - 16;
    try std.testing.expectEqual(@as(?flip_gfx.FlushRange, null), flip_gfx.layerFlushRange(base, alloc, source));
    source.padd = base + alloc;
    try std.testing.expectEqual(@as(?flip_gfx.FlushRange, null), flip_gfx.layerFlushRange(base, alloc, source));
}

test "bottom-row overlay rect at nonzero x stays inside the real allocation" {
    const stride: u32 = 3008;
    const alloc = flip_gfx.overlayAllocationBytes();
    const base: u64 = 0x200000;
    const y: u32 = 559;
    const x: u32 = 56;
    var source = flip_gfx.PlanSource{
        .kind = .overlay,
        .padd = base + @as(u64, y) * stride + x * 4,
        .width = 640,
        .height = 1,
        .stride_bytes = stride,
        .used_bytes = 640 * 4,
    };
    try std.testing.expect(flip_gfx.layerFlushRange(base, alloc, source) != null);
    source.used_bytes = stride;
    try std.testing.expect(source.padd - base + source.used_bytes > 560 * stride);
}

test "plan failure description names stage op and rects" {
    var buffer: [200]u8 = undefined;
    const op = flip_gfx.PlanOperation{ .blend = .{
        .source = .{ .kind = .overlay, .padd = 0x200000, .width = 640, .height = 560, .stride_bytes = 3008, .used_bytes = 1 },
        .dst_x = 56,
        .dst_y = 0,
        .dst_w = 640,
        .dst_h = 560,
        .rotation = .none,
    } };
    const text = flip_gfx.describePlanFailure(&buffer, .flush, 3, op, -1);
    try std.testing.expectEqualStrings("video: plan flush failed op=3 blend src=overlay 640x560 dst=(56,0 640x560) rc=-1", text);
}

test "staging keeps a content key until something writes it" {
    flip_gfx.forgetContent();
    try std.testing.expect(!flip_gfx.stagingHolds(7));
    flip_gfx.markStaging(7);
    try std.testing.expect(flip_gfx.stagingHolds(7));
    try std.testing.expect(!flip_gfx.stagingHolds(8));
    try std.testing.expect(!flip_gfx.stagingHolds(0));
    _ = flip_gfx.stagingPtr();
    try std.testing.expect(!flip_gfx.stagingHolds(7));
}

test "a layer keeps a content key until its bytes are handed out" {
    flip_gfx.forgetContent();
    flip_gfx.markLayer(.osd, 3);
    try std.testing.expect(flip_gfx.layerHolds(.osd, 3));
    try std.testing.expect(!flip_gfx.layerHolds(.badge, 3));
    _ = flip_gfx.layerBytes(.osd);
    try std.testing.expect(!flip_gfx.layerHolds(.osd, 3));
    flip_gfx.markLayer(.osd, 0);
    try std.testing.expect(!flip_gfx.layerHolds(.osd, 0));
}

test "releasing MMA forgets every content key" {
    flip_gfx.markStaging(5);
    flip_gfx.markLayer(.osd, 5);
    flip_gfx.deinitMma();
    try std.testing.expect(!flip_gfx.stagingHolds(5));
    try std.testing.expect(!flip_gfx.layerHolds(.osd, 5));
}

test "checking that a layer exists keeps its content key" {
    flip_gfx.forgetContent();
    flip_gfx.markLayer(.osd, 9);
    _ = flip_gfx.layerAvailable(.osd);
    try std.testing.expect(flip_gfx.layerHolds(.osd, 9));
}
