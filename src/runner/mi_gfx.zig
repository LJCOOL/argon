//! Provides runner limits and synchronization around the shared MI_GFX backend.

const std = @import("std");
const display_effect = @import("display_effect");
const mi_gfx_backend = @import("mi_gfx_backend");

const SCREEN_WIDTH: u32 = 752;
const SCREEN_HEIGHT: u32 = 560;
const SCREEN_STRIDE_BYTES: u32 = SCREEN_WIDTH * 4;
const MAX_STAGING_WIDTH: u32 = SCREEN_WIDTH;
const MAX_STAGING_HEIGHT: u32 = SCREEN_HEIGHT;
const STAGING_MAX_BYTES: u32 = SCREEN_HEIGHT * SCREEN_STRIDE_BYTES / 2;
const STAGING_ALLOC_BYTES: u32 = mi_gfx_backend.allocationBytes(STAGING_MAX_BYTES).?;
const RGB565_BYTES_PER_PIXEL: u32 = 2;
const ARGB8888_BYTES_PER_PIXEL: u32 = 4;
const SCANLINE_MASK_STRIDE_BYTES: u32 = 16;
const SCANLINE_MASK_MAX_BYTES: u32 = MAX_STAGING_HEIGHT * SCANLINE_MASK_STRIDE_BYTES;

var staging: ?mi_gfx_backend.MmaBuffer = null;
var scanline_mask: ?mi_gfx_backend.MmaBuffer = null;
var staging_mutex: std.atomic.Mutex = .unlocked;

/// Supplies optional device diagnostics to the shared MI_GFX backend.
pub fn setLogger(log_fn: ?*const fn (msg: []const u8) void) void {
    mi_gfx_backend.setLogger(log_fn);
}

/// Loads the vendor MI_SYS and MI_GFX libraries.
pub fn loadLibs() bool {
    return mi_gfx_backend.loadLibs();
}

/// Opens MI_GFX and allocates the runner's bounded staging buffer.
pub fn initMma() bool {
    if (isInitialized()) return true;
    if (!mi_gfx_backend.open()) return false;

    staging = mi_gfx_backend.allocMma(STAGING_MAX_BYTES);
    if (staging == null) {
        mi_gfx_backend.close();
        return false;
    }
    scanline_mask = mi_gfx_backend.allocMma(SCANLINE_MASK_MAX_BYTES);
    return true;
}

/// Reports whether MI_GFX and the runner staging buffer are ready.
pub fn isInitialized() bool {
    return mi_gfx_backend.isOpen() and staging != null;
}

/// Returns the mapped runner staging allocation.
pub fn stagingPtr() ?[*]u8 {
    if (staging) |buffer| return buffer.vadd;
    return null;
}

/// Holds the runner staging buffer until the worker finishes its hardware job.
pub fn acquireStaging() void {
    while (!staging_mutex.tryLock()) std.atomic.spinLoopHint();
}

/// Releases the staging buffer after hardware submission completes.
pub fn releaseStaging() callconv(.c) void {
    staging_mutex.unlock();
}

/// Flushes CPU writes from the runner staging allocation before MI_GFX reads them.
pub fn flushStaging(bytes: u32) void {
    if (staging) |*buffer| mi_gfx_backend.flushMma(buffer, bytes);
}

/// Reports whether the scanline mask allocation is ready.
pub fn scanlineMaskAvailable() bool {
    return scanline_mask != null;
}

/// Returns the cache-aligned stride for a one-pixel ARGB8888 mask.
pub fn scanlineMaskStrideBytes() ?u32 {
    return SCANLINE_MASK_STRIDE_BYTES;
}

/// Fills the scanline mask from source-row indices.
pub fn prepareScanlineMask(source_rows: []const u32) bool {
    const buffer = scanline_mask orelse return false;
    if (source_rows.len == 0 or source_rows.len > MAX_STAGING_HEIGHT) return false;

    const used_bytes = @as(usize, source_rows.len) * SCANLINE_MASK_STRIDE_BYTES;
    @memset(buffer.vadd[0..used_bytes], 0);
    for (source_rows, 0..) |source_row, row| {
        const offset = row * @as(usize, SCANLINE_MASK_STRIDE_BYTES);
        std.mem.writeInt(
            u32,
            buffer.vadd[offset..][0..4],
            display_effect.scanlineMaskPixel(source_row),
            .little,
        );
    }
    return true;
}

/// Submits the runner's RGB565 staging buffer to an ARGB8888 framebuffer address.
pub fn submitBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    if (!isInitialized() or dst_padd == 0) return -1;
    if (!isValidBlit(src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h)) return -2;

    flushStaging(src_h * src_stride_bytes);
    var fence: u16 = 0;
    const rc_blit = mi_gfx_backend.submitRgb565FromAddr(
        staging.?.padd,
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        &fence,
    );
    if (rc_blit != 0) return rc_blit;
    return mi_gfx_backend.waitFence(fence);
}

/// Submits the runner's ARGB8888 staging buffer with the vendor's nearest/rotated mode.
pub fn submitArgb8888BlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    if (!isInitialized() or dst_padd == 0) return -1;
    if (!isValidArgb8888Blit(src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h)) return -2;

    flushStaging(src_h * src_stride_bytes);
    var fence: u16 = 0;
    const rc_blit = mi_gfx_backend.submitArgb8888FromAddr(
        staging.?.padd,
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        &fence,
    );
    if (rc_blit != 0) return rc_blit;
    return mi_gfx_backend.waitFence(fence);
}

/// Submits an RGB565 frame and blends source-parity scanlines into its framebuffer output.
pub fn submitScanlineBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    const rc_primary = submitBlitToAddr(
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
    );
    if (rc_primary != 0) return rc_primary;
    return submitScanlineOverlay(dst_padd, src_h, dst_x, dst_y, dst_w, dst_h, .none);
}

/// Submits an ARGB8888 frame and blends source-parity scanlines into its rotated output.
pub fn submitArgb8888ScanlinesBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    const rc_primary = submitArgb8888BlitToAddr(
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
    );
    if (rc_primary != 0) return rc_primary;
    return submitScanlineOverlay(dst_padd, src_h, dst_x, dst_y, dst_w, dst_h, .rotate_180);
}

fn submitScanlineOverlay(
    dst_padd: u64,
    src_h: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: mi_gfx_backend.Rotation,
) i32 {
    if (!isInitialized() or !scanlineMaskAvailable() or dst_padd == 0) return -1;
    if (!isValidArgb8888Blit(1, src_h, SCANLINE_MASK_STRIDE_BYTES, dst_x, dst_y, dst_w, dst_h)) return -2;

    if (scanline_mask) |*buffer| mi_gfx_backend.flushMma(buffer, src_h * SCANLINE_MASK_STRIDE_BYTES);
    var fence: u16 = 0;
    const rc_blend = mi_gfx_backend.submitArgb8888BlendFromAddr(
        scanline_mask.?.padd,
        dst_padd,
        1,
        src_h,
        SCANLINE_MASK_STRIDE_BYTES,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        rotation,
        &fence,
    );
    if (rc_blend != 0) return rc_blend;
    return mi_gfx_backend.waitFence(fence);
}

/// Releases the runner staging allocation while keeping MI_GFX open.
pub fn deinitMma() void {
    if (scanline_mask) |*buffer| mi_gfx_backend.freeMma(buffer);
    scanline_mask = null;
    if (staging) |*buffer| mi_gfx_backend.freeMma(buffer);
    staging = null;
}

/// Closes MI_GFX after the runner has released its staging allocation.
pub fn closeDev() void {
    mi_gfx_backend.close();
}

/// Reports whether the vendor libraries loaded successfully.
pub fn isLoaded() bool {
    return mi_gfx_backend.isLoaded();
}

/// Computes the padded RGB565 runner staging stride in bytes.
pub fn stagingStrideBytes(width: u32) ?u32 {
    return stagingStrideBytesFor(RGB565_BYTES_PER_PIXEL, width);
}

/// Computes the padded ARGB8888 runner staging stride in bytes.
pub fn stagingArgb8888StrideBytes(width: u32) ?u32 {
    return stagingStrideBytesFor(ARGB8888_BYTES_PER_PIXEL, width);
}

fn stagingStrideBytesFor(bytes_per_pixel: u32, width: u32) ?u32 {
    if (width == 0 or width > MAX_STAGING_WIDTH) return null;
    const stride_pixels = std.math.add(u32, width, 7) catch return null;
    return mi_gfx_backend.strideBytes(bytes_per_pixel, stride_pixels & ~@as(u32, 7));
}

/// Validates RGB565 source and destination bounds before a vendor blit.
pub fn isValidBlit(
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) bool {
    return isValidBlitFor(RGB565_BYTES_PER_PIXEL, src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h);
}

/// Validates ARGB8888 source and destination bounds before a vendor blit.
pub fn isValidArgb8888Blit(
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) bool {
    return isValidBlitFor(ARGB8888_BYTES_PER_PIXEL, src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h);
}

fn isValidBlitFor(
    bytes_per_pixel: u32,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) bool {
    if (src_w == 0 or src_h == 0) return false;
    if (src_w > MAX_STAGING_WIDTH or src_h > MAX_STAGING_HEIGHT) return false;
    if (@as(u64, src_stride_bytes) < @as(u64, src_w) * bytes_per_pixel) return false;
    if (src_stride_bytes % 16 != 0) return false;
    if (@as(u64, src_h) * @as(u64, src_stride_bytes) > STAGING_MAX_BYTES) return false;
    if (dst_w == 0 or dst_h == 0) return false;
    if (dst_x > SCREEN_WIDTH or dst_y > SCREEN_HEIGHT) return false;
    if (dst_w > SCREEN_WIDTH - dst_x or dst_h > SCREEN_HEIGHT - dst_y) return false;
    return true;
}

/// Computes a framebuffer page's physical address without narrowing arithmetic.
pub fn pagePhysicalAddress(base: u64, page: u32, yres: u32, line_length: u32) u64 {
    return mi_gfx_backend.pagePhysicalAddress(base, page, yres, line_length);
}

test "wrapper constants describe the recovered Flip surface" {
    try std.testing.expectEqual(@as(u32, 842240), STAGING_MAX_BYTES);
    try std.testing.expectEqual(@as(u32, 843776), STAGING_ALLOC_BYTES);
}
