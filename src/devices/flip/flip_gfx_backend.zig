//! Provides the shared SigmaStar MI_SYS and MI_GFX backend.

const std = @import("std");
const device = @import("device");

const c = @cImport({
    @cInclude("dlfcn.h");
});

const SCREEN_WIDTH: u32 = device.config.screen_width;
const SCREEN_HEIGHT: u32 = device.config.screen_height;
const SCREEN_STRIDE_BYTES: u32 = strideBytes(device.config.bytes_per_pixel, SCREEN_WIDTH) orelse
    @compileError("invalid physical display stride");
const CACHE_PAGE_BYTES: u32 = 4096;
const PHYSICAL_ADDRESS_ALIGNMENT: u64 = 16;

/// Describes a mapped, physically contiguous MMA allocation.
pub const MmaBuffer = struct {
    padd: u64,
    vadd: [*]u8,
    alloc_bytes: u32,
};

/// Identifies the pixel format accepted by the MI_GFX surface ABI.
pub const Format = enum(i32) {
    rgb565 = 0x06,
    argb8888 = 0x0b,
};

/// Identifies the rotation mode accepted by the MI_GFX blit options ABI.
pub const Rotation = enum(i32) {
    none = 0,
    rotate_180 = 2,
};

const BlendFactor = enum(i32) {
    zero = 0,
    one = 1,
    src_alpha = 4,
    inv_src_alpha = 5,
};

const BlendFlag = enum(i32) {
    nofx = 0,
    color_alpha = 1,
    alpha_channel = 2,
};

/// Describes a physical MI_GFX surface and its backing allocation geometry.
pub const Surface = struct {
    padd: u64,
    width: u32,
    height: u32,
    stride_bytes: u32,
    format: Format,
};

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

/// Matches the 0x54-byte options payload copied by the linked Mini Flip
/// libmi_gfx.so wrapper. This ABI has no interpolation/filter-mode member.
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

fn blendOptions(rotation: Rotation, source_factor: BlendFactor) GfxOpt {
    var options = scanlineBlendOptionsForDisplay(rotation, SCREEN_WIDTH, SCREEN_HEIGHT);
    options.eSrcDfbBldOp = @intFromEnum(source_factor);
    return options;
}

fn scanlineBlendOptions(rotation: Rotation) GfxOpt {
    return blendOptions(rotation, .src_alpha);
}

fn opacityBlendOptions(rotation: Rotation, opacity: u8) GfxOpt {
    var options = scanlineBlendOptions(rotation);
    if (opacity < 255) options.eDFBBlendFlag |= @intFromEnum(BlendFlag.color_alpha);
    options.u32GlobalSrcConstColor = (@as(u32, opacity) << 24) | 0x00ffffff;
    return options;
}

fn foregroundBlendOptions(rotation: Rotation) GfxOpt {
    return blendOptions(rotation, .one);
}

fn scanlineBlendOptionsForDisplay(rotation: Rotation, width: u32, height: u32) GfxOpt {
    return .{
        .clip_rect = .{ .u32Width = width, .u32Height = height },
        .eSrcDfbBldOp = @intFromEnum(BlendFactor.src_alpha),
        .eDstDfbBldOp = @intFromEnum(BlendFactor.inv_src_alpha),
        .eRotate = @intFromEnum(rotation),
        .eDFBBlendFlag = @intFromEnum(BlendFlag.alpha_channel),
        .u32GlobalSrcConstColor = 0xFFFFFFFF,
    };
}

fn primaryArgb8888SubmitOptions(rotation: Rotation) GfxOpt {
    return primaryArgb8888SubmitOptionsForDisplay(rotation, SCREEN_WIDTH, SCREEN_HEIGHT);
}

fn primaryArgb8888SubmitOptionsForDisplay(rotation: Rotation, width: u32, height: u32) GfxOpt {
    return .{
        .clip_rect = .{ .u32Width = width, .u32Height = height },
        .eSrcDfbBldOp = 1,
        .eRotate = @intFromEnum(rotation),
    };
}

comptime {
    std.debug.assert(@sizeOf(GfxSurface) == 24);
    std.debug.assert(@offsetOf(GfxSurface, "phyAddr") == 0x00);
    std.debug.assert(@offsetOf(GfxSurface, "eColorFmt") == 0x08);
    std.debug.assert(@offsetOf(GfxSurface, "u32Width") == 0x0c);
    std.debug.assert(@offsetOf(GfxSurface, "u32Height") == 0x10);
    std.debug.assert(@offsetOf(GfxSurface, "u32Stride") == 0x14);
    std.debug.assert(@sizeOf(GfxRect) == 16);
    std.debug.assert(@offsetOf(GfxRect, "s32Xpos") == 0x00);
    std.debug.assert(@offsetOf(GfxRect, "s32Ypos") == 0x04);
    std.debug.assert(@offsetOf(GfxRect, "u32Width") == 0x08);
    std.debug.assert(@offsetOf(GfxRect, "u32Height") == 0x0c);
    std.debug.assert(@sizeOf(GfxOpt) == 84);
    std.debug.assert(@offsetOf(GfxOpt, "clip_rect") == 0x00);
    std.debug.assert(@offsetOf(GfxOpt, "src_color_key") == 0x10);
    std.debug.assert(@offsetOf(GfxOpt, "dst_color_key") == 0x24);
    std.debug.assert(@offsetOf(GfxOpt, "eSrcDfbBldOp") == 0x38);
    std.debug.assert(@offsetOf(GfxOpt, "eDstDfbBldOp") == 0x3c);
    std.debug.assert(@offsetOf(GfxOpt, "eMirror") == 0x40);
    std.debug.assert(@offsetOf(GfxOpt, "eRotate") == 0x44);
    std.debug.assert(@offsetOf(GfxOpt, "eDFBBlendFlag") == 0x48);
    std.debug.assert(@offsetOf(GfxOpt, "u32GlobalSrcConstColor") == 0x4c);
    std.debug.assert(@offsetOf(GfxOpt, "u32GlobalDstConstColor") == 0x50);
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

/// Formats a diagnostic message and sends it to the configured logger.
pub fn logFmt(comptime fmt: []const u8, args: anytype) void {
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

/// Supplies optional device diagnostics to the backend.
pub fn setLogger(log_fn: ?*const fn (msg: []const u8) void) void {
    logger = log_fn;
}

/// Computes a byte stride for a tightly packed surface with checked arithmetic.
pub fn strideBytes(bytes_per_pixel: u32, width: u32) ?u32 {
    if (bytes_per_pixel == 0 or width == 0) return null;
    const result = @mulWithOverflow(bytes_per_pixel, width);
    if (result[1] != 0) return null;
    return result[0];
}

/// Rounds a requested pixel allocation up to the 4096-byte cache page size.
pub fn allocationBytes(pixel_bytes: u32) ?u32 {
    if (pixel_bytes == 0) return null;
    const pages = @divTrunc(pixel_bytes, CACHE_PAGE_BYTES) + @intFromBool(pixel_bytes % CACHE_PAGE_BYTES != 0);
    const result = @mulWithOverflow(pages, CACHE_PAGE_BYTES);
    if (result[1] != 0) return null;
    return result[0];
}

/// Clips a requested cache flush to an allocation and rounds it to a cache page.
pub fn alignedFlushBytes(alloc_bytes: u32, used_bytes: u32) u32 {
    const clipped = @min(alloc_bytes, used_bytes);
    if (clipped == 0) return 0;

    const pages = @divTrunc(clipped, CACHE_PAGE_BYTES) + @intFromBool(clipped % CACHE_PAGE_BYTES != 0);
    const result = @mulWithOverflow(pages, CACHE_PAGE_BYTES);
    if (result[1] != 0) return alloc_bytes;
    return @min(alloc_bytes, result[0]);
}

/// Returns the mapped bytes in an MMA allocation.
pub fn mappedSlice(buffer: *const MmaBuffer) []u8 {
    return buffer.vadd[0..buffer.alloc_bytes];
}

/// Validates a surface against the device geometry and its backing allocation.
pub fn isValidSurface(surface: Surface, allocation_bytes: u32) bool {
    return isValidSurfaceForDisplay(surface, allocation_bytes, SCREEN_WIDTH, SCREEN_HEIGHT);
}

/// Validates a surface against explicit physical display limits.
pub fn isValidSurfaceForDisplay(surface: Surface, allocation_bytes: u32, screen_width: u32, screen_height: u32) bool {
    if (surface.padd == 0 or surface.padd % PHYSICAL_ADDRESS_ALIGNMENT != 0) return false;
    if (screen_width == 0 or screen_height == 0 or surface.width == 0 or surface.width > screen_width) return false;
    if (surface.height == 0 or surface.height > screen_height) return false;
    const bytes_per_pixel: u32 = switch (surface.format) {
        .rgb565 => 2,
        .argb8888 => 4,
    };
    const minimum_stride = strideBytes(bytes_per_pixel, surface.width) orelse return false;
    if (surface.stride_bytes < minimum_stride or surface.stride_bytes % 16 != 0) return false;
    const required = @as(u64, surface.height) * @as(u64, surface.stride_bytes);
    if (required > std.math.maxInt(u32)) return false;
    const required_allocation = allocationBytes(@intCast(required)) orelse return false;
    return required_allocation <= allocation_bytes;
}

/// Computes a framebuffer page's physical address without narrowing arithmetic.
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

/// Opens MI_GFX after loading its vendor libraries.
pub fn open() bool {
    if (device_open) return true;
    if (!loadLibs()) return false;

    const open_fn = f_gfx_open orelse return false;
    const rc = open_fn();
    if (rc != 0) {
        logFmt("mi_gfx: MI_GFX_Open={d}", .{rc});
        return false;
    }
    device_open = true;
    return true;
}

/// Reports whether MI_GFX is open.
pub fn isOpen() bool {
    return device_open;
}

/// Reports whether all required vendor symbols loaded successfully.
pub fn isLoaded() bool {
    return loaded;
}

/// Allocates, maps, and clears a cached MMA buffer.
pub fn allocMma(size: u32) ?MmaBuffer {
    if (!device_open) return null;
    const alloc_bytes = allocationBytes(size) orelse return null;
    const alloc_fn = f_mma_alloc orelse return null;
    const mmap_fn = f_mmap orelse return null;
    const free_fn = f_mma_free orelse return null;

    var padd: u64 = 0;
    const rc_alloc = alloc_fn(null, alloc_bytes, &padd);
    if (rc_alloc != 0 or padd == 0) {
        logFmt("mi_gfx: MI_SYS_MMA_Alloc={d}", .{rc_alloc});
        return null;
    }

    var vaddr: ?*anyopaque = null;
    const rc_map = mmap_fn(padd, alloc_bytes, &vaddr, 1);
    if (rc_map != 0 or vaddr == null) {
        logFmt("mi_gfx: MI_SYS_Mmap={d}", .{rc_map});
        _ = free_fn(padd);
        return null;
    }

    const mapped: [*]u8 = @ptrCast(vaddr.?);
    @memset(mapped[0..alloc_bytes], 0);
    logFmt("mi_gfx: MMA ready padd=0x{x} bytes={d}", .{ padd, alloc_bytes });
    return .{ .padd = padd, .vadd = mapped, .alloc_bytes = alloc_bytes };
}

/// Unmaps and releases an MMA buffer.
pub fn freeMma(buffer: *MmaBuffer) void {
    if (f_munmap) |munmap_fn| _ = munmap_fn(@ptrCast(buffer.vadd), buffer.alloc_bytes);
    if (f_mma_free) |free_fn| _ = free_fn(buffer.padd);
    buffer.padd = 0;
    buffer.alloc_bytes = 0;
}

/// Flushes a clipped, cache-page-aligned range from an MMA buffer.
pub fn flushMma(buffer: *const MmaBuffer, used_bytes: u32) void {
    const flush_fn = f_flush_inv_cache orelse return;
    const flush_bytes = alignedFlushBytes(buffer.alloc_bytes, used_bytes);
    if (flush_bytes == 0) return;
    _ = flush_fn(@ptrCast(buffer.vadd), flush_bytes);
}

/// Flushes bytes starting at a page-aligned offset within an MMA buffer.
pub fn flushMmaRange(buffer: *const MmaBuffer, offset: u32, bytes: u32) void {
    const flush_fn = f_flush_inv_cache orelse return;
    if (bytes == 0 or offset >= buffer.alloc_bytes) return;
    _ = flush_fn(@ptrCast(buffer.vadd + offset), @min(bytes, buffer.alloc_bytes - offset));
}

/// Submits an RGB565 source surface to the fixed ARGB8888 launcher surface.
pub fn submitRgb565FromAddr(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    fence: *u16,
) callconv(.c) i32 {
    if (!device_open) return -1;
    const bit_blit = f_bit_blit orelse return -1;

    var source = GfxSurface{
        .phyAddr = src_padd,
        .eColorFmt = @intFromEnum(Format.rgb565),
        .u32Width = src_w,
        .u32Height = src_h,
        .u32Stride = src_stride_bytes,
    };
    var destination = GfxSurface{
        .phyAddr = dst_padd,
        .eColorFmt = @intFromEnum(Format.argb8888),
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
        .eSrcDfbBldOp = 1,
        .eRotate = @intFromEnum(Rotation.none),
    };
    return bit_blit(&source, &source_rect, &destination, &destination_rect, &options, fence);
}

/// Submits an ARGB8888 source through the MI_GFX scaler with explicit rotation.
pub fn submitArgb8888PrimaryFromAddr(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: Rotation,
    fence: *u16,
) callconv(.c) i32 {
    if (!device_open) return -1;
    const bit_blit = f_bit_blit orelse return -1;

    var source = GfxSurface{
        .phyAddr = src_padd,
        .eColorFmt = @intFromEnum(Format.argb8888),
        .u32Width = src_w,
        .u32Height = src_h,
        .u32Stride = src_stride_bytes,
    };
    var destination = GfxSurface{
        .phyAddr = dst_padd,
        .eColorFmt = @intFromEnum(Format.argb8888),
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
    var options = primaryArgb8888SubmitOptions(rotation);
    return bit_blit(&source, &source_rect, &destination, &destination_rect, &options, fence);
}

/// Submits an ARGB8888 source through the MI_GFX scaler with 180-degree rotation.
pub fn submitArgb8888FromAddr(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    fence: *u16,
) callconv(.c) i32 {
    return submitArgb8888PrimaryFromAddr(
        src_padd,
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        .rotate_180,
        fence,
    );
}

/// Blends an ARGB8888 mask into the fixed framebuffer using source alpha.
pub fn submitArgb8888BlendFromAddr(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: Rotation,
    fence: *u16,
) callconv(.c) i32 {
    return submitArgb8888BlendAtFromAddr(
        src_padd,
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        @intCast(dst_x),
        @intCast(dst_y),
        dst_w,
        dst_h,
        rotation,
        fence,
    );
}

/// Blends premultiplied ARGB8888 foreground pixels without multiplying their color channels by alpha again.
pub fn submitArgb8888PremultipliedBlendFromAddr(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: Rotation,
    fence: *u16,
) callconv(.c) i32 {
    return submitArgb8888BlendAtWithFactor(
        src_padd,
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        @intCast(dst_x),
        @intCast(dst_y),
        dst_w,
        dst_h,
        rotation,
        fence,
        .one,
        255,
    );
}

/// Blends ARGB8888 at signed coordinates, clipping partially offscreen geometry to framebuffer bounds.
pub fn submitArgb8888BlendAtFromAddr(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: i32,
    dst_y: i32,
    dst_w: u32,
    dst_h: u32,
    rotation: Rotation,
    fence: *u16,
) callconv(.c) i32 {
    return submitArgb8888BlendAtWithFactor(src_padd, dst_padd, src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h, rotation, fence, .src_alpha, 255);
}

/// Blends artwork with constant opacity multiplied by its pixel alpha, preserving source pixels.
pub fn submitArgb8888OpacityBlendAtFromAddr(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: i32,
    dst_y: i32,
    dst_w: u32,
    dst_h: u32,
    rotation: Rotation,
    opacity: u8,
    fence: *u16,
) callconv(.c) i32 {
    return submitArgb8888BlendAtWithFactor(src_padd, dst_padd, src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h, rotation, fence, .src_alpha, opacity);
}

fn submitArgb8888BlendAtWithFactor(
    src_padd: u64,
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: i32,
    dst_y: i32,
    dst_w: u32,
    dst_h: u32,
    rotation: Rotation,
    fence: *u16,
    source_factor: BlendFactor,
    opacity: u8,
) i32 {
    if (!device_open) return -1;
    const bit_blit = f_bit_blit orelse return -1;

    var source = GfxSurface{
        .phyAddr = src_padd,
        .eColorFmt = @intFromEnum(Format.argb8888),
        .u32Width = src_w,
        .u32Height = src_h,
        .u32Stride = src_stride_bytes,
    };
    var destination = GfxSurface{
        .phyAddr = dst_padd,
        .eColorFmt = @intFromEnum(Format.argb8888),
        .u32Width = SCREEN_WIDTH,
        .u32Height = SCREEN_HEIGHT,
        .u32Stride = SCREEN_STRIDE_BYTES,
    };
    var source_rect = GfxRect{ .u32Width = src_w, .u32Height = src_h };
    var destination_rect = GfxRect{
        .s32Xpos = dst_x,
        .s32Ypos = dst_y,
        .u32Width = dst_w,
        .u32Height = dst_h,
    };
    var options = if (source_factor == .one) foregroundBlendOptions(rotation) else opacityBlendOptions(rotation, opacity);
    return bit_blit(&source, &source_rect, &destination, &destination_rect, &options, fence);
}

/// Waits for the MI_GFX fence to complete.
pub fn waitFence(fence: u16) callconv(.c) i32 {
    const wait_fn = f_wait_all_done orelse return -1;
    return wait_fn(0, fence);
}

/// Closes MI_GFX after callers release all MMA buffers.
pub fn close() void {
    if (!device_open) return;
    if (f_gfx_close) |close_fn| _ = close_fn();
    device_open = false;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Exposes artwork opacity options for regression tests.
    pub const opacityBlendOptions = ModuleTestOwner.opacityBlendOptions;
    /// Provides premultiplied foreground options for regression tests.
    pub const foregroundBlendOptions = ModuleTestOwner.foregroundBlendOptions;
    /// Provides the original declaration for regression tests.
    pub const GfxOpt = ModuleTestOwner.GfxOpt;
    /// Borrows original mutable storage for regression tests.
    pub const f_flush_inv_cache = &ModuleTestOwner.f_flush_inv_cache;
    /// Provides the original declaration for regression tests.
    pub const primaryArgb8888SubmitOptions = ModuleTestOwner.primaryArgb8888SubmitOptions;
    /// Provides the original declaration for regression tests.
    pub const primaryArgb8888SubmitOptionsForDisplay = ModuleTestOwner.primaryArgb8888SubmitOptionsForDisplay;
    /// Provides the original declaration for regression tests.
    pub const scanlineBlendOptions = ModuleTestOwner.scanlineBlendOptions;
    /// Provides the original declaration for regression tests.
    pub const scanlineBlendOptionsForDisplay = ModuleTestOwner.scanlineBlendOptionsForDisplay;
} else struct {};
