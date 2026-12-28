//! Provides a fixed set of graphics-memory slots that visible covers are staged into.

const std = @import("std");
const art = @import("art");
const device = @import("device");

/// Sets the number of graphics-memory slots in one pool.
pub const SLOT_COUNT: usize = 8;

/// Builds a pool over a graphics-memory provider shaped like `device.DisplayMemory`.
pub fn CoverPoolFor(comptime Memory: type) type {
    return struct {
        const Self = @This();

        /// Holds one graphics-backed source and the heap source it mirrors.
        const Slot = struct {
            source: art.ArtSource,
            bound: ?*art.ArtSource,
            last_used: u64,
        };

        slots: [SLOT_COUNT]Slot = undefined,
        count: usize = 0,
        slot_bytes: u32,
        tick: u64 = 0,
        /// Counts stagings that copied pixels into a slot.
        misses: u32 = 0,
        /// Counts stagings that found every slot in use.
        exhausted: u32 = 0,

        /// Allocates up to `SLOT_COUNT` buffers of `slot_bytes` and stops at the first failure.
        /// Slots are handed out by address, so the pool must not move after the first `stage`.
        pub fn init(slot_bytes: u32) Self {
            var self: Self = .{ .slot_bytes = slot_bytes };
            if (!Memory.isOpen()) return self;
            while (self.count < SLOT_COUNT) : (self.count += 1) {
                const buffer = Memory.alloc(slot_bytes) orelse break;
                self.slots[self.count] = .{
                    .source = .{
                        .allocator = std.heap.page_allocator,
                        .pixels = buffer.vadd[0..slot_bytes],
                        .byte_len = 0,
                        .width = 0,
                        .height = 0,
                        .stride_bytes = 0,
                        .mma = buffer,
                    },
                    .bound = null,
                    .last_used = 0,
                };
            }
            return self;
        }

        /// Releases bound sources and frees every buffer; every slot must be unreferenced by plans.
        pub fn deinit(self: *Self) void {
            for (self.slots[0..self.count]) |*slot| {
                std.debug.assert(slot.source.references.load(.acquire) == 1);
                if (slot.bound) |bound| bound.release();
                var buffer = slot.source.mma.?;
                Memory.free(&buffer);
            }
            self.count = 0;
        }

        /// Reports how many slots were allocated.
        pub fn slotCount(self: *const Self) usize {
            return self.count;
        }

        /// Returns a graphics-backed source holding `source`'s pixels, or null when none is available.
        pub fn stage(self: *Self, source: *art.ArtSource) ?*art.ArtSource {
            if (source.physicalAddress() != null) return source;
            self.tick += 1;
            for (self.slots[0..self.count]) |*slot| {
                if (slot.bound == source) {
                    slot.last_used = self.tick;
                    return &slot.source;
                }
            }
            if (source.byte_len > self.slot_bytes) return null;

            var victim: ?*Slot = null;
            for (self.slots[0..self.count]) |*slot| {
                if (slot.source.references.load(.acquire) != 1) continue;
                if (victim == null or slot.last_used < victim.?.last_used) victim = slot;
            }
            const slot = victim orelse {
                self.exhausted += 1;
                return null;
            };

            if (slot.bound) |old| old.release();
            source.retain();
            slot.bound = source;
            @memcpy(slot.source.pixels.ptr[0..source.byte_len], source.pixels[0..source.byte_len]);
            slot.source.pixels = slot.source.pixels.ptr[0..source.byte_len];
            slot.source.byte_len = source.byte_len;
            slot.source.width = source.width;
            slot.source.height = source.height;
            slot.source.stride_bytes = source.stride_bytes;
            slot.source.dirty.store(true, .release);
            slot.last_used = self.tick;
            self.misses += 1;
            return &slot.source;
        }
    };
}

/// Pool over the device's display memory.
pub const CoverPool = CoverPoolFor(device.DisplayMemory);
