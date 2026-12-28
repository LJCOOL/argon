//! Backs launcher artwork with plain heap memory: the framebuffer presenters read it on the CPU.

const std = @import("std");

var next_id: std.atomic.Value(u64) = .init(1);

/// Allocates and frees launcher artwork on the heap.
pub const DisplayMemory = struct {
    /// Identifies one allocation.
    pub const Buffer = struct {
        /// Gives a nonzero id, unique for the life of the process; not a physical address.
        padd: u64,
        /// Points to the allocated bytes.
        vadd: [*]u8,
        /// Gives the allocation size in bytes.
        alloc_bytes: u32,
    };

    /// Reports true: heap memory is always available.
    pub fn isOpen() bool {
        return true;
    }

    /// Allocates `size` bytes, or returns null when `size` is zero or memory is exhausted.
    pub fn alloc(size: u32) ?Buffer {
        if (size == 0) return null;
        const bytes = std.heap.page_allocator.alloc(u8, size) catch return null;
        return .{ .padd = next_id.fetchAdd(1, .monotonic), .vadd = bytes.ptr, .alloc_bytes = size };
    }

    /// Releases a buffer.
    pub fn free(buffer: *Buffer) void {
        std.heap.page_allocator.free(buffer.vadd[0..buffer.alloc_bytes]);
        buffer.* = undefined;
    }

    /// Does nothing: the CPU reads the same memory it wrote.
    pub fn flush(buffer: *const Buffer, used_bytes: u32) void {
        _ = .{ buffer, used_bytes };
    }
};
