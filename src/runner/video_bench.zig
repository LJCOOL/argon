//! Tracks benchmark checkpoint frame hashes requested during a video session.

const clock = @import("video_clock.zig");
const frame_ops = @import("video_frame.zig");

const SoftwareFrame = frame_ops.SoftwareFrame;

/// Holds benchmark hashing requests and results; main thread only.
const Bench = struct {
    hash_request: ?u2 = null,
    frame_hashes: [3]?u64 = .{ null, null, null },
    hash_cost_ns: u64 = 0,
};

var bench: Bench = .{};

/// Requests a one-shot hash of the next valid software frame for a checkpoint.
pub fn requestBenchmarkFrameHash(slot: u2) void {
    if (slot >= bench.frame_hashes.len) return;
    bench.hash_request = slot;
    bench.hash_cost_ns = 0;
}

/// Returns the three checkpoint hashes captured during this video session.
pub fn benchmarkFrameHashes() [3]?u64 {
    return bench.frame_hashes;
}

/// Takes and clears the most recent checkpoint hash cost.
pub fn takeBenchmarkHashCostNs() u64 {
    const cost = bench.hash_cost_ns;
    bench.hash_cost_ns = 0;
    return cost;
}

/// Clears checkpoint hashes, pending requests, and one-shot timing state.
pub fn resetBenchmarkFrameHashes() void {
    bench.hash_request = null;
    bench.frame_hashes = .{ null, null, null };
    bench.hash_cost_ns = 0;
}

/// Returns the checkpoint slot awaiting a hash, if any.
pub fn pendingSlot() ?u2 {
    return bench.hash_request;
}

/// Consumes the pending request for `slot`, hashing `frame` and timing it when present.
pub fn completeRequest(slot: u2, frame: ?SoftwareFrame) void {
    bench.hash_request = null;
    bench.hash_cost_ns = 0;
    if (frame) |software_frame| {
        const hash_start_ns = clock.nowNs();
        bench.frame_hashes[slot] = frame_ops.benchmarkFrameHash(software_frame);
        bench.hash_cost_ns = clock.nowNs() -| hash_start_ns;
    }
}
