//! Tests the fixed graphics-memory cover pool with a heap-backed fake provider.

const std = @import("std");
const art = @import("art");
const device = @import("device");
const cover_pool = @import("cover_pool.zig");

const testing = std.testing;
const SLOT_BYTES: u32 = 64;

const FakeMemory = struct {
    const Buffer = device.DisplayMemory.Buffer;
    var allocated: usize = 0;
    var fail_after: ?usize = null;

    fn reset(limit: ?usize) void {
        allocated = 0;
        fail_after = limit;
    }

    pub fn isOpen() bool {
        return true;
    }

    pub fn alloc(size: u32) ?Buffer {
        if (fail_after) |limit| if (allocated >= limit) return null;
        const bytes = testing.allocator.alloc(u8, size) catch return null;
        allocated += 1;
        return .{ .padd = 0x1000 * allocated, .vadd = bytes.ptr, .alloc_bytes = size };
    }

    pub fn free(buffer: *Buffer) void {
        testing.allocator.free(buffer.vadd[0..buffer.alloc_bytes]);
    }
};

const Pool = cover_pool.CoverPoolFor(FakeMemory);

fn makeSource(fill: u8) !*art.ArtSource {
    const src = try testing.allocator.create(art.ArtSource);
    const pixels = try testing.allocator.alloc(u8, 16);
    @memset(pixels, fill);
    src.* = .{ .allocator = testing.allocator, .pixels = pixels, .byte_len = 16, .width = 2, .height = 2, .stride_bytes = 8 };
    return src;
}

test "hit does not copy" {
    FakeMemory.reset(null);
    var pool = Pool.init(SLOT_BYTES);
    defer pool.deinit();
    const a = try makeSource(1);
    defer a.release();
    const first = pool.stage(a).?;
    const second = pool.stage(a).?;
    try testing.expect(first == second);
    try testing.expectEqual(@as(u32, 1), pool.misses);
}

test "miss copies pixels and marks dirty" {
    FakeMemory.reset(null);
    var pool = Pool.init(SLOT_BYTES);
    defer pool.deinit();
    const a = try makeSource(7);
    defer a.release();
    const slot = pool.stage(a).?;
    try testing.expectEqualSlices(u8, a.pixels, slot.pixels);
    try testing.expect(slot.dirty.load(.acquire));
    try testing.expect(slot.physicalAddress() != null);
    try testing.expectEqual(@as(u32, 2), slot.width);
}

test "busy slots are never evicted" {
    FakeMemory.reset(null);
    var pool = Pool.init(SLOT_BYTES);
    defer pool.deinit();
    var sources: [cover_pool.SLOT_COUNT + 1]*art.ArtSource = undefined;
    for (&sources, 0..) |*s, i| s.* = try makeSource(@intCast(i));
    defer for (sources) |s| s.release();
    var slots: [cover_pool.SLOT_COUNT]*art.ArtSource = undefined;
    for (slots[0..], 0..) |*slot, i| {
        slot.* = pool.stage(sources[i]).?;
        slot.*.retain();
    }
    try testing.expect(pool.stage(sources[8]) == null);
    try testing.expectEqual(@as(u32, 1), pool.exhausted);
    slots[3].release();
    try testing.expect(pool.stage(sources[8]).? == slots[3]);
    for (slots, 0..) |slot, i| if (i != 3) slot.release();
}

test "least recently used free slot is reused" {
    FakeMemory.reset(null);
    var pool = Pool.init(SLOT_BYTES);
    defer pool.deinit();
    var sources: [cover_pool.SLOT_COUNT + 1]*art.ArtSource = undefined;
    for (&sources, 0..) |*s, i| s.* = try makeSource(@intCast(i));
    defer for (sources) |s| s.release();
    var slots: [cover_pool.SLOT_COUNT]*art.ArtSource = undefined;
    for (slots[0..], 0..) |*slot, i| slot.* = pool.stage(sources[i]).?;
    _ = pool.stage(sources[1]).?;
    const reused = pool.stage(sources[8]).?;
    try testing.expect(reused == slots[0]);
}

test "bound source is retained until evicted" {
    FakeMemory.reset(null);
    var pool = Pool.init(SLOT_BYTES);
    defer pool.deinit();
    const a = try makeSource(1);
    defer a.release();
    _ = pool.stage(a).?;
    try testing.expectEqual(@as(u32, 2), a.references.load(.acquire));
    var others: [cover_pool.SLOT_COUNT]*art.ArtSource = undefined;
    for (&others, 0..) |*s, i| s.* = try makeSource(@intCast(i));
    defer for (others) |s| s.release();
    for (others) |s| _ = pool.stage(s).?;
    try testing.expectEqual(@as(u32, 1), a.references.load(.acquire));
}

test "partial allocation keeps what it got" {
    FakeMemory.reset(3);
    var pool = Pool.init(SLOT_BYTES);
    defer pool.deinit();
    try testing.expectEqual(@as(usize, 3), pool.slotCount());
}

test "already physical sources pass through" {
    FakeMemory.reset(null);
    var pool = Pool.init(SLOT_BYTES);
    defer pool.deinit();
    const a = try makeSource(1);
    var buffer = FakeMemory.alloc(16).?;
    testing.allocator.free(a.pixels);
    a.pixels = buffer.vadd[0..16];
    a.mma = buffer;
    defer {
        a.mma = null;
        FakeMemory.free(&buffer);
        testing.allocator.destroy(a);
    }
    try testing.expect(pool.stage(a).? == a);
    try testing.expectEqual(@as(u32, 0), pool.misses);
}

test "deinit releases bound sources" {
    FakeMemory.reset(null);
    var pool = Pool.init(SLOT_BYTES);
    const a = try makeSource(1);
    const b = try makeSource(2);
    _ = pool.stage(a).?;
    _ = pool.stage(b).?;
    a.release();
    b.release();
    pool.deinit();
}
