//! Turns an upright logical frame 180 degrees into an fb page with one MI GFX `rotate_180` blit.
//! MI GFX reads physical memory, so the logical frame must live in a registered MMA buffer and the
//! fb's physical base must be known; otherwise `copy` returns false and the display copies on the CPU.
//! The blitter is reached through `Gfx` so host tests can record calls.

const std = @import("std");
const display = @import("../display/display.zig");

/// Names the MI GFX operations the rotator uses.
pub const Gfx = struct {
    isOpen: *const fn () bool,
    /// Flushes `bytes` of CPU cache at `vadd` so the blitter sees the frame.
    flush: *const fn (vadd: [*]const u8, bytes: u32) void,
    /// Blits `w` x `h` ARGB8888 from `src_padd` (row stride `stride_bytes`) to the fb page at `dst_padd`, rotated 180.
    blitRotate180: *const fn (src_padd: u64, dst_padd: u64, w: u32, h: u32, stride_bytes: u32, fence: *u16) i32,
    waitFence: *const fn (fence: u16) i32,
};

/// Describes CPU-mapped memory the blitter can read by physical address.
pub const Region = struct { padd: u64, vadd: [*]const u8, bytes: usize };

/// Holds the fb's physical base and the MMA regions logical frames may come from.
pub const FlipRotator = struct {
    gfx: Gfx,
    fb_padd: ?u64 = null,
    regions: [max_regions]?Region = @splat(null),

    const max_regions = 4;

    /// Adds memory that logical frames may be drawn into; returns false when the table is full.
    pub fn register(self: *FlipRotator, region: Region) bool {
        for (&self.regions) |*slot| {
            if (slot.* == null) {
                slot.* = region;
                return true;
            }
        }
        return false;
    }

    /// Removes a region registered earlier at `vadd`.
    pub fn unregister(self: *FlipRotator, vadd: [*]const u8) void {
        for (&self.regions) |*slot| {
            if (slot.*) |r| if (r.vadd == vadd) {
                slot.* = null;
            };
        }
    }

    fn physical(self: *const FlipRotator, bytes: []const u8) ?u64 {
        const start = @intFromPtr(bytes.ptr);
        for (self.regions) |slot| {
            const r = slot orelse continue;
            const base = @intFromPtr(r.vadd);
            if (start >= base and start - base <= r.bytes and r.bytes - (start - base) >= bytes.len)
                return r.padd + (start - base);
        }
        return null;
    }

    fn copy(ctx: *anyopaque, job: *const display.Copy) bool {
        const self: *FlipRotator = @ptrCast(@alignCast(ctx));
        if (job.orientation != .rotated_180) return false;
        const fb_padd = self.fb_padd orelse return false;
        if (!self.gfx.isOpen()) return false;
        const pixels = @as(usize, job.width) * job.height;
        if (job.src.len < pixels) return false;
        const src_bytes = std.mem.sliceAsBytes(job.src[0..pixels]);
        const src_padd = self.physical(src_bytes) orelse return false;
        const byte_count = std.math.cast(u32, src_bytes.len) orelse return false;
        self.gfx.flush(src_bytes.ptr, byte_count);
        var fence: u16 = 0;
        if (self.gfx.blitRotate180(src_padd, fb_padd + job.dst_offset_bytes, job.width, job.height, job.width * 4, &fence) != 0) return false;
        return self.gfx.waitFence(fence) == 0;
    }

    /// Returns the display rotator over this instance; `self` must outlive the display.
    pub fn rotator(self: *FlipRotator) display.Rotator {
        return .{ .ctx = self, .copyFn = copy };
    }
};
