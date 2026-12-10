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

/// Gives the fixed destination geometry the MI GFX submit path assumes.
pub const Screen = struct { width: u32, height: u32, stride_px: u32 };

/// Holds the fb's physical base and the MMA regions logical frames may come from.
pub const FlipRotator = struct {
    gfx: Gfx,
    /// Gives the destination geometry the blit backend assumes; other frames go to the CPU.
    screen: Screen,
    fb_padd: ?u64 = null,
    /// Reports that the fb base was read, successfully or not, so a failure is not retried per frame.
    /// Stored with release after `fb_padd` is written, so an acquire load publishes it.
    fb_probed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Set after a submitted blit could not be waited on; later frames go to the CPU.
    disabled: bool = false,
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
        if (self.disabled or job.orientation != .rotated_180) return false;
        if (job.width != self.screen.width or job.height != self.screen.height or job.dst_stride_px != self.screen.stride_px) return false;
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
        // The blit is in flight: a CPU fallback would race it on the same page, so report it done.
        if (self.gfx.waitFence(fence) != 0) self.disabled = true;
        return true;
    }

    /// Returns the display rotator over this instance; `self` must outlive the display.
    pub fn rotator(self: *FlipRotator) display.Rotator {
        return .{ .ctx = self, .copyFn = copy };
    }
};
