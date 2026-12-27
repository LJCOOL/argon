//! Binds the Brick's sunxi display engine (`/dev/disp`) and legacy ION (`/dev/ion`): the
//! backlight, buffer layers and dma-buf allocations. Layouts follow the sun50iw10 BSP
//! `sunxi_display2.h` on aarch64.

const std = @import("std");

/// Is the signal the power daemon sends the launcher to take the screen back. It lives here because
/// the presenter and the daemon's side share only this module.
pub const hand_back_signal = std.os.linux.SIG.USR2;
const linux = std.os.linux;

/// Holds the errno of the most recent failed ioctl or mmap, for the caller to log.
pub var last_errno: isize = 0;

/// Mirrors `struct disp_rect`: a screen window in output pixels.
pub const Rect = extern struct { x: i32, y: i32, width: u32, height: u32 };

/// Mirrors `struct disp_rect64`: a source crop in 32.32 fixed point.
pub const Rect64 = extern struct { x: i64, y: i64, width: i64, height: i64 };

/// Mirrors `struct disp_rectsz`: one plane's size in pixels.
pub const RectSize = extern struct { width: u32, height: u32 };

/// Names the source pixel formats the presenter uses.
pub const Format = enum(u32) { argb8888 = 0x00, xrgb8888 = 0x04, rgb565 = 0x0a, _ };

/// Mirrors `struct disp_fb_info2`: the buffer behind a layer.
pub const FbInfo2 = extern struct {
    fd: i32,
    size: [3]RectSize,
    @"align": [3]u32,
    format: Format,
    color_space: u32,
    trd_right_fd: i32,
    pre_multiply: bool,
    crop: Rect64,
    flags: u32,
    scan: u32,
    eotf: u32,
    depth: i32,
    fbd_en: u32,
    metadata_fd: i32,
    metadata_size: u32,
    metadata_flag: u32,
};

/// Mirrors `struct disp_atw_info`; left zeroed.
pub const AtwInfo = extern struct { used: bool, mode: u32, b_row: u32, b_col: u32, cof_fd: i32 };

/// Mirrors `struct disp_snr_info`; left zeroed.
pub const SnrInfo = extern struct {
    en: u8,
    demo_en: u8,
    demo_win: Rect,
    y_strength: u8,
    u_strength: u8,
    v_strength: u8,
    th_ver_line: u8,
    th_hor_line: u8,
};

/// Mirrors `struct disp_layer_info2`. `fb` stands for the C union with `color`,
/// whose word aliases `fb.fd` on a color layer.
pub const LayerInfo2 = extern struct {
    mode: u32,
    zorder: u8,
    alpha_mode: u8,
    alpha_value: u8,
    screen_win: Rect,
    b_trd_out: bool,
    out_trd_mode: u32,
    fb: FbInfo2,
    id: u32,
    atw: AtwInfo,
    transform: u32,
    snr: SnrInfo,
};

/// Mirrors `struct disp_layer_config2`: one layer as SET_CONFIG2/GET_CONFIG2 pass it.
pub const LayerConfig2 = extern struct { info: LayerInfo2, enable: bool, channel: u32, layer_id: u32 };

const DISP_SHADOW_PROTECT = 0x0D;
const DISP_LAYER_SET_CONFIG2 = 0x49;
const DISP_LAYER_GET_CONFIG2 = 0x4a;
const DISP_LCD_SET_BRIGHTNESS = 0x102;

/// Converts whole pixels to the display engine's 32.32 fixed point.
/// Converts whole pixels to the display engine's 32.32 fixed point.
pub fn fixed32(value: u32) i64 {
    return @as(i64, value) << 32;
}

/// Describes one single-plane buffer layer.
pub const BufferLayer = struct {
    channel: u32,
    layer_id: u32,
    zorder: u8,
    /// 0 blends per pixel, 1 uses `alpha_value` for the whole layer.
    alpha_mode: u8,
    alpha_value: u8,
    fd: i32,
    format: Format,
    /// Buffer width in pixels (stride / 4) and height in rows.
    width: u32,
    height: u32,
    /// Source pixels to show; `null` shows the whole buffer.
    crop: ?Rect = null,
    /// Whether colour channels are already multiplied by alpha.
    pre_multiply: bool = false,
    screen: Rect,
};

/// Builds an enabled buffer layer showing `spec.crop` (or the whole buffer) scaled into `spec.screen`.
pub fn bufferLayer(spec: BufferLayer) error{InvalidBuffer}!LayerConfig2 {
    if (spec.fd < 0 or spec.width == 0 or spec.height == 0) return error.InvalidBuffer;
    const crop = spec.crop orelse Rect{ .x = 0, .y = 0, .width = spec.width, .height = spec.height };
    var cfg = std.mem.zeroes(LayerConfig2);
    cfg.enable = true;
    cfg.channel = spec.channel;
    cfg.layer_id = spec.layer_id;
    cfg.info.mode = 0;
    cfg.info.zorder = spec.zorder;
    cfg.info.alpha_mode = spec.alpha_mode;
    cfg.info.alpha_value = spec.alpha_value;
    cfg.info.screen_win = spec.screen;
    cfg.info.fb.fd = spec.fd;
    cfg.info.fb.size[0] = .{ .width = spec.width, .height = spec.height };
    cfg.info.fb.@"align" = .{ 4, 0, 0 };
    cfg.info.fb.format = spec.format;
    cfg.info.fb.pre_multiply = spec.pre_multiply;
    cfg.info.fb.crop = .{
        .x = @as(i64, crop.x) << 32,
        .y = @as(i64, crop.y) << 32,
        .width = fixed32(crop.width),
        .height = fixed32(crop.height),
    };
    return cfg;
}

fn dispIoctl(disp_fd: i32, cmd: u32, a1: usize, a2: usize) error{Ioctl}!usize {
    var args = [4]usize{ 0, a1, a2, 0 };
    const rc = linux.ioctl(disp_fd, cmd, @intFromPtr(&args));
    if (@as(isize, @bitCast(rc)) < 0) {
        last_errno = -@as(isize, @bitCast(rc));
        return error.Ioctl;
    }
    return rc;
}

/// Stamps the requested position onto a GET_CONFIG2 reply: the Brick's kernel returns an
/// all-zero config, channel and layer included, for a layer nothing has configured.
pub fn layerReply(reply: LayerConfig2, channel: u32, layer_id: u32) LayerConfig2 {
    var cfg = reply;
    cfg.channel = channel;
    cfg.layer_id = layer_id;
    return cfg;
}

/// Reads the current configuration of one layer on screen 0.
pub fn getLayer(disp_fd: i32, channel: u32, layer_id: u32) error{Ioctl}!LayerConfig2 {
    var cfg = std.mem.zeroes(LayerConfig2);
    cfg.channel = channel;
    cfg.layer_id = layer_id;
    _ = try dispIoctl(disp_fd, DISP_LAYER_GET_CONFIG2, @intFromPtr(&cfg), 1);
    return layerReply(cfg, channel, layer_id);
}

/// fbdev's own layer for /dev/fb0 on the Brick; Argon never writes it (gate rule 4).
pub const fb0_channel: u32 = 1;
/// Layer index of fbdev's layer within `fb0_channel`.
pub const fb0_layer: u32 = 0;

/// Applies layer configurations on screen 0 in one call; the Brick takes one buffer layer per call (gate rule 1).
pub fn setLayers(disp_fd: i32, layers: []const LayerConfig2) error{Ioctl}!void {
    _ = try dispIoctl(disp_fd, DISP_LAYER_SET_CONFIG2, @intFromPtr(layers.ptr), layers.len);
}

/// Begins (`on`) or ends a shadow-register block so several layer changes land on one frame.
pub fn shadowProtect(disp_fd: i32, on: bool) error{Ioctl}!void {
    _ = try dispIoctl(disp_fd, DISP_SHADOW_PROTECT, @intFromBool(on), 0);
}

/// Sets screen 0's backlight to `level` (0..255).
pub fn setBrightness(fd: i32, level: u32) error{Ioctl}!void {
    _ = try dispIoctl(fd, DISP_LCD_SET_BRIGHTNESS, level, 0);
}

/// ION heap mask: pageable system memory.
pub const heap_system: u32 = 1 << 0;
/// ION heap mask: CMA-backed DMA memory.
pub const heap_dma: u32 = 1 << 4;

const IonAllocationData = extern struct { len: usize, @"align": usize, heap_id_mask: u32, flags: u32, handle: i32 };
const IonFdData = extern struct { handle: i32, fd: i32 };
const IonHandleData = extern struct { handle: i32 };

const ION_IOC_ALLOC = 0xC0204900;
const ION_IOC_FREE = 0xC0044901;
const ION_IOC_MAP = 0xC0084902;
const ION_IOC_SYNC = 0xC0084907;

/// One ION allocation: its handle, its shareable dma-buf fd and its CPU mapping.
pub const IonBuffer = struct { handle: i32, fd: i32, bytes: []align(4096) u8 };

fn ionIoctl(ion_fd: i32, cmd: u32, arg: usize) error{Ioctl}!void {
    const rc = linux.ioctl(ion_fd, cmd, arg);
    if (@as(isize, @bitCast(rc)) < 0) {
        last_errno = -@as(isize, @bitCast(rc));
        return error.Ioctl;
    }
}

/// Asks ION for a CPU-cached mapping; the owner flushes with `DMA_BUF_IOCTL_SYNC` before a device reads.
pub const ion_flag_cached: u32 = 1 | 2; // ION_FLAG_CACHED | ION_FLAG_CACHED_NEEDS_SYNC

/// Allocates `len` bytes from the heaps in `heap_mask`, exports a dma-buf fd and maps it uncached.
pub fn ionAlloc(ion_fd: i32, len: usize, heap_mask: u32) error{ Ioctl, Map }!IonBuffer {
    return ionAllocFlags(ion_fd, len, heap_mask, 0);
}

/// Allocates as `ionAlloc` does, with ION allocation `flags`.
pub fn ionAllocFlags(ion_fd: i32, len: usize, heap_mask: u32, flags: u32) error{ Ioctl, Map }!IonBuffer {
    var alloc = IonAllocationData{ .len = len, .@"align" = 4096, .heap_id_mask = heap_mask, .flags = flags, .handle = 0 };
    try ionIoctl(ion_fd, ION_IOC_ALLOC, @intFromPtr(&alloc));
    var handle = IonHandleData{ .handle = alloc.handle };
    errdefer _ = linux.ioctl(ion_fd, ION_IOC_FREE, @intFromPtr(&handle));

    var share = IonFdData{ .handle = alloc.handle, .fd = -1 };
    try ionIoctl(ion_fd, ION_IOC_MAP, @intFromPtr(&share));
    errdefer _ = linux.close(share.fd);

    const m = linux.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, share.fd, 0);
    if (@as(isize, @bitCast(m)) < 0) {
        last_errno = -@as(isize, @bitCast(m));
        return error.Map;
    }
    const ptr: [*]align(4096) u8 = @ptrFromInt(m);
    return .{ .handle = alloc.handle, .fd = share.fd, .bytes = ptr[0..len] };
}

/// Cleans the CPU cache over a whole cached ION buffer so a device reads what the CPU wrote.
/// The 4.9 legacy ION driver does no cache maintenance for `DMA_BUF_IOCTL_SYNC`; this does.
pub fn ionSync(ion_fd: i32, buf_fd: i32) error{Ioctl}!void {
    var data = IonFdData{ .handle = 0, .fd = buf_fd };
    try ionIoctl(ion_fd, ION_IOC_SYNC, @intFromPtr(&data));
}

/// Unmaps, closes and frees an ION allocation.
pub fn ionFree(ion_fd: i32, buffer: IonBuffer) void {
    _ = linux.munmap(buffer.bytes.ptr, buffer.bytes.len);
    _ = linux.close(buffer.fd);
    var handle = IonHandleData{ .handle = buffer.handle };
    _ = linux.ioctl(ion_fd, ION_IOC_FREE, @intFromPtr(&handle));
}

/// Returns the first plane address the kernel's layer table (`/sys/class/disp/disp/attr/sys`)
/// shows for an enabled layer, 0 when it holds no buffer, or null when the layer is not listed.
pub fn sysLayerAddr(text: []const u8, channel: u32, layer_id: u32) ?u64 {
    var needle_buf: [40]u8 = undefined;
    const needle = std.fmt.bufPrint(&needle_buf, " enable ch[{d}] lyr[{d}] ", .{ channel, layer_id }) catch return null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, needle) == null) continue;
        const start = (std.mem.indexOf(u8, line, "addr[") orelse return null) + "addr[".len;
        const end = std.mem.indexOfAnyPos(u8, line, start, ",]") orelse return null;
        return std.fmt.parseInt(u64, std.mem.trim(u8, line[start..end], " "), 16) catch null;
    }
    return null;
}
