//! Single-producer single-consumer ring index operations shared by the audio threads.

const std = @import("std");

/// Drops queued samples by moving tail to head; assume only the consumer calls this.
pub fn discardQueued(head: *const std.atomic.Value(u32), tail: *std.atomic.Value(u32)) void {
    tail.store(head.load(.acquire), .release);
}
