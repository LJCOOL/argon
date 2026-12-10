//! Rotates an upright logical frame a quarter turn into an fb page through the Rockchip RGA2
//! (`/dev/rga`, vendor 4.4 driver, legacy `struct rga_req` on RGA_BLIT_SYNC).
//! Source and destination are user virtual addresses with the RGA MMU on both channels; the
//! driver walks the page tables of the fb mmap. Request values copy the device-verified spike
//! (on-device spike, heap source to fb0 virtual address: 1.08 ms, pixel-exact against the CPU path).
//! Any failure returns false so the display falls back to its CPU copy; it is logged once.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const display = @import("../display/display.zig");

// drivers/video/rockchip/rga2/rga2.h (develop-4.4).
const RGA_BLIT_SYNC: u32 = 0x5017;
const RK_FORMAT_BGRA_8888: u32 = 0x3;

const ImgInfo = extern struct {
    yrgb_addr: c_ulong = 0,
    uv_addr: c_ulong = 0,
    v_addr: c_ulong = 0,
    format: u32 = 0,
    act_w: u16 = 0,
    act_h: u16 = 0,
    x_offset: u16 = 0,
    y_offset: u16 = 0,
    vir_w: u16 = 0,
    vir_h: u16 = 0,
    endian_mode: u16 = 0,
    alpha_swap: u16 = 0,
};

const Rect = extern struct { xmin: u16 = 0, xmax: u16 = 0, ymin: u16 = 0, ymax: u16 = 0 };
const ColorFill = extern struct { v: [8]i16 = @splat(0) };
const LineDraw = extern struct { start: [2]u16 = @splat(0), end: [2]u16 = @splat(0), color: u32 = 0, flag: u32 = 0, line_width: u32 = 0 };
const Mmu = extern struct { mmu_en: u8 = 0, base_addr: c_ulong = 0, mmu_flag: u32 = 0 };
const CscCoe = extern struct { r_v: i16 = 0, g_y: i16 = 0, b_u: i16 = 0, off: i32 = 0 };
const FullCsc = extern struct { flag: u8 = 0, coe_y: CscCoe = .{}, coe_u: CscCoe = .{}, coe_v: CscCoe = .{} };

/// Mirrors the kernel's `struct rga_req` (rga2.h:361-436).
pub const RgaReq = extern struct {
    render_mode: u8 = 0,
    src: ImgInfo = .{},
    dst: ImgInfo = .{},
    pat: ImgInfo = .{},
    rop_mask_addr: c_ulong = 0,
    LUT_addr: c_ulong = 0,
    clip: Rect = .{},
    sina: i32 = 0,
    cosa: i32 = 0,
    alpha_rop_flag: u16 = 0,
    scale_mode: u8 = 0,
    color_key_max: u32 = 0,
    color_key_min: u32 = 0,
    fg_color: u32 = 0,
    bg_color: u32 = 0,
    gr_color: ColorFill = .{},
    line_draw_info: LineDraw = .{},
    fading: [4]u8 = @splat(0),
    PD_mode: u8 = 0,
    alpha_global_value: u8 = 0,
    rop_code: u16 = 0,
    bsfilter_flag: u8 = 0,
    palette_mode: u8 = 0,
    yuv2rgb_mode: u8 = 0,
    endian_mode: u8 = 0,
    rotate_mode: u8 = 0,
    color_fill_mode: u8 = 0,
    mmu_info: Mmu = .{},
    alpha_rop_mode: u8 = 0,
    src_trans_mode: u8 = 0,
    dither_mode: u8 = 0,
    full_csc: FullCsc = .{},
};

/// Zeroed slack after the request, in case the kernel's struct is longer than this one.
const PaddedReq = extern struct { req: RgaReq, slack: [256]u8 = @splat(0) };

/// Builds the 90-degree rotate request for `job`, or null when the geometry does not fit the ABI.
/// For ROT_90 the driver rewrites `dst.x_offset - act_h + 1` and swaps act_w/act_h, so userspace
/// passes act = logical size and x_offset = physical width - 1 (librga NormalRga.cpp ROT_90).
pub fn rotate90Request(job: *const display.Copy) ?RgaReq {
    if (job.orientation != .rotated_90) return null;
    const w = job.width; // logical width = physical rows
    const h = job.height; // logical height = physical columns
    if (w == 0 or h == 0 or job.dst_stride_px < h) return null;
    const rows: u32 = @intCast(job.dst.len / job.dst_stride_px);
    if (rows < w or job.src.len < @as(usize, w) * h) return null;
    const limit = std.math.maxInt(u16);
    if (w > limit or h > limit or job.dst_stride_px > limit or rows > limit) return null;
    const sv = @intFromPtr(job.src.ptr);
    const dv = @intFromPtr(job.dst.ptr);
    var r = RgaReq{};
    r.render_mode = 0; // bitblt
    r.src = .{
        .uv_addr = sv,
        .v_addr = sv + @as(usize, w) * h,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(w),
        .act_h = @intCast(h),
        .vir_w = @intCast(w),
        .vir_h = @intCast(h),
    };
    r.dst = .{
        .uv_addr = dv,
        .v_addr = dv + @as(usize, job.dst_stride_px) * rows,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(w),
        .act_h = @intCast(h),
        .x_offset = @intCast(h - 1),
        .vir_w = @intCast(job.dst_stride_px),
        .vir_h = @intCast(rows),
    };
    r.sina = 65536;
    r.cosa = 0;
    r.rotate_mode = 1;
    r.clip = .{ .xmax = @intCast(job.dst_stride_px - 1), .ymax = @intCast(rows - 1) };
    // NormalRgaMmuInfo(en=1, page_size=2) + NormalRgaMmuFlag(src=1, dst=1): 0x80000521.
    r.mmu_info = .{ .mmu_en = 1, .mmu_flag = (2 << 4) | 1 | (1 << 31) | (1 << 8) | (1 << 10) };
    return r;
}

/// Holds the lazily opened RGA device; one instance per process, shared by the blit worker and the main thread.
pub const RgaRotator = struct {
    path: [*:0]const u8 = "/dev/rga",
    /// Holds the device fd once `open_state` is `opened`; read only after that.
    fd: i32 = -1,
    /// Set once the device failed to open or a blit failed; later frames go straight to the CPU.
    disabled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Moves `closed` to `opening` to `opened` exactly once, so the device is opened by one thread only.
    open_state: std.atomic.Value(u8) = std.atomic.Value(u8).init(@intFromEnum(OpenState.closed)),
    /// Counts open attempts; used by host tests.
    opens: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Counts failure log lines; at most one is written.
    logged: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    logFn: *const fn (message: []const u8) void = defaultLog,

    const OpenState = enum(u8) { closed, opening, opened };

    fn defaultLog(message: []const u8) void {
        std.log.warn("{s}", .{message});
    }

    fn fail(self: *RgaRotator, message: []const u8) bool {
        self.disabled.store(true, .release);
        if (self.logged.fetchAdd(1, .acq_rel) == 0) self.logFn(message);
        return false;
    }

    /// Opens the device on the first call from any thread. A thread that loses the race, or arrives while
    /// the winner is still opening, returns false for that frame and falls back to the CPU.
    fn ensureOpen(self: *RgaRotator) bool {
        const opened = @intFromEnum(OpenState.opened);
        if (self.open_state.load(.acquire) == opened) return true;
        if (self.open_state.cmpxchgStrong(@intFromEnum(OpenState.closed), @intFromEnum(OpenState.opening), .acq_rel, .acquire) != null) return false;
        _ = self.opens.fetchAdd(1, .monotonic);
        const rc = linux.open(self.path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(rc)) < 0) {
            _ = self.fail("rga: open /dev/rga failed; CPU rotate");
            return false;
        }
        self.fd = @intCast(rc);
        self.open_state.store(opened, .release);
        return true;
    }

    fn copy(ctx: *anyopaque, job: *const display.Copy) bool {
        const self: *RgaRotator = @ptrCast(@alignCast(ctx));
        if (self.disabled.load(.acquire)) return false;
        const request = rotate90Request(job) orelse return false;
        if (comptime builtin.os.tag != .linux) return self.fail("rga: unavailable on this host; CPU rotate");
        if (!self.ensureOpen()) return false;
        var padded = PaddedReq{ .req = request };
        const rc = linux.ioctl(self.fd, RGA_BLIT_SYNC, @intFromPtr(&padded));
        if (@as(isize, @bitCast(rc)) < 0) return self.fail("rga: RGA_BLIT_SYNC failed; CPU rotate");
        return true;
    }

    /// Returns the display rotator over this instance; `self` must outlive the display.
    pub fn rotator(self: *RgaRotator) display.Rotator {
        return .{ .ctx = self, .copyFn = copy };
    }
};
