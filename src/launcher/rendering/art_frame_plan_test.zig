//! Exercises art frame plan behavior and regression cases.

const subject = @import("art_frame_plan");
const LayerPhase = subject.LayerPhase;
const Plan = subject.Plan;
const art = subject.TestAccess.art;

const std = @import("std");

test "frame layer plan retains after-foreground order with its source" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(u8, 4);
    const source = try allocator.create(art.ArtSource);
    source.* = .{
        .allocator = allocator,
        .pixels = pixels,
        .byte_len = 4,
        .width = 1,
        .height = 1,
        .stride_bytes = 4,
        .mma = .{ .padd = 0x1000, .vadd = pixels.ptr, .alloc_bytes = 4 },
    };
    var plan = Plan{};
    defer {
        plan.release();
        source.mma = null;
        source.release();
    }
    try std.testing.expect(plan.append(.{
        .source = source,
        .logical_rect = .{ .x = 0, .y = 0, .width = 1, .height = 1 },
        .source_orientation = .card_local,
        .phase = .after_foreground,
    }));
    try std.testing.expectEqual(LayerPhase.after_foreground, plan.ops[0].phase);
    try std.testing.expectEqual(@as(u32, 2), source.references.load(.acquire));
}

fn fakeSource(allocator: std.mem.Allocator, padd: u64) !*art.ArtSource {
    const pixels = try allocator.alloc(u8, 4);
    const source = try allocator.create(art.ArtSource);
    source.* = .{
        .allocator = allocator,
        .pixels = pixels,
        .byte_len = 4,
        .width = 1,
        .height = 1,
        .stride_bytes = 4,
        .mma = .{ .padd = padd, .vadd = pixels.ptr, .alloc_bytes = 4 },
    };
    return source;
}

fn freeSource(source: *art.ArtSource) void {
    source.mma = null;
    source.release();
}

const screen_rect = subject.Rect{ .x = 0, .y = 0, .width = 1, .height = 1 };

test "idle backdrop uses blended background only" {
    const blended = try fakeSource(std.testing.allocator, 0x1000);
    defer freeSource(blended);
    const raw = try fakeSource(std.testing.allocator, 0x2000);
    defer freeSource(raw);
    var plan = Plan{};
    defer plan.release();
    try std.testing.expect(plan.setBlendedBackground(blended, raw, 255, screen_rect));
    try std.testing.expectEqual(blended, plan.background.?);
    try std.testing.expectEqual(@as(u8, 0), plan.len);
}

test "transition backdrop layers blended over raw beneath existing ops" {
    const blended = try fakeSource(std.testing.allocator, 0x1000);
    defer freeSource(blended);
    const raw = try fakeSource(std.testing.allocator, 0x2000);
    defer freeSource(raw);
    const cover = try fakeSource(std.testing.allocator, 0x3000);
    defer freeSource(cover);
    var plan = Plan{};
    defer plan.release();
    try std.testing.expect(plan.append(.{ .source = cover, .logical_rect = screen_rect, .source_orientation = .native_order }));
    try std.testing.expect(plan.setBlendedBackground(blended, raw, 128, screen_rect));
    try std.testing.expectEqual(raw, plan.background.?);
    try std.testing.expectEqual(@as(u8, 2), plan.len);
    try std.testing.expectEqual(blended, plan.ops[0].source);
    try std.testing.expectEqual(@as(u8, 128), plan.ops[0].opacity);
    try std.testing.expectEqual(LayerPhase.before_foreground, plan.ops[0].phase);
    try std.testing.expectEqual(subject.LayerSourceOrientation.card_local, plan.ops[0].source_orientation);
    try std.testing.expectEqual(cover, plan.ops[1].source);
}

test "missing raw source keeps blended background" {
    const blended = try fakeSource(std.testing.allocator, 0x1000);
    defer freeSource(blended);
    var plan = Plan{};
    defer plan.release();
    try std.testing.expect(plan.setBlendedBackground(blended, null, 128, screen_rect));
    try std.testing.expectEqual(blended, plan.background.?);
    try std.testing.expectEqual(@as(u8, 0), plan.len);
}

test "full plan falls back to blended background and never shows raw alone" {
    const blended = try fakeSource(std.testing.allocator, 0x1000);
    defer freeSource(blended);
    const raw = try fakeSource(std.testing.allocator, 0x2000);
    defer freeSource(raw);
    const cover = try fakeSource(std.testing.allocator, 0x3000);
    defer freeSource(cover);
    var plan = Plan{};
    defer plan.release();
    for (0..subject.MAX_LAYER_OPS) |_| try std.testing.expect(plan.append(.{ .source = cover, .logical_rect = screen_rect, .source_orientation = .native_order }));
    try std.testing.expect(plan.setBlendedBackground(blended, raw, 128, screen_rect));
    try std.testing.expectEqual(blended, plan.background.?);
    try std.testing.expect(plan.valid);
}

const cover_pool = @import("cover_pool");

const FakeMemory = struct {
    const Buffer = @import("device").DisplayMemory.Buffer;
    var allocated: usize = 0;

    pub fn isOpen() bool {
        return true;
    }

    pub fn alloc(size: u32) ?Buffer {
        const bytes = std.testing.allocator.alloc(u8, size) catch return null;
        allocated += 1;
        return .{ .padd = 0x1000 * allocated, .vadd = bytes.ptr, .alloc_bytes = size };
    }

    pub fn free(buffer: *Buffer) void {
        std.testing.allocator.free(buffer.vadd[0..buffer.alloc_bytes]);
    }
};

const FakePool = cover_pool.CoverPoolFor(FakeMemory);

fn heapSource() !*art.ArtSource {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(u8, 4);
    @memset(pixels, 7);
    const source = try allocator.create(art.ArtSource);
    source.* = .{ .allocator = allocator, .pixels = pixels, .byte_len = 4, .width = 1, .height = 1, .stride_bytes = 4 };
    return source;
}

fn heapOp(source: *art.ArtSource) subject.LayerOp {
    return .{ .source = source, .logical_rect = screen_rect, .source_orientation = .card_local };
}

test "heap source is staged into a pool slot" {
    var pool = FakePool.init(16);
    defer pool.deinit();
    const source = try heapSource();
    defer source.release();
    var plan = Plan{ .pool = .from(&pool) };
    try std.testing.expect(plan.append(heapOp(source)));
    try std.testing.expect(plan.valid);
    try std.testing.expect(plan.ops[0].source != source);
    try std.testing.expect(plan.ops[0].source.physicalAddress() != null);
    try std.testing.expectEqual(@as(u32, 2), plan.ops[0].source.references.load(.acquire));
    plan.release();
}

test "duplicate source in one plan shares a slot" {
    var pool = FakePool.init(16);
    defer pool.deinit();
    const source = try heapSource();
    defer source.release();
    var plan = Plan{ .pool = .from(&pool) };
    try std.testing.expect(plan.append(heapOp(source)));
    try std.testing.expect(plan.append(heapOp(source)));
    try std.testing.expectEqual(plan.ops[0].source, plan.ops[1].source);
    try std.testing.expectEqual(@as(u32, 3), plan.ops[0].source.references.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), pool.misses);
    plan.release();
}

test "plan without pool still rejects heap sources" {
    const source = try heapSource();
    defer source.release();
    var plan = Plan{};
    try std.testing.expect(!plan.append(heapOp(source)));
    try std.testing.expect(!plan.valid);
}

test "pool exhaustion invalidates the plan" {
    var pool = FakePool.init(16);
    defer pool.deinit();
    // Keep a single slot by pinning the rest.
    var pins: [cover_pool.SLOT_COUNT - 1]*art.ArtSource = undefined;
    const first = try heapSource();
    defer first.release();
    var plan = Plan{ .pool = .from(&pool) };
    try std.testing.expect(plan.append(heapOp(first)));
    const slot = plan.ops[0].source;
    var pinned: usize = 0;
    var extras: [cover_pool.SLOT_COUNT]*art.ArtSource = undefined;
    var made: usize = 0;
    defer for (extras[0..made]) |s| s.release();
    while (pinned < pins.len) : (pinned += 1) {
        const s = try heapSource();
        extras[made] = s;
        made += 1;
        const staged = pool.stage(s).?;
        staged.retain();
        pins[pinned] = staged;
    }
    defer for (pins[0..pinned]) |s| s.release();
    const overflow = try heapSource();
    defer overflow.release();
    try std.testing.expect(!plan.append(heapOp(overflow)));
    try std.testing.expect(!plan.valid);
    plan.release();
    try std.testing.expectEqual(@as(u32, 1), slot.references.load(.acquire));
}
