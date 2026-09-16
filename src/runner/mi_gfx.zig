//! Loads vendor MI_GFX and provides bounded RGB565 and ARGB8888 blit surfaces.

const std = @import("std");

const c = @cImport({
    @cInclude("dlfcn.h");
});

const SCREEN_WIDTH: u32 = 752;
const SCREEN_HEIGHT: u32 = 560;
const SCREEN_STRIDE_BYTES: u32 = SCREEN_WIDTH * 4;
const MAX_STAGING_WIDTH: u32 = SCREEN_WIDTH;
const MAX_STAGING_HEIGHT: u32 = SCREEN_HEIGHT;
const STAGING_MAX_BYTES: u32 = SCREEN_HEIGHT * SCREEN_STRIDE_BYTES / 2;
const STAGING_ALLOC_BYTES: u32 = (STAGING_MAX_BYTES + 4095) & ~@as(u32, 4095);
const CACHE_PAGE_BYTES: u32 = 4096;
const E_MI_GFX_FMT_RGB565: i32 = 0x06;
const E_MI_GFX_FMT_ARGB8888: i32 = 0x0b;
const E_MI_GFX_DFB_BLD_ONE: i32 = 1;
const E_MI_GFX_ROTATE_180: i32 = 2;
const E_MI_GFX_BITBLT_MODE_NEAREST: i32 = 1;
const RGB565_BYTES_PER_PIXEL: u32 = 2;
const ARGB8888_BYTES_PER_PIXEL: u32 = 4;

const GfxSurface = extern struct {
    phyAddr: u64 = 0,
    eColorFmt: i32 = 0,
    u32Width: u32 = 0,
    u32Height: u32 = 0,
    u32Stride: u32 = 0,
};

const GfxRect = extern struct {
    s32Xpos: i32 = 0,
    s32Ypos: i32 = 0,
    u32Width: u32 = 0,
    u32Height: u32 = 0,
};

const GfxOpt = extern struct {
    clip_rect: GfxRect = .{},
    src_color_key: [20]u8 = [_]u8{0} ** 20,
    dst_color_key: [20]u8 = [_]u8{0} ** 20,
    eSrcDfbBldOp: i32 = 0,
    eDstDfbBldOp: i32 = 0,
    eMirror: i32 = 0,
    eRotate: i32 = 0,
    eDFBBlendFlag: i32 = 0,
    u32GlobalSrcConstColor: u32 = 0,
    u32GlobalDstConstColor: u32 = 0,
};

const GfxOptNearest = extern struct {
    clip_rect: GfxRect = .{},
    src_color_key: [20]u8 = [_]u8{0} ** 20,
    dst_color_key: [20]u8 = [_]u8{0} ** 20,
    eSrcDfbBldOp: i32 = 0,
    eDstDfbBldOp: i32 = 0,
    eMirror: i32 = 0,
    eRotate: i32 = E_MI_GFX_ROTATE_180,
    eDFBBlendFlag: i32 = 0,
    eMode: i32 = E_MI_GFX_BITBLT_MODE_NEAREST,
    u32GlobalSrcConstColor: u32 = 0,
    u32GlobalDstConstColor: u32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(GfxSurface) == 24);
    std.debug.assert(@sizeOf(GfxRect) == 16);
    std.debug.assert(@sizeOf(GfxOpt) == 84);
    std.debug.assert(@offsetOf(GfxOpt, "clip_rect") == 0);
    std.debug.assert(@offsetOf(GfxOpt, "eSrcDfbBldOp") == 0x38);
    std.debug.assert(@offsetOf(GfxOpt, "eRotate") == 0x44);
    std.debug.assert(@sizeOf(GfxOptNearest) == 88);
    std.debug.assert(@offsetOf(GfxOptNearest, "eMode") == 0x4c);
    std.debug.assert(@offsetOf(GfxOptNearest, "u32GlobalSrcConstColor") == 0x50);
    std.debug.assert(@offsetOf(GfxOptNearest, "u32GlobalDstConstColor") == 0x54);
}

const FnMiSysInit = *const fn (soc_id: u16) callconv(.c) i32;
const FnMiSysMmaAlloc = *const fn (heap_name: ?[*:0]const u8, size: u32, padd: *u64) callconv(.c) i32;
const FnMiSysMmaFree = *const fn (padd: u64) callconv(.c) i32;
const FnMiSysMmap = *const fn (padd: u64, size: u32, vaddr: *?*anyopaque, cache: i32) callconv(.c) i32;
const FnMiSysMunmap = *const fn (vaddr: *anyopaque, size: u32) callconv(.c) i32;
const FnMiSysFlushInvCache = *const fn (vaddr: *anyopaque, size: u32) callconv(.c) i32;
const FnMiGfxOpen = *const fn () callconv(.c) i32;
const FnMiGfxClose = *const fn () callconv(.c) i32;
const FnMiGfxBitBlit = *const fn (*GfxSurface, *GfxRect, *GfxSurface, *GfxRect, *GfxOpt, *u16) callconv(.c) i32;
const FnMiGfxWaitAllDone = *const fn (wait_all_done: i32, fence: u16) callconv(.c) i32;

var logger: ?*const fn (msg: []const u8) void = null;
var gfx_lib: ?*anyopaque = null;
var loaded = false;
var device_open = false;
var sys_init_attempted = false;
var staging_padd: u64 = 0;
var staging_vadd: ?*anyopaque = null;
var staging_mutex: std.atomic.Mutex = .unlocked;

var f_mi_sys_init: ?FnMiSysInit = null;
var f_mma_alloc: ?FnMiSysMmaAlloc = null;
var f_mma_free: ?FnMiSysMmaFree = null;
var f_mmap: ?FnMiSysMmap = null;
var f_munmap: ?FnMiSysMunmap = null;
var f_flush_inv_cache: ?FnMiSysFlushInvCache = null;
var f_gfx_open: ?FnMiGfxOpen = null;
var f_gfx_close: ?FnMiGfxClose = null;
var f_bit_blit: ?FnMiGfxBitBlit = null;
var f_wait_all_done: ?FnMiGfxWaitAllDone = null;

fn logMsg(msg: []const u8) void {
    if (logger) |f| f(msg);
}

fn logFmt(comptime fmt: []const u8, args: anytype) void {
    if (logger) |f| {
        var buffer: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buffer, fmt, args) catch return;
        f(msg);
    }
}

fn castSymbol(comptime T: type, symbol: ?*anyopaque) ?T {
    const raw = symbol orelse return null;
    return @as(T, @ptrCast(@alignCast(raw)));
}

fn dlsymFrom(comptime T: type, handle: ?*anyopaque, name: [*:0]const u8) ?T {
    return castSymbol(T, c.dlsym(handle, name));
}

fn preloadGlobal(path: [*:0]const u8) ?*anyopaque {
    const handle = c.dlopen(path, c.RTLD_NOW | c.RTLD_GLOBAL);
    if (handle == null) {
        const err = c.dlerror();
        const message: []const u8 = if (err != null) err[0..std.mem.len(err)] else "(null)";
        logFmt("mi_gfx: preload {s} failed: {s}", .{ path, message });
    }
    return handle;
}

/// Supplies optional device diagnostics.
pub fn setLogger(log_fn: ?*const fn (msg: []const u8) void) void {
    logger = log_fn;
}

/// Computes the padded RGB565 source stride in bytes.
pub fn stagingStrideBytes(width: u32) ?u32 {
    return stagingStrideBytesFor(RGB565_BYTES_PER_PIXEL, width);
}

/// Computes the padded ARGB8888 source stride in bytes.
pub fn stagingArgb8888StrideBytes(width: u32) ?u32 {
    return stagingStrideBytesFor(ARGB8888_BYTES_PER_PIXEL, width);
}

fn stagingStrideBytesFor(bytes_per_pixel: u32, width: u32) ?u32 {
    if (width == 0 or width > MAX_STAGING_WIDTH) return null;
    const stride_pixels = (width + 7) & ~@as(u32, 7);
    const stride_bytes = @as(u64, stride_pixels) * bytes_per_pixel;
    if (stride_bytes > std.math.maxInt(u32)) return null;
    return @intCast(stride_bytes);
}

/// Validates source stride and destination bounds before a vendor blit.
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

/// Validates ARGB8888 source stride and destination bounds before a vendor blit.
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

/// Computes a framebuffer page’s physical address without narrowing arithmetic.
pub fn pagePhysicalAddress(base: u64, page: u32, yres: u32, line_length: u32) u64 {
    return base + @as(u64, page) * @as(u64, yres) * @as(u64, line_length);
}

/// Loads vendor libraries and resolves the required MI_SYS and MI_GFX symbols.
pub fn loadLibs() bool {
    if (loaded) return true;

    _ = preloadGlobal("/config/lib/libcam_os_wrapper.so");
    _ = preloadGlobal("/config/lib/libcam_fs_wrapper.so");
    _ = preloadGlobal("/config/lib/libmi_common.so");
    const sys_lib = preloadGlobal("/config/lib/libmi_sys.so");

    f_mi_sys_init = dlsymFrom(FnMiSysInit, sys_lib, "MI_SYS_Init");
    f_mma_alloc = dlsymFrom(FnMiSysMmaAlloc, sys_lib, "MI_SYS_MMA_Alloc");
    f_mma_free = dlsymFrom(FnMiSysMmaFree, sys_lib, "MI_SYS_MMA_Free");
    f_mmap = dlsymFrom(FnMiSysMmap, sys_lib, "MI_SYS_Mmap");
    f_munmap = dlsymFrom(FnMiSysMunmap, sys_lib, "MI_SYS_Munmap");
    f_flush_inv_cache = dlsymFrom(FnMiSysFlushInvCache, sys_lib, "MI_SYS_FlushInvCache");

    gfx_lib = c.dlopen("/config/lib/libmi_gfx.so", c.RTLD_NOW | c.RTLD_GLOBAL);
    if (gfx_lib == null) {
        const err = c.dlerror();
        const message: []const u8 = if (err != null) err[0..std.mem.len(err)] else "(null)";
        logFmt("mi_gfx: dlopen libmi_gfx.so failed: {s}", .{message});
        return false;
    }

    f_gfx_open = dlsymFrom(FnMiGfxOpen, gfx_lib, "MI_GFX_Open");
    f_gfx_close = dlsymFrom(FnMiGfxClose, gfx_lib, "MI_GFX_Close");
    f_bit_blit = dlsymFrom(FnMiGfxBitBlit, gfx_lib, "MI_GFX_BitBlit");
    f_wait_all_done = dlsymFrom(FnMiGfxWaitAllDone, gfx_lib, "MI_GFX_WaitAllDone");

    if (f_mma_alloc == null or f_mma_free == null or f_mmap == null or
        f_munmap == null or f_flush_inv_cache == null or f_gfx_open == null or
        f_gfx_close == null or f_bit_blit == null or f_wait_all_done == null)
    {
        logMsg("mi_gfx: required symbol missing");
        _ = c.dlclose(gfx_lib);
        gfx_lib = null;
        return false;
    }

    if (!sys_init_attempted) {
        sys_init_attempted = true;
        if (f_mi_sys_init) |init_fn| {
            const rc = init_fn(0);
            logFmt("mi_gfx: MI_SYS_Init={d}", .{rc});
        }
    }

    loaded = true;
    return true;
}

/// Opens MI_GFX, allocates from the default MMA heap, maps, and clears staging.
pub fn initMma() bool {
    if (isInitialized()) return true;
    if (!loadLibs()) return false;

    if (!device_open) {
        const rc_open = f_gfx_open.?();
        if (rc_open != 0) {
            logFmt("mi_gfx: MI_GFX_Open={d}", .{rc_open});
            return false;
        }
        device_open = true;
    }

    var padd: u64 = 0;
    const rc_alloc = f_mma_alloc.?(null, STAGING_ALLOC_BYTES, &padd);
    if (rc_alloc != 0 or padd == 0) {
        logFmt("mi_gfx: MI_SYS_MMA_Alloc={d}", .{rc_alloc});
        closeDev();
        return false;
    }

    var vadd: ?*anyopaque = null;
    const rc_map = f_mmap.?(padd, STAGING_ALLOC_BYTES, &vadd, 1);
    if (rc_map != 0 or vadd == null) {
        logFmt("mi_gfx: MI_SYS_Mmap={d}", .{rc_map});
        _ = f_mma_free.?(padd);
        closeDev();
        return false;
    }

    staging_padd = padd;
    staging_vadd = vadd;
    @memset(stagingPtr().?[0..STAGING_ALLOC_BYTES], 0);
    logFmt("mi_gfx: staging ready padd=0x{x} bytes={d}", .{ staging_padd, STAGING_ALLOC_BYTES });
    return true;
}

/// Reports whether MI_GFX and its mapped staging surface are ready.
pub fn isInitialized() bool {
    return device_open and staging_vadd != null;
}

/// Returns the mapped RGB565 or ARGB8888 staging surface.
pub fn stagingPtr() ?[*]u8 {
    const ptr = staging_vadd orelse return null;
    return @ptrCast(ptr);
}

/// Holds the staging surface until the worker finishes its hardware job.
pub fn acquireStaging() void {
    while (!staging_mutex.tryLock()) std.atomic.spinLoopHint();
}

/// Releases the staging surface after hardware submission completes.
pub fn releaseStaging() callconv(.c) void {
    staging_mutex.unlock();
}

/// Flushes CPU writes using a mapped-page-aligned range before MI_GFX reads staging memory.
pub fn flushStaging(bytes: u32) void {
    const ptr = staging_vadd orelse return;
    const flush_fn = f_flush_inv_cache orelse return;
    const bounded = @min(bytes, STAGING_MAX_BYTES);
    if (bounded > 0) {
        const aligned = (bounded + CACHE_PAGE_BYTES - 1) & ~(CACHE_PAGE_BYTES - 1);
        _ = flush_fn(ptr, aligned);
    }
}

/// Blits staging RGB565 pixels into an ARGB8888 framebuffer page.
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

    var source = GfxSurface{
        .phyAddr = staging_padd,
        .eColorFmt = E_MI_GFX_FMT_RGB565,
        .u32Width = src_w,
        .u32Height = src_h,
        .u32Stride = src_stride_bytes,
    };
    var destination = GfxSurface{
        .phyAddr = dst_padd,
        .eColorFmt = E_MI_GFX_FMT_ARGB8888,
        .u32Width = SCREEN_WIDTH,
        .u32Height = SCREEN_HEIGHT,
        .u32Stride = SCREEN_STRIDE_BYTES,
    };
    var source_rect = GfxRect{ .u32Width = src_w, .u32Height = src_h };
    var destination_rect = GfxRect{
        .s32Xpos = @intCast(dst_x),
        .s32Ypos = @intCast(dst_y),
        .u32Width = dst_w,
        .u32Height = dst_h,
    };
    var options = GfxOpt{
        .clip_rect = .{ .u32Width = SCREEN_WIDTH, .u32Height = SCREEN_HEIGHT },
        .eSrcDfbBldOp = E_MI_GFX_DFB_BLD_ONE,
        .eRotate = 0,
    };
    var fence: u16 = 0;

    const rc_blit = f_bit_blit.?(
        &source,
        &source_rect,
        &destination,
        &destination_rect,
        &options,
        &fence,
    );
    if (rc_blit != 0) return rc_blit;
    return f_wait_all_done.?(0, fence);
}

/// Blits ARGB8888 staging pixels into an ARGB8888 framebuffer with nearest scaling and 180-degree rotation.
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

    var source = GfxSurface{
        .phyAddr = staging_padd,
        .eColorFmt = E_MI_GFX_FMT_ARGB8888,
        .u32Width = src_w,
        .u32Height = src_h,
        .u32Stride = src_stride_bytes,
    };
    var destination = GfxSurface{
        .phyAddr = dst_padd,
        .eColorFmt = E_MI_GFX_FMT_ARGB8888,
        .u32Width = SCREEN_WIDTH,
        .u32Height = SCREEN_HEIGHT,
        .u32Stride = SCREEN_STRIDE_BYTES,
    };
    var source_rect = GfxRect{ .u32Width = src_w, .u32Height = src_h };
    var destination_rect = GfxRect{
        .s32Xpos = @intCast(dst_x),
        .s32Ypos = @intCast(dst_y),
        .u32Width = dst_w,
        .u32Height = dst_h,
    };
    var options = GfxOptNearest{
        .clip_rect = .{ .u32Width = SCREEN_WIDTH, .u32Height = SCREEN_HEIGHT },
        .eSrcDfbBldOp = E_MI_GFX_DFB_BLD_ONE,
    };
    var fence: u16 = 0;

    const rc_blit = f_bit_blit.?(
        &source,
        &source_rect,
        &destination,
        &destination_rect,
        @ptrCast(&options),
        &fence,
    );
    if (rc_blit != 0) return rc_blit;
    return f_wait_all_done.?(0, fence);
}

/// Releases the mapped staging surface while keeping MI_GFX open.
pub fn deinitMma() void {
    if (staging_vadd) |vadd| {
        if (f_munmap) |unmap_fn| _ = unmap_fn(vadd, STAGING_ALLOC_BYTES);
        staging_vadd = null;
    }
    if (staging_padd != 0) {
        if (f_mma_free) |free_fn| _ = free_fn(staging_padd);
        staging_padd = 0;
    }
}

/// Closes MI_GFX after all worker jobs have stopped.
pub fn closeDev() void {
    if (!device_open) return;
    if (f_gfx_close) |close_fn| _ = close_fn();
    device_open = false;
}

/// Reports whether vendor libraries loaded successfully.
pub fn isLoaded() bool {
    return loaded;
}

var observed_flush_bytes: u32 = 0;

fn recordFlush(_: *anyopaque, bytes: u32) callconv(.c) i32 {
    observed_flush_bytes = bytes;
    return 0;
}

test "MI_GFX flushes the full aligned PS1 and MD staging extent" {
    var marker: u8 = 0;
    const old_vadd = staging_vadd;
    const old_flush = f_flush_inv_cache;
    defer {
        staging_vadd = old_vadd;
        f_flush_inv_cache = old_flush;
    }

    staging_vadd = &marker;
    f_flush_inv_cache = recordFlush;
    observed_flush_bytes = 0;
    flushStaging(560 * 1504);

    try std.testing.expectEqual(@as(u32, 843776), observed_flush_bytes);
}

test "wrapper constants describe the recovered Flip surface" {
    try std.testing.expectEqual(@as(u32, 842240), STAGING_MAX_BYTES);
    try std.testing.expectEqual(@as(u32, 843776), STAGING_ALLOC_BYTES);
}

test "documented MI_GFX options place nearest mode before global colors" {
    try std.testing.expectEqual(@as(usize, 88), @sizeOf(GfxOptNearest));
    try std.testing.expectEqual(@as(usize, 0x4c), @offsetOf(GfxOptNearest, "eMode"));
    try std.testing.expectEqual(@as(usize, 0x50), @offsetOf(GfxOptNearest, "u32GlobalSrcConstColor"));
    try std.testing.expectEqual(@as(usize, 0x54), @offsetOf(GfxOptNearest, "u32GlobalDstConstColor"));

    const options = GfxOptNearest{};
    try std.testing.expectEqual(@as(i32, 1), options.eMode);
    try std.testing.expectEqual(@as(i32, 2), options.eRotate);
}
