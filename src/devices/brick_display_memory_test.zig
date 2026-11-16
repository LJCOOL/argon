//! Checks the Brick's ION-backed artwork memory against a fake ION backend.

const std = @import("std");
const dm = @import("brick/display_memory.zig");

var events: [8][]const u8 = undefined;
var event_count: usize = 0;
var fake_ino: u64 = 77;
var fake_open = true;
var freed_padd: u64 = 0;
var backing: [4096]u8 align(4096) = undefined;

fn record(e: []const u8) void {
    events[event_count] = e;
    event_count += 1;
}

const fake = struct {
    fn open() bool {
        return fake_open;
    }
    fn alloc(len: usize) ?dm.IonBuffer {
        record("alloc");
        return .{ .handle = 3, .fd = 9, .bytes = backing[0..len] };
    }
    fn free(buffer: dm.IonBuffer) void {
        _ = buffer;
        record("close");
    }
    fn sync(fd: i32) void {
        _ = fd;
        record("sync");
    }
    fn ino(fd: i32) u64 {
        _ = fd;
        return fake_ino;
    }
    fn onFree(padd: u64) void {
        freed_padd = padd;
        record("on_free");
    }
};

const backend: dm.Backend = .{ .open = fake.open, .alloc = fake.alloc, .free = fake.free, .sync = fake.sync, .ino = fake.ino };

fn reset() void {
    event_count = 0;
    fake_ino = 77;
    fake_open = true;
    freed_padd = 0;
    dm.withBackend(backend);
    dm.on_free = null;
}

test "alloc returns a buffer whose padd is the inode and never zero" {
    reset();
    var buffer = dm.DisplayMemory.alloc(4096) orelse return error.NoBuffer;
    try std.testing.expectEqual(@as(u64, 77), buffer.padd);
    try std.testing.expectEqual(@as(i32, 9), buffer.fd);
    try std.testing.expectEqual(@as(u32, 4096), buffer.alloc_bytes);
    dm.DisplayMemory.free(&buffer);

    reset();
    fake_ino = 0;
    try std.testing.expect(dm.DisplayMemory.alloc(4096) == null);
    try std.testing.expectEqualStrings("close", events[event_count - 1]);
}

test "free calls on_free with padd before closing" {
    reset();
    dm.on_free = fake.onFree;
    var buffer = dm.DisplayMemory.alloc(4096) orelse return error.NoBuffer;
    dm.DisplayMemory.free(&buffer);
    try std.testing.expectEqual(@as(u64, 77), freed_padd);
    try std.testing.expectEqualStrings("on_free", events[1]);
    try std.testing.expectEqualStrings("close", events[2]);
}

test "flush syncs the dma-buf" {
    reset();
    var buffer = dm.DisplayMemory.alloc(4096) orelse return error.NoBuffer;
    dm.DisplayMemory.flush(&buffer, 100);
    try std.testing.expectEqualStrings("sync", events[1]);
    dm.DisplayMemory.free(&buffer);
}

test "isOpen is false when ION cannot be opened" {
    reset();
    fake_open = false;
    try std.testing.expect(!dm.DisplayMemory.isOpen());
    try std.testing.expect(dm.DisplayMemory.alloc(4096) == null);
}
