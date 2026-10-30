const std = @import("std");
const subject = @import("audio_ring.zig");

test "discard empties the queue and leaves head untouched" {
    var head = std.atomic.Value(u32).init(200);
    var tail = std.atomic.Value(u32).init(40);
    subject.discardQueued(&head, &tail);
    try std.testing.expectEqual(@as(u32, 200), head.load(.acquire));
    try std.testing.expectEqual(@as(u32, 200), tail.load(.acquire));
}

test "producer publishing after a flush keeps only new samples" {
    var head = std.atomic.Value(u32).init(100);
    var tail = std.atomic.Value(u32).init(0);
    const stale_head = head.load(.monotonic);
    subject.discardQueued(&head, &tail);
    head.store(stale_head +% 20, .release);
    try std.testing.expectEqual(@as(u32, 20), head.load(.acquire) -% tail.load(.acquire));
}

test "discard is correct across index wraparound" {
    var head = std.atomic.Value(u32).init(5);
    var tail = std.atomic.Value(u32).init(std.math.maxInt(u32) - 10);
    subject.discardQueued(&head, &tail);
    head.store(head.load(.monotonic) +% 8, .release);
    try std.testing.expectEqual(@as(u32, 8), head.load(.acquire) -% tail.load(.acquire));
}
